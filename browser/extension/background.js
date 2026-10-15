'use strict';
const api = globalThis.browser ?? globalThis.chrome;
const pending = new Set();
const statuses = new Map();

// A native port keeps Chrome's worker alive while the user switches to RW Pass.
// Credentials never pass through the popup and are never persisted by extension.
function requestLogin(origin) {
  return new Promise((resolve, reject) => {
    const port = api.runtime.connectNative('wang.ruiz.rw_pass');
    let settled = false;
    const timer = setTimeout(() => finish(new Error('Approval timed out. Try again.')), 65000);
    function finish(error, response) {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      port.disconnect();
      if (error) reject(error); else resolve(response);
    }
    port.onMessage.addListener(response => finish(null, response));
    port.onDisconnect.addListener(() => {
      const error = api.runtime.lastError;
      finish(new Error(error?.message || 'RW Pass disconnected. Open and unlock your vault.'));
    });
    port.postMessage({op: 'fill', origin, requestUnlock: true});
  });
}

async function fillTab(tabId) {
  const tab = {id: tabId};
  let credential;
  try {
    const original = await api.tabs.get(tabId);
    const url = new URL(original.url);
    if (!['https:', 'http:'].includes(url.protocol)) throw new Error('Open a website to fill a login.');
    const origin = url.origin;
    const response = await requestLogin(origin);
    if (!response?.ok) throw new Error(response?.error || 'RW Pass did not approve this request.');
    credential = response.data;
    const latest = await api.tabs.get(tab.id);
    if (new URL(latest.url).origin !== origin) throw new Error('The page changed. Try again.');
    const results = await api.scripting.executeScript({
      target: { tabId: tab.id },
      func: (expectedOrigin, username, password) => {
        if (location.origin !== expectedOrigin) return { error: 'The page changed.' };
        const visible = input => !input.disabled && !input.readOnly && input.getClientRects().length > 0 && getComputedStyle(input).visibility !== 'hidden';
        const passwords = [...document.querySelectorAll('input[type="password"]')].filter(visible);
        if (passwords.length !== 1) return { error: passwords.length ? 'Multiple password fields found. Select a login page with one password field.' : 'No visible password field found.' };
        const passwordInput = passwords[0];
        const form = passwordInput.form;
        if (form?.action && new URL(form.action, location.href).origin !== expectedOrigin) return { error: 'This form sends credentials to another website.' };
        const candidates = [...(form ?? document).querySelectorAll('input')].filter(input => visible(input) && ['text','email','tel'].includes(input.type));
        const usernameInput = candidates.find(input => input.autocomplete === 'username') ?? candidates.find(input => input.type === 'email') ?? candidates.filter(input => !!(input.compareDocumentPosition(passwordInput) & Node.DOCUMENT_POSITION_FOLLOWING)).at(-1);
        const setValue = (input, value) => {
          Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value').set.call(input, value);
          input.dispatchEvent(new Event('input', {bubbles:true}));
          input.dispatchEvent(new Event('change', {bubbles:true}));
        };
        if (usernameInput) setValue(usernameInput, username);
        setValue(passwordInput, password);
        return { filled: true };
      },
      args: [origin, credential.username, credential.password]
    });

    if (!results[0]?.result?.filled) throw new Error(results[0]?.result?.error ?? 'Could not fill this page.');
    statuses.set(tabId, 'Login filled. Review it and sign in.');
  } catch (error) {
    statuses.set(tabId, error.message || 'Could not fill this page.');
  } finally {
    if (credential) { credential.password = ''; credential.username = ''; }
    pending.delete(tabId);
  }
}

api.runtime.onMessage.addListener((message, sender, respond) => {
  if (sender.id !== api.runtime.id || sender.url !== api.runtime.getURL('popup.html') || !Number.isInteger(message?.tabId)) {
    respond({error: 'Invalid extension request.'});
    return false;
  }
  const tabId = message.tabId;
  if (message.op === 'status') {
    respond({pending: pending.has(tabId), status: statuses.get(tabId) || ''});
  } else if (message.op === 'fill') {
    if (pending.has(tabId)) { respond({error: 'A request for this page is already awaiting approval.'}); return false; }
    pending.add(tabId);
    statuses.set(tabId, 'Approve this login in RW Pass. You can switch apps.');
    // Acknowledge before starting native messaging; closing the popup must not
    // destroy either the approval request or the original-tab fill operation.
    respond({started: true});
    void fillTab(tabId);
  } else {
    respond({error: 'Unsupported extension request.'});
  }
  return false;
});
api.tabs.onRemoved.addListener(tabId => statuses.delete(tabId));

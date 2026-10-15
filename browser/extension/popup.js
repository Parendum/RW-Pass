'use strict';
const api = globalThis.browser ?? globalThis.chrome;
const fill = document.getElementById('fill');
const status = document.getElementById('status');
let tab;
let poll;
async function refresh() {
  const result = await api.runtime.sendMessage({op: 'status', tabId: tab.id});
  if (result?.status) status.textContent = result.status;
  fill.disabled = result?.pending === true;
}
(async () => {
  [tab] = await api.tabs.query({active: true, currentWindow: true});
  const url = new URL(tab.url);
  if (!['https:', 'http:'].includes(url.protocol)) throw new Error('Open a website to fill a login.');
  document.getElementById('site').textContent = url.origin;
  await refresh();
  poll = setInterval(() => refresh().catch(() => {}), 300);
})().catch(error => { status.textContent = error.message; fill.disabled = true; });
fill.addEventListener('click', async () => {
  fill.disabled = true;
  try {
    const response = await api.runtime.sendMessage({op: 'fill', tabId: tab.id});
    if (!response?.started) throw new Error(response?.error || 'Could not start the fill request.');
    status.textContent = 'Approve this login in RW Pass. You can switch apps.';
  } catch (error) { status.textContent = error.message; fill.disabled = false; }
});
window.addEventListener('unload', () => clearInterval(poll));

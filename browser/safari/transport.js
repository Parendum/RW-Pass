'use strict';

// The background page is persistent. Keep pending form submissions in memory
// even on Safari versions without storage.session, and discard them on lock.
const safariForms = (() => {
    const forms = new Map();
    const clearLogins = page.clearAllLogins;
    page.clearAllLogins = () => {
        forms.clear();
        clearLogins();
    };
    return {
        get: async key => ({ [key]: forms.get(key) }),
        set: async items => Object.entries(items).forEach(([key, value]) => forms.set(key, value)),
        remove: async key => forms.delete(key)
    };
})();

// Safari's sendNativeMessage returns the response to this specific request.
// connectNative is for messages dispatched by the containing macOS app.
(() => {
    const app = 'wang.ruiz.rwpass';
    let generation = 0;
    let polling = false;
    let reconnecting = false;
    let lastAttempt = 0;

    function disconnected() {
        generation++;
        keepass.isConnected = false;
        keepass.isKeePassXCAvailable = false;
        keepass.isDatabaseClosed = true;
        keepass.associated.value = false;
        keepass.associated.hash = null;
        keepass.databaseHash = '';
        page.clearAllLogins();
        keepass.updatePopup();
        keepass.updateDatabaseHashToContent();
    }

    async function exchange(request, timeout) {
        const session = generation;
        let timer;
        try {
            const response = await Promise.race([
                browser.runtime.sendNativeMessage(app, request),
                new Promise((_, reject) => {
                    timer = setTimeout(() => reject(new Error('RW Pass timeout')), timeout);
                })
            ]);
            if (session !== generation || !response || response.unavailable) {
                throw new Error('RW Pass unavailable');
            }
            if (response.event) {
                // Drop cached credentials before the asynchronous status refresh.
                page.clearAllLogins();
                setTimeout(() => {
                    if (session === generation) {
                        keepassClient.onNativeMessage(response.event);
                    }
                }, 0);
            }
            return response.reply;
        } catch {
            if (session === generation) {
                disconnected();
            }
            return undefined;
        } finally {
            clearTimeout(timer);
        }
    }

    keepassClient.connectToNative = () => {
        generation++;
        keepass.isConnected = true;
        lastAttempt = Date.now();
    };
    // Imported preferences must never select a standalone WebSocket host.
    keepassClient.connectToWebSocket = keepassClient.connectToNative;
    keepassClient.sendNativeMessage = async (request, timed, timeout) => {
        const reply = await exchange(request, timed ? Math.max(timeout || 0, 3000) : 67000);
        if (reply?.errorCode === '10' || reply?.errorCode === '3') {
            disconnected();
        }
        return reply || { action: request.action, errorCode: kpErrors.TIMEOUT_OR_NOT_CONNECTED };
    };

    // The signed helper checks for vault changes without requesting an unlock.
    // Reconnect after app restarts and Safari background-page suspension.
    async function heartbeat() {
        if (polling || reconnecting || !page.settings || !keepass.clientID) {
            return;
        }
        if (!keepass.isConnected) {
            if (Date.now() - lastAttempt < 5000) {
                return;
            }
            reconnecting = true;
            try {
                await keepass.reconnect();
            } finally {
                reconnecting = false;
            }
            return;
        }
        polling = true;
        try {
            await exchange({ action: 'safari-poll', clientID: keepass.clientID }, 3000);
        } finally {
            polling = false;
        }
    }
    setInterval(heartbeat, 1000);
})();

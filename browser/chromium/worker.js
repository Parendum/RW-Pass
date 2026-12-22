'use strict';

// The packager prepends the shared scripts in manifest order. Register
// listeners while the worker is loading, before any async initialization.
const handleMessage = kpxcEvent.onMessage;
kpxcEvent.onMessage = async (request, sender) => {
    await ready;
    return handleMessage(request, sender);
};
tabs.initListeners();
initListeners();

// Submitted login data is temporary and belongs to the current vault.
const clearAllLogins = page.clearAllLogins;
page.clearAllLogins = () => {
    clearAllLogins();
    chrome.storage.session.clear();
};

// connectNative keeps the worker alive while there is a port. Use a one-shot
// alarm to recover a lost port even if Chrome suspends the worker in between.
const retryAlarm = 'rw-pass-reconnect';
const connectNative = keepassClient.nativeConnect;
keepassClient.nativeConnect = () => {
    const port = connectNative();
    port.onDisconnect.addListener(() => {
        if (!keepassClient.nativePort) {
            chrome.alarms.create(retryAlarm, { delayInMinutes: 1 });
        }
    });
    return port;
};
chrome.alarms.onAlarm.addListener(async alarm => {
    if (alarm.name !== retryAlarm) return;
    await ready;
    if (!keepassClient.nativePort) await keepass.reconnect();
});

const ready = (async () => {
    await chrome.storage.local.setAccessLevel({ accessLevel: 'TRUSTED_CONTEXTS' });
    await keepass.migrateKeyRing();
    await page.initBrowser();
    await page.initSettings();
    await page.initSitePreferences();
    await tabs.initOpenedTabs();
    await initContextMenuItems();
    await httpAuth.init();
    await keepass.reconnect(null, 5000);
    await keepass.updateDatabase();
})();

// Exercise the packaged scripts with a disposable Safari API adapter.
// Swift, the Rust helper, the Flutter handler and the KDBX engine are real.
'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const { execFileSync } = require('node:child_process');
const { once } = require('node:events');
const [resources, probe, socket] = process.argv.slice(2);
let heartbeat;
let onMessage;
const event = { addListener() {} };
const storage = {};
const browser = {
    runtime: {
        onMessage: { addListener: fn => { onMessage = fn; } },
        onInstalled: event,
        getURL: () => 'safari-web-extension://test/',
        sendNativeMessage: async (id, request) => {
            assert.equal(id, 'wang.ruiz.rwpass');
            const input = JSON.stringify(request);
            assert.ok(!input.includes('safari-test-password'));
            return JSON.parse(execFileSync(probe, [socket], { input, timeout: 10000 }));
        }
    },
    i18n: { getMessage: key => key },
    storage: { local: { get: async defaults => ({ ...defaults, ...storage }),
                        set: async items => Object.assign(storage, items) } },
    tabs: { query: async () => [], onActivated: event, onCreated: event,
            onRemoved: event, onUpdated: event, sendMessage: async () => {} },
    webNavigation: { onCommitted: event },
    commands: { onCommand: event },
    contextMenus: { onClicked: event, create() {}, removeAll() {}, update() {} }
};
const context = vm.createContext({
    browser, crypto: require('node:crypto').webcrypto, btoa, atob, URL,
    structuredClone, setTimeout, clearTimeout, setInterval: fn => { heartbeat = fn; }
});
context.self = context;
context.window = context;
const run = source => vm.runInContext(source, context);
const manifest = JSON.parse(fs.readFileSync(path.join(resources, 'manifest.json')));
assert.ok(manifest.permissions.includes('nativeMessaging'));
assert.ok(!manifest.browser_specific_settings);
assert.ok(!manifest.web_accessible_resources.includes('content/passkeys.js'));
async function test() {
    for (const file of manifest.background.scripts) {
        await run(fs.readFileSync(path.join(resources, file), 'utf8'));
    }
    const client = run('keepass');
    const url = 'https://login.example.org/';
    assert.ok(run('page.isSafari'));
    assert.equal(typeof onMessage, 'function');
    assert.ok(client.isConnected && client.isKeePassXCAvailable);
    assert.equal((await client.retrieveCredentials(null, [url])).length, 0);
    assert.equal(await client.associate(), run('AssociatedAction.NEW_ASSOCIATION'));
    assert.equal(await client.addCredentials(null, ['safari-fixture', 'safari-test-password', url]), 'created');
    const matches = await client.retrieveCredentials(null, [url]);
    assert.equal(matches.length, 1);
    assert.equal(matches[0].login, 'safari-fixture');
    assert.ok(matches[0].password === 'safari-test-password');
    assert.equal((await client.retrieveCredentials(null, ['https://example.net/'])).length, 0);
    assert.ok(!JSON.stringify(storage).includes('safari-test-password'));
    assert.ok(await client.reconnect());
    assert.ok(client.isAssociated());
    const tabs = run('tabs');
    await tabs.createTabEntry(1);
    tabs.updateTabValues(1, { credentials: matches, loginList: matches });
    const forms = run('credentials');
    await forms.setSubmittedCredentials({ id: 1 }, [true, 'safari-fixture', 'safari-test-password', url]);
    assert.ok(await forms.getSubmittedCredentials({ id: 1 }));
    assert.ok(!JSON.stringify(storage).includes('safari-test-password'));
    const locked = once(process.stdin, 'data');
    console.log('lock');
    await locked;
    await heartbeat();
    for (let n = 0; n < 30 && (!client.isDatabaseClosed || tabs.getTabFromId(1).credentials.length); n++) {
        await new Promise(resolve => setTimeout(resolve, 50));
    }
    assert.ok(client.isDatabaseClosed);
    assert.equal(tabs.getTabFromId(1).credentials.length, 0);
    assert.equal(tabs.getTabFromId(1).loginList.length, 0);
    assert.equal(await forms.getSubmittedCredentials({ id: 1 }), undefined);
    assert.equal((await client.retrieveCredentials(null, [url])).length, 0);
    browser.runtime.sendNativeMessage = async () => ({ unavailable: true });
    await heartbeat();
    assert.ok(!client.isConnected && !client.isKeePassXCAvailable);
    console.log('passed');
}
test().then(() => process.exit(0), error => {
    console.error(error.stack);
    process.exit(1);
});

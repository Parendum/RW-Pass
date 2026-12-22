// Exercise the packaged Connect button without contacting a browser or vault.
'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const dir = process.argv[2] || path.resolve(__dirname, '../../artifacts/chromium/extension');
const popup = fs.readFileSync(path.join(dir, 'popups/popup.js'), 'utf8');

async function check(url, missing, expectedMessages) {
    const calls = [];
    let connect;
    const context = {
        HTMLElement: class {},
        initColorTheme: async () => {},
        getCurrentTab: async () => ({ id: 9, url }),
        close: () => calls.push('close'),
        $: selector => ({
            show() {}, hide() {},
            addEventListener(type, handler) {
                if (selector === '#connect-button' && type === 'click') connect = handler;
            }
        }),
        browser: {
            runtime: { sendMessage: async ({ action }) => { calls.push(action); return {}; } },
            tabs: { sendMessage: async (id, { action }) => {
                assert.equal(id, 9);
                calls.push(action);
                if (missing) throw Error('Could not establish connection. Receiving end does not exist.');
            } }
        }
    };
    await vm.runInNewContext(popup, context);
    await connect();
    assert.deepEqual(calls, ['get_status', 'associate', ...expectedMessages, 'close']);
}

(async () => {
    await check('chrome://extensions/', true, []);
    await check('https://example.org/', true, ['retrieve_credentials_forced']);
    await check('https://example.org/', false, ['retrieve_credentials_forced']);
    console.log('PASS: pairing popup closes on Chrome settings, old tabs and normal web pages');
})().catch(error => { console.error(error); process.exitCode = 1; });

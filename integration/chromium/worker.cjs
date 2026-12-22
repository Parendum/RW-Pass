// Exercise the packaged MV3 entry point without a browser profile or real vault.
// The simulated port provides only status and disconnect events.
'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const { spawn } = require('node:child_process');
const { once } = require('node:events');
const host = process.argv[3];
const dir = process.argv[2] || path.resolve(__dirname, '../../artifacts/chromium/extension');
function event() {
    const listeners = [];
    return {
        addListener(fn) { listeners.push(fn); },
        hasListener(fn) { return listeners.includes(fn); },
        emit(...args) { return Promise.all(listeners.map(fn => fn(...args))); },
        get size() { return listeners.length; }
    };
}

const ports = [];
const local = {};
let alarmName;
let restricted = false;
let cleared = 0;
const chrome = {
    runtime: {
        id: 'test',
        getURL: () => 'chrome-extension://test/',
        onMessage: event(),
        onInstalled: event(),
        connectNative(hostName) {
            assert.equal(hostName, 'wang.ruiz.rw_pass_browser');
            const port = { onMessage: event(), onDisconnect: event(), disconnect() {} };
            if (host) connect(port);
            ports.push(port);
            return port;
        }
    },
    i18n: { getMessage: key => key },
    storage: {
        local: {
            async setAccessLevel({ accessLevel }) { restricted = accessLevel === 'TRUSTED_CONTEXTS'; },
            async get(defaults) { return { ...(typeof defaults === 'object' ? defaults : {}), ...local }; },
            async set(values) { Object.assign(local, values); }
        },
        session: { async clear() { cleared++; } }
    },
    alarms: { onAlarm: event(), create(name) { alarmName = name; } },
    tabs: { query: async () => [], onActivated: event(), onCreated: event(),
            onRemoved: event(), onUpdated: event(), sendMessage: async () => {} },
    webNavigation: { onCommitted: event() },
    webRequest: { onAuthRequired: event() },
    commands: { onCommand: event() },
    contextMenus: { onClicked: event(), create() {}, removeAll() {}, update() {} }
};
const context = vm.createContext({
    chrome, browser: chrome, structuredClone, setTimeout, clearTimeout, btoa, atob,
    navigator: { locks: { request: async (_, action) => action() } },
    crypto: require('node:crypto').webcrypto, URL
});
context.self = context;
const run = source => vm.runInContext(source, context);
const load = name => run(fs.readFileSync(path.join(dir, name), 'utf8'));
context.importScripts = (...files) => files.forEach(load);

async function test() {
    load('worker.js');
    assert.equal(chrome.runtime.onMessage.size, 1);
    assert.equal(chrome.tabs.onActivated.size, 1);
    assert.equal(chrome.alarms.onAlarm.size, 1);
    const cold = chrome.runtime.onMessage.emit({ action: 'get_status', args: [true] }, {});
    const client = run('keepass');
    if (host) {
        await run('ready');
        await cold;
        await exerciseVault(client);
        return;
    }
    // Keep the native connection lifecycle real, substitute a locked test backend.
    client.changePublicKeys = async () => false;
    await run('ready');
    assert.equal((await cold)[0].databaseClosed, true);
    assert.equal(ports.length, 1);
    assert.ok(restricted);
    const before = cleared;
    await ports[0].onDisconnect.emit();
    assert.ok(cleared > before);
    assert.equal(client.isConnected, false);
    assert.equal(alarmName, 'rw-pass-reconnect');
    await chrome.alarms.onAlarm.emit({ name: alarmName });
    await chrome.alarms.onAlarm.emit({ name: alarmName });
    assert.equal(ports.length, 2);

    const messages = run('keepassClient');
    let reads = 0;
    messages.sendNativeMessage = async request => {
        assert.equal(request.action, 'get-databasehash');
        reads++;
        return { errorCode: '6' };
    };
    client.serverPublicKey = new Uint8Array(32);
    messages.encrypt = () => 'dummy status request';
    await client.getDatabaseHash(null, [true, false]);
    assert.equal(reads, 3);
    await client.getDatabaseHash(null, [true, true]);
    assert.equal(reads, 4, 'never repeat a request that could open the unlock dialog');
    assert.equal(client.isDatabaseClosed, true);
    console.log('PASS: worker boot, cold message, disconnect cleanup, reconnect and bounded status retries');
}
// Optional real native-messaging transport. The Flutter test supplies a
// fresh HOME containing only the disposable app socket and KDBX.
function connect(port) {
    const child = spawn(host, ['chrome-extension://test/'], { stdio: ['pipe', 'pipe', 'inherit'] });
    port.postMessage = request => {
        const payload = Buffer.from(JSON.stringify(request));
        const size = Buffer.alloc(4);
        size.writeUInt32LE(payload.length);
        child.stdin.write(Buffer.concat([size, payload]));
    };
    let buffer = Buffer.alloc(0);
    child.stdout.on('data', chunk => {
        buffer = Buffer.concat([buffer, chunk]);
        while (buffer.length >= 4) {
            const size = buffer.readUInt32LE();
            if (buffer.length < size + 4) return;
            port.onMessage.emit(JSON.parse(buffer.subarray(4, size + 4)));
            buffer = buffer.subarray(size + 4);
        }
    });
    port.disconnect = () => child.stdin.end();
}

async function exerciseVault(client) {
    const url = 'https://login.example.org/';
    assert.ok(client.isConnected && client.isKeePassXCAvailable);
    assert.equal(await client.associate(), run('AssociatedAction.NEW_ASSOCIATION'));
    assert.equal(await client.addCredentials(null, ['sample', 'dummy-password', url]), 'created');
    const matches = await client.retrieveCredentials(null, [url]);
    assert.equal(matches.length, 1);
    assert.equal(matches[0].login, 'sample');
    assert.equal(matches[0].password, 'dummy-password');
    assert.ok(!JSON.stringify(local).includes('dummy-password'));
    assert.equal((await client.retrieveCredentials(null, ['https://example.net/'])).length, 0);
    assert.ok(await client.reconnect());
    assert.ok(client.isAssociated());
    const locked = once(process.stdin, 'data');
    console.log('lock');
    await locked;
    for (let i = 0; i < 50 && !client.isDatabaseClosed; i++) {
        await new Promise(resolve => setTimeout(resolve, 50));
    }
    assert.ok(client.isDatabaseClosed);
    assert.equal((await client.retrieveCredentials(null, [url])).length, 0);
    console.log('passed');
}

const timeout = setTimeout(() => { throw Error('Worker test timed out'); }, 25000);
test().then(() => {
    clearTimeout(timeout);
    if (host) process.stdin.pause();
}).catch(error => {
    console.error(error);
    process.exitCode = 1;
    clearTimeout(timeout);
}).finally(() => ports.forEach(port => port.disconnect()));

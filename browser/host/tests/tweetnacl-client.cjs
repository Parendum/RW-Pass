// Independent wire client: upstream KeePassXC-Browser's unmodified TweetNaCl.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const net = require('node:net');
const { spawn } = require('node:child_process');
const repo = path.resolve(__dirname, '../../..');
const nacl = require(path.join(repo, 'references/keepassxc-browser/keepassxc-browser/background/nacl.min.js'));
const b64 = b => Buffer.from(b).toString('base64');
const bytes = s => new Uint8Array(Buffer.from(s, 'base64'));
const increment = n => { const r = new Uint8Array(n); for (let i = 0; i < r.length; ++i) { if (++r[i] !== 0) break; } return r; };
const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'rw-pass-keepassxc-wire-'));
const runtime = path.join(tmp, '.rw-pass/runtime'); fs.mkdirSync(runtime, { recursive: true, mode: 0o700 });
let calls = 0; let expectedAssociation = null; let denyPair = true;
let locked = false; let busy = false; let activationRequests = 0;
let holdLogins = false; let heldLogin = null; let holdHash = false; let heldHash = null;
const server = net.createServer(socket => {
    let data = '';
    socket.on('data', b => {
        data += b; if (!data.includes('\n')) return;
        const request = JSON.parse(data.split('\n')[0]); ++calls;
        assert.equal(request.op, 'keepassxc');
        const q = request.request;
        if (request.requestUnlock === true) {
            assert.equal(q.action, 'get-databasehash');
            ++activationRequests;
        }
        if (busy) { socket.end(JSON.stringify({ ok: false, errorCode: 'browser_busy' }) + '\n'); return; }
        if (locked) { socket.end(JSON.stringify({ ok: false, errorCode: 'vault_locked' }) + '\n'); return; }
        if (q.action === 'associate') {
            if (denyPair) { socket.end(JSON.stringify({ ok: false, errorCode: '6', error: 'denied' }) + '\n'); return; }
            expectedAssociation = { id: 'disposable-pair', key: q.idKey };
        } else if (q.action === 'test-associate') {
            assert.equal(q.id, expectedAssociation.id); assert.equal(q.key, expectedAssociation.key);
        } else if (q.action !== 'get-databasehash') {
            assert.deepEqual(request.association, expectedAssociation);
        }
        const result = q.action === 'get-logins'
            ? { id: expectedAssociation.id, count: 1, entries: [{ login: 'wire-user', password: 'disposable-wire-secret', uuid: 'a'.repeat(32) }] }
            : { id: 'disposable-pair', hash: 'disposable-vault-hash' };
        const finish = () => socket.end(JSON.stringify({ ok: true, data: result }) + '\n');
        if (holdLogins && q.action === 'get-logins') { heldLogin = finish; return; }
        if (holdHash && q.action === 'get-databasehash') { holdHash = false; heldHash = finish; return; }
        finish();
    });
});
let child;
async function main() {
    await new Promise(resolve => server.listen(path.join(runtime, 'browser.sock'), resolve));
    child = spawn(process.argv[2], process.argv[3] === '--wrapper' ? [] : ['--keepassxc'], { env: { ...process.env, HOME: tmp }, stdio: ['pipe', 'pipe', 'pipe'] });
    let stderr = ''; child.stderr.on('data', b => stderr += b);
    let buffer = Buffer.alloc(0); const waiting = []; const events = [];
    async function event(action) {
        for (let attempt = 0; attempt < 150; ++attempt) {
            const found = events.findIndex(item => item.action === action);
            if (found >= 0) return events.splice(found, 1)[0];
            await new Promise(resolve => setTimeout(resolve, 20));
        }
        throw new Error('Missing lifecycle event: ' + action);
    }
    child.stdout.on('data', chunk => {
        buffer = Buffer.concat([buffer, chunk]);
        while (buffer.length >= 4) {
            const length = os.endianness() === 'LE' ? buffer.readUInt32LE(0) : buffer.readUInt32BE(0);
            assert.ok(length > 0 && length <= 1024 * 1024);
            if (buffer.length < length + 4) return;
            const json = JSON.parse(buffer.subarray(4, length + 4)); buffer = buffer.subarray(length + 4);
            if (json.action === 'database-locked' || json.action === 'database-unlocked') { events.push(json); continue; }
            // Use the real signed client's messageBuffer matching algorithm.
            const isError = Boolean(!json.nonce && json.error && json.errorCode);
            const index = waiting.findIndex(item => b64(increment(bytes(item.request.nonce))) === json.nonce
                || (isError && item.request.action === json.action));
            assert.ok(index >= 0, `Unexpected native response action=${json.action} code=${json.errorCode} nonce=${json.nonce}; waiting=${waiting.map(item => item.request.action).join(',')}`);
            waiting.splice(index, 1)[0].resolve(json);
        }
    });
    const send = request => new Promise(resolve => {
        waiting.push({ request, resolve }); const body = Buffer.from(JSON.stringify(request)); const prefix = Buffer.alloc(4);
        if (os.endianness() === 'LE') prefix.writeUInt32LE(body.length); else prefix.writeUInt32BE(body.length);
        child.stdin.write(Buffer.concat([prefix, body]));
    });
    let keys = nacl.box.keyPair(); const id = b64(nacl.randomBytes(24)); let host;
    async function exchange() {
        const nonce = nacl.randomBytes(24);
        host = await send({ action: 'change-public-keys', nonce: b64(nonce), clientID: id, publicKey: b64(keys.publicKey) });
        assert.equal(host.nonce, b64(increment(nonce))); assert.equal(host.version, '2.6.6'); assert.equal(host.success, 'true');
    }
    function request(payload, nonce = nacl.randomBytes(24)) {
        return { action: payload.action, clientID: id, nonce: b64(nonce), message: b64(nacl.box(new Uint8Array(Buffer.from(JSON.stringify(payload))), nonce, bytes(host.publicKey), keys.secretKey)) };
    }
    function open(reply, sent) {
        assert.equal(reply.nonce, b64(increment(bytes(sent.nonce))));
        const plain = nacl.box.open(bytes(reply.message), bytes(reply.nonce), bytes(host.publicKey), keys.secretKey);
        assert.ok(plain, 'TweetNaCl must authenticate Rust response'); const value = JSON.parse(Buffer.from(plain));
        assert.equal(value.nonce, reply.nonce); assert.equal(value.success, 'true'); assert.equal(value.version, '2.6.6'); return value;
    }
    await exchange();
    let sent = request({ action: 'get-databasehash' }); assert.equal(open(await send(sent), sent).hash, 'disposable-vault-hash');
    assert.equal(activationRequests, 0);
    locked = true;
    const unlockRequest = { ...request({ action: 'get-databasehash' }), triggerUnlock: 'true' };
    assert.equal((await send(unlockRequest)).errorCode, '1');
    assert.equal(activationRequests, 1, 'Explicit authenticated unlock request must reach app');
    await event('database-locked');
    await new Promise(resolve => setTimeout(resolve, 1100));
    assert.equal(activationRequests, 1, 'Idle polling must not activate app');
    locked = false;
    await event('database-unlocked');
    let baseline = calls; assert.equal((await send(sent)).errorCode, '4'); assert.equal(calls, baseline);
    let beforePair = request({ action: 'get-logins', url: 'https://example.test' }); assert.equal((await send(beforePair)).errorCode, '8'); assert.equal(calls, baseline);
    sent = request({ action: 'associate', key: b64(nacl.box.keyPair().publicKey), idKey: b64(keys.publicKey) });
    assert.equal((await send(sent)).errorCode, '8'); assert.equal(calls, baseline);
    const idKey = b64(nacl.box.keyPair().publicKey);
    sent = request({ action: 'associate', key: b64(keys.publicKey), idKey }); assert.equal((await send(sent)).errorCode, '6');
    beforePair = request({ action: 'get-logins', url: 'https://example.test' }); assert.equal((await send(beforePair)).errorCode, '8');
    denyPair = false; sent = request({ action: 'associate', key: b64(keys.publicKey), idKey }); open(await send(sent), sent);
    sent = request({ action: 'get-logins', url: 'https://example.test' });
    let tampered = { ...sent, message: b64(new Uint8Array(100)) }; baseline = calls;
    assert.equal((await send(tampered)).errorCode, '4'); assert.equal(calls, baseline);
    const reply = await send(sent); assert.equal(open(reply, sent).entries[0].password, 'disposable-wire-secret');
    assert.ok(!JSON.stringify(reply).includes('disposable-wire-secret'));
    // A real approval must not block the extension's 500 ms status probe.
    const until = async condition => {
        for (let i = 0; i < 100 && !condition(); ++i) await new Promise(resolve => setTimeout(resolve, 5));
        assert.ok(condition(), 'App request did not arrive');
    };
    holdLogins = true;
    const pendingLoginRequest = request({ action: 'get-logins', url: 'https://example.test' });
    const pendingLogin = send(pendingLoginRequest);
    await until(() => heldLogin);
    const statusRequest = { ...request({ action: 'get-databasehash' }), triggerUnlock: 'true' };
    const activationsBeforeBusy = activationRequests;
    const start = performance.now();
    const status = await send(statusRequest);
    assert.equal(status.errorCode, '6');
    assert.equal(status.nonce, b64(increment(bytes(statusRequest.nonce))));
    assert.ok(performance.now() - start < 400, 'Status waited behind approval');
    assert.ok(heldLogin, 'Status rejection must not complete the approved fill');
    assert.equal(activationRequests, activationsBeforeBusy, 'Busy status rejection cannot activate app');
    holdLogins = false; heldLogin(); heldLogin = null;
    assert.equal(open(await pendingLogin, pendingLoginRequest).entries[0].password, 'disposable-wire-secret');

    // Correlate C precisely even while earlier same-action A awaits app IPC:
    // gethash A -> queued approval B -> gethash C. No Promise may be stolen.
    holdHash = true;
    const hashARequest = request({ action: 'get-databasehash' });
    const hashA = send(hashARequest);
    await until(() => heldHash);
    const loginBRequest = request({ action: 'get-logins', url: 'https://example.test' });
    const loginB = send(loginBRequest);
    const hashCRequest = request({ action: 'get-databasehash' });
    const hashC = await send(hashCRequest);
    assert.equal(hashC.errorCode, '6');
    assert.equal(hashC.nonce, b64(increment(bytes(hashCRequest.nonce))));
    heldHash(); heldHash = null;
    assert.equal(open(await hashA, hashARequest).hash, 'disposable-vault-hash');
    assert.equal(open(await loginB, loginBRequest).entries[0].password, 'disposable-wire-secret');
    // A full bounded FIFO must not stop its reader from handling status.
    holdLogins = true;
    const pressureLoginRequest = request({ action: 'get-logins', url: 'https://example.test' });
    const pressureLogin = send(pressureLoginRequest);
    await until(() => heldLogin);
    const queued = Array.from({ length: 12 }, () => {
        const frame = request({ action: 'get-database-groups' });
        return { frame, response: send(frame) };
    });
    const pressureStatusRequest = request({ action: 'get-databasehash' });
    const pressureStart = performance.now();
    const pressureStatus = await send(pressureStatusRequest);
    assert.equal(pressureStatus.errorCode, '6');
    assert.equal(pressureStatus.nonce, b64(increment(bytes(pressureStatusRequest.nonce))));
    assert.ok(performance.now() - pressureStart < 400, 'Full queue blocked status');
    holdLogins = false; heldLogin(); heldLogin = null;
    assert.equal(open(await pressureLogin, pressureLoginRequest).entries[0].password, 'disposable-wire-secret');
    let rejected = 0;
    for (const item of queued) {
        const response = await item.response;
        if (response.errorCode) {
            ++rejected;
            assert.equal(response.errorCode, '6');
            assert.equal(response.nonce, b64(increment(bytes(item.frame.nonce))));
        } else {
            assert.equal(open(response, item.frame).hash, 'disposable-vault-hash');
        }
    }
    assert.ok(rejected >= 4, 'Queue must reject excess requests rather than grow');
    const collision = request({ action: 'get-databasehash' }, increment(bytes(sent.nonce)));
    baseline = calls; assert.equal((await send(collision)).errorCode, '4'); assert.equal(calls, baseline);
    const old = request({ action: 'get-logins', url: 'https://example.test' }); keys = nacl.box.keyPair(); await exchange();
    assert.equal((await send(old)).errorCode, '4');
    sent = request({ action: 'get-logins', url: 'https://example.test' }); assert.equal((await send(sent)).errorCode, '8');
    sent = request({ action: 'test-associate', id: expectedAssociation.id, key: idKey }); open(await send(sent), sent);
    sent = request({ action: 'get-logins', url: 'https://example.test' }); assert.equal(open(await send(sent), sent).entries.length, 1);
    sent = request({ action: 'passkeys-get' }); baseline = calls; assert.equal((await send(sent)).errorCode, '12'); assert.equal(calls, baseline);
    locked = true; await event('database-locked');
    locked = false; busy = true;
    await new Promise(resolve => setTimeout(resolve, 1250));
    assert.equal(events.length, 0, 'Busy is unknown, not an unlock or lock transition');
    busy = false; await event('database-unlocked');
    sent = request({ action: 'get-logins', url: 'https://example.test' }); assert.equal((await send(sent)).errorCode, '8');
    sent = request({ action: 'test-associate', id: expectedAssociation.id, key: idKey }); open(await send(sent), sent);
    sent = request({ action: 'get-logins', url: 'https://example.test' }); assert.equal(open(await send(sent), sent).entries.length, 1);
    assert.equal(stderr, ''); child.stdin.end(); await new Promise(resolve => child.on('exit', resolve));
    console.log('PASS: independent TweetNaCl handshake, encryption, app-approved association, client rekey/test-associate, tamper/replay/bidirectional nonce collision, unsupported actions, explicit validated unlock intent with no idle/busy activation, concurrent status rejection with exact nonce correlation and full-queue responsiveness, idle lock/reopen notifications, busy status and secret-free wire/logs');
}
main().catch(error => { console.error(error); process.exitCode = 1; }).finally(() => {
    child?.kill(); server.close(); fs.rmSync(tmp, { recursive: true, force: true });
});
setTimeout(() => { console.error('Wire test timed out'); child?.kill(); process.exit(1); }, 15000).unref();

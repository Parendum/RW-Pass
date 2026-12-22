// Run only against an extracted store ZIP in a fresh Chromium profile.
// The native host is absent. Supply synthetic matches in the test worker only.
'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { chromium } = require('playwright');

const directory = path.resolve(process.argv[2]);
const output = path.resolve(__dirname, '../../artifacts/chrome-store');
const site = 'https://accounts.example.test/';
const manifest = JSON.parse(fs.readFileSync(path.join(directory, 'manifest.json')));
assert.equal(manifest.key, undefined);
assert.equal(manifest.name, 'RW Pass Browser');

async function capture(lang) {
    const es = lang === 'es';
    const context = await chromium.launchPersistentContext('', {
        channel: 'chromium', headless: true, locale: lang,
        viewport: { width: 1280, height: 800 }, colorScheme: 'light',
        args: ['--disable-extensions-except=' + directory, '--load-extension=' + directory],
    });
    try {
        const worker = context.serviceWorkers()[0] || await context.waitForEvent('serviceworker');
        const base = new URL(worker.url()).href.replace(/worker\.js$/, '');
        const tab = await context.newPage();
        tab.setDefaultTimeout(7500);
        const errors = [];
        tab.on('pageerror', err => errors.push(err.message));
        await tab.goto(base + 'options/getting_started.html');
        await tab.locator('h2').filter({ hasText: 'RW Pass' }).waitFor();
        await tab.goto(base + 'options/options.html');
        await tab.locator('#usernameIconsCheckBox').waitFor();
        await tab.goto(base + 'help.html');
        await tab.locator('a[href="privacy.html"]').click();
        await tab.locator('h1').first().waitFor();
        await worker.evaluate(async () => {
            await ready;
            if (keepassClient.nativePort) throw Error('Expected an isolated profile without a native host');
            keepass.isKeePassXCAvailable = true;
            keepass.isDatabaseClosed = false;
            keepass.isConnected = true;
            keepass.databaseHash = 'demo';
            keepass.keyRing = { demo: { id: 'Demo' } };
            keepass.associated = { hash: 'demo', value: true };
            keepass.retrieveCredentials = async (_tab, [url]) => url === 'https://accounts.example.test/' ?
                ['Personal', 'Studio'].map((name, i) => ({
                    name, login: (i ? 'studio' : 'alex') + '@example.org', uuid: 'example-' + i,
                    password: 'Demo-only-42', group: 'Demo', stringFields: []
                })) : [];
        });
        await context.route(/^https?:/, route => route.request().url() !== site ? route.abort() :
            route.fulfill({ contentType: 'text/html', body: `<!doctype html>
<meta charset="utf-8"><title>Example</title>
<style>
*{box-sizing:border-box}
body{margin:0;padding:94px 0;background:#f2f6f5;color:#193535;font:16px system-ui}
main{width:980px;margin:auto;display:grid;grid-template-columns:46% 54%;min-height:612px;background:white;
border-radius:26px;box-shadow:0 12px 50px #17484515;overflow:hidden}
aside{background:radial-gradient(circle at 75% 38%,#ffeaad 0 42px,transparent 43px),
radial-gradient(ellipse 120% 65% at 108% 115%,#093d43 99%,transparent 100%),
radial-gradient(ellipse 160% 58% at 0% 112%,#106760 99%,transparent 100%),
radial-gradient(ellipse 120% 49% at 90% 94%,#53ad96 99%,transparent 100%),
linear-gradient(#a6d9cd,#ffe5b5 70%);padding:40px;font-size:23px;font-weight:650;letter-spacing:-.7px}
form{padding:80px 64px}h1{font-size:36px;margin:0 0 38px;letter-spacing:-1.3px}
label{font-weight:550;display:block;margin:20px 0 9px}
input,button{width:100%;height:54px;border:1px solid #b2c5c6;border-radius:10px;padding:12px;font:18px system-ui}
input:focus{outline:2px solid #008477;outline-offset:1px}
button{color:white;background:#06675d;border:0;font-weight:600;margin-top:70px}
p{text-align:center;color:#587573;font-size:14px;margin:24px 0 0}
</style>
<main><aside>◒ &nbsp;Example</aside><form onsubmit="return false">
<h1>${es ? 'Inicia sesión' : 'Welcome back'}</h1>
<label for="user">${es ? 'Correo electrónico' : 'Email address'}</label>
<input id="user" type="email" name="username" autocomplete="username">
<label for="password">${es ? 'Contraseña' : 'Password'}</label>
<input id="password" type="password" autocomplete="current-password">
<button>${es ? 'Entrar' : 'Sign in'}</button>
<p>${es ? 'Cuenta de demostración' : 'Demo account'}</p></form></main>` }));
        await tab.bringToFront();
        await tab.goto(site);
        await tab.waitForFunction(() => document.querySelector('body > div'));
        await worker.evaluate(async () => {
            const [tab] = await chrome.tabs.query({ active: true, currentWindow: true });
            if (tab.url !== 'https://accounts.example.test/') throw Error('Missing host access');
        });
        await tab.locator('#user').click();
        await tab.keyboard.press('ArrowDown');
        // Wait for the extension's closed shadow root to paint its menu.
        await tab.waitForFunction(() => document.querySelectorAll('body > div').length >= 2);
        await tab.waitForTimeout(250);
        const menu = await tab.screenshot();
        await tab.keyboard.press('Enter');
        await tab.waitForFunction(() => document.getElementById('password').value === 'Demo-only-42' && document.getElementById('user').value);
        assert.match(await tab.inputValue('#user'), /^(alex|studio)@example\.org$/);
        assert.deepEqual(errors, []);
        fs.writeFileSync(path.join(output, lang + '-1-select.png'), menu);
        await tab.screenshot({path: path.join(output, lang + '-2-fill.png')});
        console.log('PASS', lang, 'setup, options, privacy, account selection and fill');
    } finally {
        await context.close();
    }
}
capture('en').then(() => capture('es')).catch(error => { console.error(error); process.exitCode = 1; });

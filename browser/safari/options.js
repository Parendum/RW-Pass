'use strict';

// Safari owns its password-manager preference. The containing app determines
// the transport and reconnection policy. HTTP Basic Auth is unavailable.
for (const name of ['defaultPasswordManager', 'autoFillAndSend', 'showNotifications', 'autoReconnect']) {
    document.querySelector('input[name="' + name + '"]')?.closest('.form-check')?.setAttribute('hidden', '');
}
document.querySelector('#connectionMethodOptions')?.setAttribute('hidden', '');

# Compatibility fixtures

From [sseemayer/keepass-rs](https://github.com/sseemayer/keepass-rs/tree/28c078cfc8246357c81108fec72f1395448d3bbd/tests/resources), MIT license in UPSTREAM-LICENSE. These are upstream test vaults with public demonstration keys; never store private data in fixtures.

Password fixtures use `demopass`; the key-file fixture also requires `demopass` and its companion `.keyx`.

## SSH transport test identity

`sftp_test_only_ed25519` is a generated, publicly checked-in test private key used only by the loopback regression server. It must never be installed as an authorized key or used for a real server/account. It has no passphrase and confers no access outside the test process.

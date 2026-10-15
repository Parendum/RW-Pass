# Vendored KeePassXC strength estimator

These three files are unchanged copies from KeePassXC commit
`9e0f57a4a4c6c629fa6d0a593acb7d089b1d95cd`, directory
[`src/thirdparty/zxcvbn`](https://github.com/keepassxreboot/keepassxc/tree/9e0f57a4a4c6c629fa6d0a593acb7d089b1d95cd/src/thirdparty/zxcvbn):

| File | SHA-256 |
|---|---|
| `zxcvbn.c` | `078fbbaedd31b7af63086e2e4b7010350e09167e7a2d0001785a7d3d94a446dc` |
| `zxcvbn.h` | `6f404790528cda5499e4e2b066eb170e71e948a797611a9a8c991528dfcea8b7` |
| `dict-src.h` | `a957bbadd88e03e2e1fb749a66522d551731e7241a1f18a075a4659b04466efb` |

The C implementation and header contain Tony Evans's MIT notice, copyright
2015–2017. The upstream project is
[`tsyrogit/zxcvbn-c`](https://github.com/tsyrogit/zxcvbn-c); its README documents
that its generated dictionary headers use words from the original CoffeeScript
zxcvbn implementation. That original dictionary/implementation is
[`dropbox/zxcvbn`](https://github.com/dropbox/zxcvbn), copyright Dan Wheeler and
Dropbox, Inc. 2012–2016, also MIT. Both full notices are included as
`LICENSE-Tony-Evans.txt` and `LICENSE-Dropbox.txt`.

The Rust build compiles these bytes directly with embedded dictionaries; it
does not enable `USE_DICT_FILE`. Compiler definitions namespace the two public
functions as `rw_pass_zxcvbn_match` and `rw_pass_zxcvbn_free_info` to prevent symbol
collisions. No source changes or dictionary substitutions are applied. The C
file retains its original UTF-8 source encoding and keyboard-table byte strings.
The original Rust adapter bounds input and reproduces the inspected public
behavior of `PasswordHealth`; no GPL `PasswordHealth` implementation is copied.

All match/allocation state is per call when embedded dictionaries are used;
dictionary/keyboard tables are read only. The adapter passes null user-dictionary
and match-info pointers, so no match allocations escape. Upstream C allocation
results are unchecked: as with other native dependencies, process survival under
system allocation exhaustion is not guaranteed. The adapter bounds analysis to
256 UTF-16 units (at most 768 UTF-8 bytes) and rejects interior NULs rather than
allowing silent C-string truncation. Input buffers are zeroized by Rust; upstream
temporary heap buffers are freed normally, with no guaranteed secure erasure.

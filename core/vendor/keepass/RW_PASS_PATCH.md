# RW Pass local patch

Baseline: crates.io `keepass` **0.15.2**, MIT, upstream https://github.com/sseemayer/keepass-rs . Original crate archive checksum: `83630a8882d1f2a8c03ee00911b67904c1b878daf1d51efe3fed133d20fc9b87`. The upstream LICENSE and original/normalized Cargo manifests are retained. This directory contains the source, manifests, README and license; no upstream test vaults or build outputs.

Only these upstream source files differ:

- `src/db/types/group.rs`: adds the original Rust `GroupMut::reorder_children(&[GroupId]) -> Result<bool, InvalidChildGroupOrderError>` method and its error type. It first checks that the requested IDs form a complete, duplicate-free permutation of the existing direct children, returns `false` for identical order, then reconstructs the private ordered `IndexSet`. It changes no parent links, identities, descendants, entry order, metadata or timestamps.
- `src/db/types/mod.rs`: publicly reexports `InvalidChildGroupOrderError`.

KeePass 0.15.2 exposes append-only `move_to` but no public ordered-child mutation. RW Pass uses this small extension for explicit sibling positioning and recursive sorting; all validation and KeePassXC-style move semantics remain in RW Pass's own `vault.rs`. No parser, serializer, cryptographic implementation, KDF, dependency versions or existing upstream methods are changed. The application tests directly cover valid/invalid permutations and save/reopen order preservation.

The behavior reference is KeePassXC `GroupModel::dropMimeData`, `Group::setParent` and `Group::sortChildrenRecursively`; this implementation was independently written in Rust and does not copy GPL source code. Replace this local dependency with upstream once an equivalent ordered-child API is available, retaining the regression tests and order-aware save verification.

# Licensing record

Decided by the owner on 2026-11-03: the license for first-party ManyType code is MIT. This file records what that covers and where the Any Source Available License 1.0 (ASAL) notices stay.

## Files

First-party MIT text with the copyright line `Copyright (c) 2025-2026 Joshua Babb and ManyMath LLC`:

- `LICENSE` (repository root). Names the directories that carry ASAL material and the vendored material with its own terms.
- `apps/ManyType/LICENSE` and `packages/manytype_cli/LICENSE`. Both open with the same ASAL paragraph that `packages/anytype/LICENSE` carries, because the app and the CLI consume `manytype_protocol` and `manytype_core`.
- `packages/anytype/LICENSE`, `packages/anytype_flutter/LICENSE`, `packages/manytype_core/LICENSE`, `packages/manytype_protocol/LICENSE` and the four files under `packages/anytype_flutter/rust/` (unchanged).

ASAL material, unchanged: the object replay files in `packages/manytype_core`, the Dart types generated from Anytype-heart schemas in `packages/manytype_protocol`, the generated code in `packages/anytype_flutter/rust/crates/manytype_proto`, and the license texts under `proto/licenses`, `third_party/licenses` and each package's `licenses/`. ASAL permits use only for Non-Commercial Use or for Commercial Use in Allowed Networks. The root LICENSE says so and points at those directories.

Not changed: `packages/anytype_flutter/cargokit/LICENSE` (vendored cargokit), `docker/any-sync/LICENSE.md`, and the Latin Modern font notices under `apps/ManyType.com/site/assets/brand/fonts/latinmodern/`.

## License fields

- Cargo: `license = "MIT"` in `manytype_core`, `manytype_transport`, `rust/manytype_server` and `rust/manytype_quic_ffi_host`. `manytype_proto` and `manytype_quic_ffi` keep `license-file = "LICENSE"`, because their files carry the ASAL notices that an SPDX string would hide. All of these crates are `publish = false`.
- Pubspecs: pub has no license field and reads the LICENSE file in the package, so no pubspec changed. The four publishable packages (`anytype`, `anytype_flutter`, `manytype_core`, `manytype_protocol`) each have a LICENSE file. `apps/ManyType` and `packages/manytype_cli` are `publish_to: none`.

## Checks

The SPDX `MIT` strings in `manytype_core` and `manytype_transport` match their LICENSE files, which are plain MIT with no ASAL paragraph.

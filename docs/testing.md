# Running the test suite

Use `./tool/melos` from the repository root. This launcher also routes Melos's
internal child commands through the workspace-pinned dependency, so no global
Melos installation is required.

The workspace has three melos test targets:

- **`melos run test`**: runs `dart test` (VM) for every package with a `test/`
  directory. This is the fast inner-loop target: pure Dart, real `dart:io`,
  real FFI, real subprocess harnesses. Some tests additionally require a live
  local `manytype_server` (`rust/manytype_server`, port 33020 by default) or
  the docker any-sync oracle stack (`docker/any-sync/`): see
  `scripts/README.md` for prerequisites.

- **`melos run test:web`**: fetches web test assets (sqlite3.wasm, the drift
  worker bundle) via `packages/anytype/tool/fetch_web_test_assets.dart`
  where needed, then runs `dart test -p chrome -j 1` for every package with a
  `test/` directory. `-j 1` avoids headless-chrome resource contention across
  concurrently loaded browser instances (M014/S05). Both `manytype_core` and
  `manytype_protocol` run their full VM-equivalent suite on chrome.
  `anytype` runs every test that does not require FFI, a live
  network connection, subprocess spawning, or real-filesystem access: those
  are marked `@TestOn('vm')` with a one-line justification comment and are
  automatically skipped by `dart test` on the `chrome` platform. See
  `packages/anytype/test/web/persistence_test.dart` for the end-to-end
  IndexedDB open/write/close/reopen/read acceptance test, exercised through
  the public library entrypoint (`package:anytype/anytype.dart`).
  The CLI's process tests and Flutter app are excluded from this Dart browser
  target; the app has its own Flutter Chrome test.

Browser test assets are generated under the ignored
`packages/anytype/test/web_assets/` directory rather than committed.
The asset tool downloads sqlite3.wasm for the version in the workspace lockfile,
records its source and hash, and compiles the checked-in Drift worker source
with the provisioned Dart SDK before the browser suite runs.

Run either target with `--no-select` in non-interactive contexts (CI, agents)
to skip melos's package picker prompt, e.g. `melos run test:web --no-select`.

- **`melos run test:ci`**: runs `dart test --exclude-tags=round_trip -j 1`
  for every package with a `test/` directory: the VM suite minus tests
  tagged `round_trip` (docker any-sync oracle / live external-server
  integration tests, e.g. `packages/anytype/test/oracle_*.dart`,
  `round_trip_test.dart`, `consensus_service_test.dart`). Every other VM
  test either has no live-infra dependency or self-skips via an env-var
  gate (`MANYTYPE_LIVE_SERVER_TESTS`, `MANYTYPE_RUN_PHASE*`) when its
  prerequisites aren't set up, so `test:ci` is safe to run on a bare
  runner with the Dart and Rust toolchains but no docker/oracle stack.
  `-j 1` is required, not just conventional: some harness tests
  (`phase38_relation_option_test.dart`, `phase39_collection_test.dart`)
  build and start a real `manytype_server` themselves and race on port
  allocation under concurrent test-file execution: `-j 4` reproduced
  intermittent "Address already in use" failures in testing, `-j 1` did
  not.

## SDK archives

`scripts/check_sdk_archives.sh [output-dir]` builds the `manytype_protocol`,
`manytype_core`, `anytype` and `anytype_flutter` publish archives and tests
them from fresh consumers through a disposable local registry: a pure Dart
consumer, a cargo build of the hosted plugin's Rust sources, and a Flutter
desktop app built on the hosted plugin, with loopback syncs on Linux (see
[module boundaries](module-boundaries.md)). It runs on Linux or macOS. The
output directory must be new or empty. The script needs Flutter with the
host's desktop toolchain, Rust 1.88 or newer via rustup, Python 3.11 or newer,
coreutils `timeout` (Homebrew `coreutils` on macOS), and network access to
pub.dev and crates.io; on Linux the app is launched when `xvfb-run` is
installed, and CI (`CI=true`) fails without it. A pass is loopback evidence, not compatibility evidence against an
official Any-Sync deployment.

## App native bridge

The ManyType app gets `manytype_quic_ffi` from `anytype_flutter` on every
platform (see [native FFI packaging](native-ffi-packaging.md)).
`apps/ManyType/tool/native_package_smoke.dart` is an alternate entry point
that loads the bridge, checks the ABI, and round-trips secure storage. It
takes the phase from `MANYTYPE_NATIVE_SMOKE_PHASE` (`write`, then `read` in a
second launch) or, where the environment cannot be set, from
`--dart-define=MANYTYPE_NATIVE_SMOKE_PHASE=...`. It prints
`NATIVE_PACKAGE_SMOKE phase=<p> ffi_abi=2 secure_storage=ok` to stdout and,
through `debugPrint`, to Android logcat.

## Self-hosted oracle stack

The oracle tests and harnesses expect the docker any-sync stack and the
official Anytype CLI image pinned by `docker/any-sync/oracle.lock.env`:

```sh
bash scripts/self_hosted_oracle_pin.sh   # writes docker/any-sync/.env.override, pulls the pinned anytype-cli image
(cd docker/any-sync && make start)
bash scripts/self_hosted_oracle_preflight.sh
```

Without the pin step, `make start` resolves the `prod` any-sync versions
and the preflight rejects the stack. If the stack runs under another compose
project name, export `COMPOSE_PROJECT_NAME` and the preflight and the file
round-trip test look for that project's containers.

## Official client harnesses

Each harness records what it saw under `test_vectors/<phase>/`.

- `scripts/phase42_bidirectional_harness.sh`: twelve scenarios between
  ManyType and the official anytype-cli on the oracle stack, in both
  directions (blocks, statuses and tags with option colors, collections,
  file relations, templates).
- `scripts/phase66_block_kinds_harness.sh`: lists, toggles with nested
  blocks, code, dividers, text links and block moves, in both directions on
  the oracle stack.
- `scripts/phase67_server_backup_restore_harness.sh`: needs no oracle stack.
  ManyType and the official anytype-cli use one manytype_server at once, a
  second official device of the same account reads the account's page, and
  after an offline backup restored onto empty storage a fresh ManyType
  install and a third official device each read their page again.

Not covered yet, because it does not work: one account used by both
ManyType and the official client. From the same recovery phrase, ManyType
signs as the key at `m/44'/2046'/0'` and uses `m/44'/2046'/0'/0'` as its
peer key, while Anytype signs as `m/44'/2046'/0'/0'` (with `m/44'/2046'/0'`
as its master key) and uses a random device peer key. The two clients are
therefore different accounts to the network. Anytype also keeps an account's
spaces in a tech space with per-space read keys, which ManyType does not
read, so ManyType cannot open an account created by an official client.

## CI

`.gitea/workflows/web-tests.yml` runs `melos run test:web` and
`.gitea/workflows/vm-tests.yml` runs `melos run test:ci` on the private primary
forge. Neither workflow provisions Docker or an any-sync oracle stack, so
`round_trip`-tagged and env-var-gated tests require separate configuration.
The manual oracle lane requires a dedicated runner with an isolated rootless
Docker daemon; see [module boundaries](module-boundaries.md). The GitHub mirror
workflows remain owner-operated.

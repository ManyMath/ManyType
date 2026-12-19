# ManyType

ManyType is the Flutter workspace client for the repository's offline-first
Any-Sync implementation. Document change payloads are encrypted before they
are written to the local database. Native recovery phrases are stored through
the operating system's secure credential store; existing plaintext native
configs migrate on their first successful open. The offline web editor keeps
its identity in browser-local storage. Synchronization is opt-in and requires a
real Any-Sync network configuration.

The pure Dart `manytype_cli` package retains its original plaintext
`config.toml` behavior when no `RecoveryPhraseStore` is injected. This keeps
command-line installs compatible, while making the boundary explicit: an
account created by this Flutter app must be opened by a native host that can
read its platform-secure phrase.

## Run and test

From this directory:

```sh
flutter run -d chrome
flutter test
flutter analyze
flutter build web --release
```

The release web output is written to `build/web`.

## The demo workspace

`Explore demo workspace` generates a new recovery phrase and local account on
every launch, then seeds it with editable example content and opens on its
Start here page. It does not connect to or reuse a shared identity. The
recovery phrase is available from Account settings like it is for any other
account.

The demo holds:

- Start here, a short tour of pages, types, properties, collections and
  templates, with tasks to try, a toggle and links to the other pages.
- Projects, a collection of four Project objects with a Status (Planning,
  Active, Done) and Tags in colour. Run my own sync server is a checklist for
  self-hosting with the `manytype_server` build, check-config, serve, backup
  and restore commands from `rust/manytype_server/deploy/RUNBOOK.md` and the
  steps for pointing the app at the server. A test holds the commands to the
  runbook and the service file.
- Reading list, a collection of Book objects with an Author and a Reading
  status. The titles and authors are invented.
- A Meeting notes template for the Meeting note type, and a Weekly check-in
  note made from it.

The seed writes through the same offline commands as the editor
(`lib/src/state/demo_workspace.dart`), one transaction per object, and marks
Start here when it is done. If it is interrupted, the next launch finds what
was already written and finishes the rest. Accounts seeded by older versions
keep their single sample page and get nothing new.

Upgraded installations may still contain the retired public demo identity.
ManyType recognizes only that exact legacy account ID and keeps its warning and
editing/sync restrictions in place; newly generated template accounts are
normal accounts.

## Synchronization

Each account starts with sync **Not configured**. Pasting a valid `client.yml`
marks that account as configured, probing the coordinator reports `Network OK`,
and only a completed sync reports `Synced`. A later local edit returns the
account to `Changes pending` until the next successful sync.

Network configuration, configuration/probe/success timestamps, pending local
changes, and the last error persist with that account. A probe never advances
the successful-sync timestamp, a failed sync preserves the prior success, and
an edit that races a sync remains pending. Forgetting an account removes this
metadata with its local workspace.

Browser workspaces remain offline-only. They retain a browser-local recovery
identity and editable documents, but sync controls are disabled before the
native transport bridge can be instantiated. Configure and run device sync in
a native ManyType app.

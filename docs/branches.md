# Branch map

I wrote this on 2026-11-03 against Gitea `main` at `f87a2165` (git.manymath.com, `sneurlax/manytype`). Nothing here is deleted. "Safe to delete later" means I believe the content is preserved elsewhere, and it still needs the owner's decision.

How I checked: ancestry with `git merge-base --is-ancestor`, tree equality with `git rev-parse <ref>^{tree}`, and patch equivalence with `git cherry manymath/main <branch>` (a `+` line is a commit whose patch is not in main). Patch equivalence is a strong hint of supersession, not proof, so a branch with `+` commits is marked "review first".

Gitea `main` and the `8194899` that the earlier notes name have the same tree (`0ae78c2f`). `8194899` is on GitHub only; `f87a2165` is the same content as the redated line on Gitea.

## Active and release lines

- `main` (`f87a216`): current line. Not for deletion.
- `release/anytype-flutter-0.0.2` (`c33cf12`): same tree as main, 85 redated commits. Kept as the release marker. Safe to delete later: no, until the tag exists.
- `release/anytype-sdk-0.0.2` (`257abb6`): older SDK-only line, 33 commits, every commit patch-equivalent to something in main. Its `packages/anytype` is not what pub.dev serves (the published 0.0.2 matches main, see the archive check). Safe to delete later: yes, after the tag exists.
- `feat/app-anytype-flutter` and `maintenance/app-anytype-flutter` (`c33cf12`): same tree as main, same commit as the flutter release branch. Safe to delete later: yes.
- `feat/app-anytype-flutter-apple` (`d3e40eb`): CocoaPods integration for macOS and iOS, 72 commits, all patch-equivalent to commits in main. The 10 files that differ from main are native-bridge docs, loader code and smoke tooling where main moved on after this branch. Safe to delete later: yes.

## Maintenance and preservation

- `maintenance/module-boundaries` (`25392c7`), `maintenance/fleet-portability` (`fee3398`), `maintenance/seed-refresh-test` (`f359428`), `maintenance/site-font-notices` (`0057938`), `maintenance/windows-test-fixtures` (`0e09d5e`): every commit is patch-equivalent to a commit in main. Safe to delete later: yes.
- `maintenance/protocol-portability` (`b4549e8`) and `preservation/20261029-before-manyui-d5b8881` (`b4549e8`): the phase 1 head. 14 of 15 commits are in main by patch id. The remaining one is `b4549e8f fix(tooling): resolve artifact captures across host path flavors`. Main carries the redated version of the phase 1 work, so I expect it is there under a different diff, but I did not confirm it. Keep `preservation/*` regardless, it is the pre-ManyUI-pin snapshot. Safe to delete later: protocol-portability no, preservation no.
- `maintenance/monorepo` and `refactor/monorepo` (`e3e49d8`, identical): 89 commits, 86 patch-equivalent in main. Three are not: `8bdded5d ci: run workspace analysis, formatting and tests without Melos`, `f51a07d7 build: drop Melos from the workspace`, `d48b77af docs: give the raw workspace commands in place of Melos`. Main still uses Melos (`tool/melos`), so these three look like an abandoned direction rather than a superseded one. Review first. Safe to delete later: no.

## fix branches (2026-10-16)

All eleven are 1 to 23 commits off the old base, and each sits far from main by diff because main was rebuilt. Commits below that are patch-equivalent to main I list as covered.

- `fix/app-test-isolation`, `fix/core-replay`, `fix/infra-harness`, `fix/server-protocol`, `fix/server-storage`: all commits covered. Safe to delete later: yes.
- `fix/app-review` (`ac60df9`): 2 uncovered, `c4addcab fix(app): save title edits to the page that is open` and `e31539c2 fix(app): rename an account without reopening its workspace`. Review first. Safe to delete later: no.
- `fix/ci-baseline` (`d6aed7e`): 1 uncovered, `build(rust): track Cargo.lock`. Main tracks both `Cargo.lock` files, so I expect this is superseded by content. Safe to delete later: yes after a glance.
- `fix/cli-hardening` (`e334b74`): 1 uncovered, `e474e759 build(cli): declare fixnum, protobuf and libcompress`. Review first. Safe to delete later: no.
- `fix/quic-ffi-hardening` (`913e25f`): 1 uncovered, `95c4565f fix(cli): pin node peer IDs when connecting from a network config`. Review first. Safe to delete later: no.

## History lines

- `backdated` (`371024c`, 406 commits, first commit 2025-10-04): the earlier redated history up to `deps(rust): refresh Cargo.lock`, 2026-10-18. It is the merge base with the phase 1 line and an ancestor of main. Its tree differs from main (645 files). Preserved by ancestry. Safe to delete later: yes.
- `backdated-again` (`9dd5bf3`, 292 commits, 2026-07-12): the second redating, an ancestor of main, tree differs from main (787 files). Preserved by ancestry, and the `os-reinstall-backup-20260819/*/heads/{main,backdated-again}` and `worktree-heads/wt-ManyType--d442777f61d0` refs point at the same commit. Safe to delete later: yes.
- `main-compressed` (`c0aafb9`, 292 commits, 2026-07-13): same root commit as `backdated-again` (`c9d0b1c2`) and the same commit count. Its tip is `fix(test): isolate generated harness artifacts`, a different commit from the `backdated-again` tip with the same subject. Not an ancestor of main, tree differs from main (787 files), merge base with main is `54c3e88`. It is a compressed variant of the same history and is not preserved anywhere else except `os-reinstall-backup-20260819/*/heads/main-compressed`. Safe to delete later: no.

## Backups and agent worktrees

- `backup/atomic-cleanup-20260406-1` (`7bfae80`, 118 commits ahead) and `backup/wip/manytype-manytype-.claude-worktrees-agent-a15eba70/20260625T192427Z` (`e360229`): explicit safety backups of dirty or pre-cleanup state. Safe to delete later: no.
- `os-reinstall-backup-20260819/*` (four refs): copies taken before the OS reinstall, at `9dd5bf3` and `c0aafb9`. Safe to delete later: no.
- `worktree-agent-*` (22 branches, 2026-03-27 to 2026-04-03): per-plan agent branches from the early Rust and Dart phases, commit subjects like `docs(04-04): complete sync and read CLI commands plan`. They are 10 to 103 commits ahead of main and hold the pre-redate originals of that work. I did not check them one by one. Safe to delete later: no, keep as the early history until the owner says otherwise.

## Per-commit decisions (2026-11-03)

The commits not patch-equivalent to main (`git cherry manymath/main <branch>`), one row each. The request counted twelve; there are nine distinct commits. The three Melos commits also sit at the tip of `refactor/monorepo` (identical to `maintenance/monorepo`), which makes twelve if each branch's entries are counted, and `preservation/20261029-before-manyui-d5b8881` repeats `b4549e8f`. This is a table only; nothing was merged, and the branches stay on the remote.

| Branch | Commit | Subject | Decision | Reason |
|---|---|---|---|---|
| `fix/app-review` | `c4addcab` | fix(app): save title edits to the page that is open | drop | Main already keys the detail view by object id, keys blocks by block id and saves through the latest commit; its object_detail_view_test.dart exists. |
| `fix/app-review` | `e31539c2` | fix(app): rename an account without reopening its workspace | drop | Main's rename() already invalidates only accountsProvider; account_edit_test.dart and root_gate_test.dart exist. |
| `fix/cli-hardening` | `e474e759` | build(cli): declare fixnum, protobuf and libcompress | drop | Main's manytype_cli pubspec already declares all three, and the edited command files no longer exist. |
| `fix/quic-ffi-hardening` | `95c4565f` | fix(cli): pin node peer IDs when connecting from a network config | drop | It edits CLI commands and sync_service.dart that main removed (main's CLI lib/src holds only account_parser.dart); peer ID handling lives in packages/anytype/lib/src/peer_id.dart. Port the idea fresh if wanted. |
| `fix/ci-baseline` | `d6aed7ec` | build(rust): track Cargo.lock | drop | Main tracks rust/Cargo.lock and the bridge Cargo.lock. |
| `maintenance/protocol-portability` | `b4549e8f` | fix(tooling): resolve artifact captures across host path flavors | drop | Main's scripts/artifact_paths.py already classifies POSIX, Windows drive and UNC spellings independently of the host. |
| `maintenance/monorepo (also refactor/monorepo)` | `8bdded5d` | ci: run workspace analysis, formatting and tests without Melos | drop | Main's workflows and melos scripts still use Melos; this only works together with the next commit. Revisit as a set if Melos is retired. |
| `maintenance/monorepo (also refactor/monorepo)` | `f51a07d7` | build: drop Melos from the workspace | drop | Main keeps the melos dev dependency, lockfile entries and tool/melos launchers; removing them is a separate decision. |
| `maintenance/monorepo (also refactor/monorepo)` | `d48b77af` | docs: give the raw workspace commands in place of Melos | drop | Describes the Melos-free layout, so it is wrong for main while Melos stays. |

All nine are drop for main. Dropping a commit here does not make its branch deletable: the review-first marks above stand until the owner deletes branches.

# ManyType private sync canary

This package is only for a private two-device canary. The binary rejects
`deployment_mode = "production"`; do not put its QUIC listener on an
unrestricted public address, publish it through a public tunnel, or describe a
canary as proven until both intended devices complete the sync exercise.

## Build and validate

From `rust/`:

```sh
cargo fmt --all -- --check
cargo clippy --locked -p manytype_server --all-targets -- -D warnings
cargo test --workspace --locked
cargo build --release --locked -p manytype_server
./manytype_server/deploy/test-deployment.sh
```

The smoke starts the release binary on loopback, checks minimal health and
readiness responses, proves that the data lock blocks a live backup, sends
`SIGTERM`, checks the structured shutdown event, and performs a backup/restore.

## Private host preparation

Record the authenticated account identity and transport peer ID from a device
using the canary recovery phrase. `Identity.fromMnemonic` deterministically
derives the same transport peer identity on both same-phrase devices, so that
peer ID and account identity go in one `[[allowed_principals]]` table. The
server matches each connection against a complete pair; it never combines peer
IDs and accounts from separate allowlists. The values are identifiers, not
recovery phrases or private keys. Never put a recovery phrase, identity seed,
or server `identity.key` in the configuration.

Space ownership is bound to the account identity, so every device that proves
the owner account may use the account's spaces. The official Anytype client
uses a random device key, so its peer ID differs from ManyType's even for the
same account. To admit it in `private_canary` mode, add a second
`[[allowed_principals]]` table with that device's peer ID and the same account
identity. Devices that prove a different account remain denied.

Use a host reachable only through the operator's private network or an IP
allowlisted firewall. Permit inbound UDP/33020 only from the two device egress
addresses or the private VPN subnet. Keep TCP/33021 on loopback. A Cloudflare
HTTP tunnel cannot carry this QUIC/UDP protocol and is not part of this canary.

Create the service user and configuration:

```sh
sudo useradd --system --home-dir /var/lib/manytype --shell /usr/sbin/nologin manytype
sudo install -d -o manytype -g manytype -m 0700 /var/lib/manytype
sudo install -d -o root -g manytype -m 0750 /etc/manytype
sudo install -o root -g root -m 0755 target/release/manytype_server /usr/local/bin/manytype_server
sudo install -o root -g manytype -m 0640 manytype_server/deploy/server.toml.example /etc/manytype/server.toml
sudo install -o root -g root -m 0644 manytype_server/deploy/manytype-server.service /etc/systemd/system/manytype-server.service
```

Replace every placeholder in `/etc/manytype/server.toml`, set the private host
address advertised by `quic_listen`, then validate before enabling anything:

```sh
sudo -u manytype /usr/local/bin/manytype_server check-config --config /etc/manytype/server.toml
sudo systemctl daemon-reload
sudo systemctl enable --now manytype-server.service
curl --fail http://127.0.0.1:33021/healthz
curl --fail http://127.0.0.1:33021/readyz
journalctl -u manytype-server.service -o json-pretty
```

Keep `max_sync_state_bytes` and `max_file_index_bytes` explicit in the deployed
configuration. They bound logical durable sync payload/index growth and file
binding metadata, including zero-byte blobs and repeated fresh file IDs. The
server reconciles the file-index counter and rejects an already-over-limit
database at startup. These are logical single-process budgets with conservative
per-entry overhead; continue monitoring filesystem usage because Redb pages,
filesystem allocation, and stale pages are not represented by the counters.

Keep all three transport deadlines explicit as shown in the example config.
`connection_setup_timeout_seconds` bounds QUIC establishment, the first stream,
and credential authentication while a connection permit is held.
`stream_setup_timeout_seconds` bounds DRPC protocol negotiation, and
`stream_io_timeout_seconds` bounds each DRPC frame write and each wait for the
next complete frame. The read deadline starts when the server begins waiting,
not when a frame's first byte arrives, so it also covers idle time. A call that
receives nothing for that long, such as a quiet subscription stream, fails with
a DRPC error frame and an `rpc_failed` event, and the client must call again; a
stream that stays idle between calls, such as a pooled client connection, is
closed with `stage=stream_read`. Timeout rejections are emitted as structured
`connection_rejected` or `stream_rejected` events with
`reason=deadline_exceeded`. Do not raise a setup deadline above 60 seconds or
the frame I/O deadline above 300 seconds; the configuration validator rejects
larger values.

The official Anytype client accepts a coordinator only when the network id
equals the address of the coordinator's key. The `server_ready` event reports
that value as `network_address`, and the server logs
`network_id_differs_from_address` while `network_id` is anything else. After
the first start, copy `network_address` into `network_id`, use the same value
as `id` and `networkId` in the client network file, and restart.

The first start creates `/var/lib/manytype/identity.key` once with mode `0600`.
Changing or deleting it changes the server peer identity and invalidates the
address clients trust.

## Backup and restore

Snapshots are offline by design. They contain sync Redb files and file blobs,
but not `identity.key`. Keep the identity key in the host's separate encrypted
system backup.

```sh
sudo systemctl stop manytype-server.service
sudo -u manytype manytype_server backup --config /etc/manytype/server.toml --output /srv/backups/manytype-$(date +%Y%m%dT%H%M%SZ)
sudo systemctl start manytype-server.service
```

Restore validates the snapshot format and both database schemas in a staging
directory before replacing current data:

```sh
sudo systemctl stop manytype-server.service
sudo -u manytype manytype_server restore --config /etc/manytype/server.toml --input /srv/backups/manytype-SNAPSHOT --force
sudo systemctl start manytype-server.service
curl --fail http://127.0.0.1:33021/readyz
```

Sync schema version 2 persists the owner account identity together with the
transport peer ID. Version 1 stored only the peer ID and is rejected at startup
and restore because the missing account binding cannot be inferred safely. No
automatic migration is provided: start this private canary with fresh state and
create a new backup before relying on restore.

## Canary proof

Use a disposable workspace with a text object, a separate deletion target, and
a small attachment. Configure device A, sync, then configure device B with the
same account and confirm both objects and the attachment arrive. Edit on B and
confirm the change arrives on A. Restart the service and both clients, repeat
one edit in each direction, then delete the target on A and confirm the deletion
arrives on B. Capture timestamps and the `server_ready`, authorization failure
(from a non-allowlisted test peer), and `shutdown_complete` journal events.
Finally, perform an offline backup, delete only the disposable server data,
restore, clear B's local database, and confirm the surviving object, attachment,
and deletion all replay from restored server state.

[`manytier-overlay-two-home.json`](../../../test_vectors/private-canary/manytier-overlay-two-home.json)
records this workflow over the private ManyTier network with two isolated client
home volumes, fresh native processes, an overlay-only server listener, and a
separate denied identity. It proves the locally controllable transport, CRDT,
attachment, restart, deletion, authorization, and restore gates for one shared
recovery-derived account configuration.

That capture uses one Docker network namespace on one workstation, so it does
not prove operation from two physical devices. Before calling the physical
two-device trial complete, repeat the same workflow from two native devices and
record their private-overlay reachability plus observed convergence. The
automated capture does not authorize public deployment; public deployment
remains prohibited.

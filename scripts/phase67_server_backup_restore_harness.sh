#!/usr/bin/env bash

set -euo pipefail

# Phase 67: manytype_server with the official client and ManyType at once,
# then an offline backup restored onto empty storage.
#
#   1. manytype_server starts with network_id set to its network address, the
#      value official clients check against the coordinator's key.
#   2. ManyType creates a page and syncs its own space.
#   3. The official anytype-cli creates a bot account and a page in its own
#      space. A second official device for the same account (a fresh data
#      directory, so a new device key and peer ID) logs in with the account
#      key and must see that page.
#   4. The server stops, `manytype_server backup` writes a snapshot, and
#      `manytype_server restore` puts it into a new, empty data directory.
#   5. On the restored server a fresh ManyType install with the same recovery
#      phrase and a third official device for the same account must each see
#      their page again.
#
# Needs no other stack. Uses QUIC 127.0.0.1:${PHASE67_PORT:-8742}, health on
# the next port, and the official CLI's usual 31010-31012.

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck disable=SC1091
source "$ROOT_DIR/scripts/lib/self_hosted_oracle.sh"

PORT="${PHASE67_PORT:-8742}"
HEALTH_PORT="$((PORT + 1))"
ARTIFACT_DIR="$ROOT_DIR/test_vectors/phase67"
SERVER_BIN="$ROOT_DIR/rust/target/debug/manytype_server"
# Development-only fixed server identity, so the peer ID and network address
# stay the same across the restore.
SERVER_SEED="0606060606060606060606060606060606060606060606060606060606060606"

TMPDIR="$(mktemp -d)"
NETWORK_YML="$TMPDIR/network.yml"
PROBE_BIN="$TMPDIR/official_client_grpc_probe"
BACKUP_DIR="$TMPDIR/backup"
CLI_NAME="phase67-anytype-cli-$$"
SERVER_PID=""
NO_HOSTS=()

cleanup() {
  docker rm -f "$CLI_NAME" >/dev/null 2>&1 || true
  stop_server
  if [[ "${KEEP_TMPDIR:-0}" != "1" ]]; then
    rm -rf "$TMPDIR" >/dev/null 2>&1 || true
  else
    printf 'Kept tempdir: %s\n' "$TMPDIR"
  fi
}
trap cleanup EXIT

fail() {
  printf 'FAIL: %s\n' "$1" >&2
  exit 1
}

stop_server() {
  if [[ -n "${SERVER_PID:-}" ]]; then
    kill "$SERVER_PID" >/dev/null 2>&1 || true
    wait "$SERVER_PID" 2>/dev/null || true
    SERVER_PID=""
  fi
}

write_server_config() {
  local path="$1"
  local data_dir="$2"
  local network_id="$3"
  cat >"$path" <<EOF
deployment_mode = "development"
network_id = "$network_id"
quic_listen = "127.0.0.1:$PORT"
health_listen = "127.0.0.1:$HEALTH_PORT"
data_dir = "$data_dir"
identity_seed = "$SERVER_SEED"
EOF
}

# Starts the server on config $1, logging to $2, and waits for server_ready.
start_server() {
  local config="$1"
  local log="$2"
  stdbuf -oL -eL "$SERVER_BIN" "$config" >"$log" 2>&1 &
  SERVER_PID=$!
  for _ in $(seq 1 60); do
    if grep -q '"event":"server_ready"' "$log"; then
      return 0
    fi
    sleep 0.5
  done
  sed -n '1,80p' "$log" >&2 || true
  fail "manytype_server did not become ready"
}

ready_field() {
  python3 - "$1" "$2" <<'PY'
import json, sys
for line in open(sys.argv[1]):
    try:
        event = json.loads(line)
    except ValueError:
        continue
    fields = event.get("fields", {})
    if fields.get("event") == "server_ready":
        print(fields.get(sys.argv[2], ""))
        break
PY
}

write_network_yml() {
  python3 - "$NETWORK_YML" "$1" "$2" "$PORT" <<'PY'
import sys
path, peer, network, port = sys.argv[1:]
lines = [f"id: {network}", f"networkId: {network}", "nodes:"]
for kind in ["coordinator", "tree", "file", "consensus"]:
    lines += [
        f"  - peerId: {peer}",
        "    addresses:",
        f"      - 127.0.0.1:{port}",
        f"      - quic://127.0.0.1:{port}",
        "    types:",
        f"      - {kind}",
    ]
open(path, "w").write("\n".join(lines) + "\n")
PY
}

run_cli() {
  local home="$1"
  shift
  oracle_run_cli "$home" "$@"
}

official_cli() {
  local root="$1"
  shift
  oracle_run_official_cli "$root" "$NETWORK_YML" NO_HOSTS "$@"
}

start_official() {
  local root="$1"
  mkdir -p "$root"
  oracle_start_cli_service "$CLI_NAME" "$root" "$NETWORK_YML" NO_HOSTS
  oracle_wait_for_grpc 60 1 || fail 'anytype-cli gRPC did not become ready'
}

wait_official_session() {
  oracle_fix_official_config_permissions "$1"
  oracle_wait_for_cli_session "$1" "$NETWORK_YML" NO_HOSTS 60 1 ||
    fail 'official CLI session did not become ready'
}

# A new device for the official account: a fresh data directory holding only
# the account key, which `anytype serve` logs in with when it starts. (`auth
# login` can miss the account event on a fast local recover and time out.)
login_official_device() {
  local root="$1"
  mkdir -p "$root"
  python3 -c '
import json, sys
source = json.load(open(sys.argv[1]))
json.dump({"accountKey": source["accountKey"], "networkConfigPath": "/etc/anytype/network.yml"}, open(sys.argv[2], "w"))
' "$OFFICIAL_ROOT_1/config.json" "$root/config.json"
  chmod 600 "$root/config.json"
  start_official "$root"
  wait_official_session "$root"
}

stop_official() {
  docker rm -f "$CLI_NAME" >/dev/null 2>&1 || true
}

# Polls object-show from the official device whose data is in $1 until the
# object has name $3, writing the last answer to $2.
wait_official_page() {
  local root="$1"
  local output="$2"
  local expected_name="$3"
  for _ in $(seq 1 60); do
    oracle_run_probe_binary "$PROBE_BIN" "$root" object-show \
      --space-id "$OFFICIAL_SPACE_ID" --object-id "$OFFICIAL_OBJECT_ID" >"$output" 2>/dev/null || true
    if python3 - "$output" "$expected_name" <<'PY'
import json, sys
try:
    data = json.load(open(sys.argv[1]))
except Exception:
    raise SystemExit(1)
ok = not data.get("error_code") and data.get("root_details", {}).get("name") == sys.argv[2]
raise SystemExit(0 if ok else 1)
PY
    then
      return 0
    fi
    sleep 2
  done
  return 1
}

# Waits until the server log $1 gains no stored change for 20 seconds.
wait_server_quiet() {
  local log="$1"
  local last=-1
  local quiet=0
  for _ in $(seq 1 90); do
    local count
    count="$(grep -c 'store_change' "$log" || true)"
    if [[ "$count" == "$last" ]]; then
      quiet=$((quiet + 2))
      if ((quiet >= 20)); then
        return 0
      fi
    else
      quiet=0
      last="$count"
    fi
    sleep 2
  done
  return 1
}

# Syncs the ManyType install in $1 and lists its objects into $2 until the
# page named $3 appears.
wait_manytype_page() {
  local home="$1"
  local output="$2"
  local expected_name="$3"
  for _ in $(seq 1 20); do
    run_cli "$home" --server "127.0.0.1:$PORT" --network-config "$NETWORK_YML" sync >/dev/null 2>&1 || true
    run_cli "$home" list >"$output" 2>/dev/null || true
    if grep -Fq "$expected_name" "$output"; then
      return 0
    fi
    sleep 2
  done
  return 1
}

printf '=== Phase 67: manytype_server backup and restore with both clients ===\n\n'

mkdir -p "$ARTIFACT_DIR"
rm -f "$ARTIFACT_DIR"/*.json "$ARTIFACT_DIR"/*.txt
oracle_export_runtime_env

printf 'Building manytype_server and the official probe...\n'
(cd "$ROOT_DIR/rust" && cargo build --offline -p manytype_server >/dev/null)
oracle_build_probe_binary "$PROBE_BIN"

PREFIX="phase67-$(date +%s%N)"
STARTED_AT="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
MANYTYPE_PAGE="$PREFIX manytype page"
OFFICIAL_PAGE="$PREFIX official page"

# The network address only depends on the server key, so read it from a
# first start and then use it as the network id.
printf 'Starting manytype_server...\n'
mkdir -p "$TMPDIR/probe-data" "$TMPDIR/data"
write_server_config "$TMPDIR/probe.toml" "$TMPDIR/probe-data" "manytype-phase67"
start_server "$TMPDIR/probe.toml" "$TMPDIR/probe-server.log"
NETWORK_ADDRESS="$(ready_field "$TMPDIR/probe-server.log" network_address)"
stop_server
[[ "$NETWORK_ADDRESS" == N* ]] || fail 'server_ready did not report a network address'

write_server_config "$TMPDIR/server.toml" "$TMPDIR/data" "$NETWORK_ADDRESS"
start_server "$TMPDIR/server.toml" "$TMPDIR/server.log"
PEER_ID="$(ready_field "$TMPDIR/server.log" peer_id)"
write_network_yml "$PEER_ID" "$NETWORK_ADDRESS"
if grep -q '"event":"network_id_differs_from_address"' "$TMPDIR/server.log"; then
  fail 'server reported a network id that official clients reject'
fi

printf 'ManyType creates a page in its own space...\n'
MANYTYPE_HOME="$TMPDIR/manytype-home"
mkdir -p "$MANYTYPE_HOME"
run_cli "$MANYTYPE_HOME" init >/dev/null
run_cli "$MANYTYPE_HOME" --server "127.0.0.1:$PORT" create "$MANYTYPE_PAGE" >/dev/null
oracle_seed_live_space "$MANYTYPE_HOME" "$NETWORK_YML" 3
wait_manytype_page "$MANYTYPE_HOME" "$ARTIFACT_DIR/manytype_before_list.txt" "$MANYTYPE_PAGE" ||
  fail 'ManyType did not list its own page'
MANYTYPE_SPACE_ID="$(oracle_identity_json "$MANYTYPE_HOME" | oracle_json_stdin_field space_id)"

printf 'Official client creates an account and a page in its own space...\n'
OFFICIAL_ROOT_1="$TMPDIR/official-device-1"
start_official "$OFFICIAL_ROOT_1"
oracle_create_official_account "$OFFICIAL_ROOT_1" "$NETWORK_YML" NO_HOSTS phase67-bot >/dev/null
wait_official_session "$OFFICIAL_ROOT_1"
OFFICIAL_SPACE_ID="$(official_cli "$OFFICIAL_ROOT_1" space list | grep -oE 'bafy[a-z0-9]+\.[a-z0-9]+' | head -1)"
[[ -n "$OFFICIAL_SPACE_ID" ]] || fail 'official client listed no space'
oracle_run_probe_binary "$PROBE_BIN" "$OFFICIAL_ROOT_1" object-create \
  --space-id "$OFFICIAL_SPACE_ID" --name "$OFFICIAL_PAGE" >"$ARTIFACT_DIR/official_device1_create.json"
OFFICIAL_OBJECT_ID="$(oracle_json_file_field "$ARTIFACT_DIR/official_device1_create.json" object_id)"
[[ -n "$OFFICIAL_OBJECT_ID" ]] || fail 'official object-create returned no object id'
wait_official_page "$OFFICIAL_ROOT_1" "$ARTIFACT_DIR/official_device1_show.json" "$OFFICIAL_PAGE" ||
  fail 'official device 1 could not read its page'
# The official client pushes some of its account's objects lazily, and a
# second device needs all of them. Wait until the server has stored no new
# change for 20 seconds.
wait_server_quiet "$TMPDIR/server.log" ||
  fail 'the official client kept pushing changes for too long'
stop_official

printf 'A second official device for the same account reads the page...\n'
OFFICIAL_ROOT_2="$TMPDIR/official-device-2"
login_official_device "$OFFICIAL_ROOT_2"
wait_official_page "$OFFICIAL_ROOT_2" "$ARTIFACT_DIR/official_device2_show.json" "$OFFICIAL_PAGE" ||
  fail 'a second device of the same account did not see the page'
stop_official

printf 'Backing up the stopped server and restoring onto empty storage...\n'
stop_server
"$SERVER_BIN" backup --config "$TMPDIR/server.toml" --output "$BACKUP_DIR" >"$TMPDIR/backup.log" 2>&1 ||
  fail 'manytype_server backup failed'
cp "$BACKUP_DIR/manifest.json" "$ARTIFACT_DIR/backup_manifest.json"
mkdir -p "$TMPDIR/restored-data"
write_server_config "$TMPDIR/restored.toml" "$TMPDIR/restored-data" "$NETWORK_ADDRESS"
"$SERVER_BIN" restore --config "$TMPDIR/restored.toml" --input "$BACKUP_DIR" --force >"$TMPDIR/restore.log" 2>&1 ||
  fail 'manytype_server restore failed'
start_server "$TMPDIR/restored.toml" "$TMPDIR/restored-server.log"
[[ "$(ready_field "$TMPDIR/restored-server.log" peer_id)" == "$PEER_ID" ]] ||
  fail 'the restored server has a different peer id'

printf 'A fresh ManyType install restores the account from its phrase...\n'
MANYTYPE_HOME_2="$TMPDIR/manytype-home-restored"
mkdir -p "$MANYTYPE_HOME_2/.manytype"
grep '^mnemonic = ' "$MANYTYPE_HOME/.manytype/config.toml" >"$MANYTYPE_HOME_2/.manytype/config.toml"
printf 'server_address = "127.0.0.1:%s"\n' "$PORT" >>"$MANYTYPE_HOME_2/.manytype/config.toml"
chmod 600 "$MANYTYPE_HOME_2/.manytype/config.toml"
wait_manytype_page "$MANYTYPE_HOME_2" "$ARTIFACT_DIR/manytype_after_restore_list.txt" "$MANYTYPE_PAGE" ||
  fail 'ManyType did not get its page back from the restored server'

printf 'A third official device reads the page from the restored server...\n'
OFFICIAL_ROOT_3="$TMPDIR/official-device-3"
login_official_device "$OFFICIAL_ROOT_3"
wait_official_page "$OFFICIAL_ROOT_3" "$ARTIFACT_DIR/official_after_restore_show.json" "$OFFICIAL_PAGE" ||
  fail 'the official client did not get its page back from the restored server'
stop_official


python3 - "$ARTIFACT_DIR/backup-restore-compatibility.json" <<PY
import json, sys
summary = {
    "scenario": "manytype_server shared by ManyType and the official client, then backup and restore",
    "started_at": "$STARTED_AT",
    "finished_at": "$(date -u +%Y-%m-%dT%H:%M:%SZ)",
    "anytype_cli_image": "$ORACLE_ANYTYPE_IMAGE",
    "manytype_server_revision": "$(git -C "$ROOT_DIR" rev-parse HEAD)",
    "manytype_server_tree_dirty": $( [[ -n "$(git -C "$ROOT_DIR" status --porcelain -- rust packages/anytype_flutter/rust)" ]] && echo True || echo False ),
    "server_peer_id": "$PEER_ID",
    "network_id": "$NETWORK_ADDRESS",
    "manytype_space_id": "$MANYTYPE_SPACE_ID",
    "official_space_id": "$OFFICIAL_SPACE_ID",
    "official_object_id": "$OFFICIAL_OBJECT_ID",
    "checks": {
        "manytype_lists_its_page_before_backup": True,
        "official_device_1_reads_its_page": True,
        "official_device_2_same_account_reads_the_page": True,
        "backup_and_restore_onto_empty_storage": True,
        "restored_server_keeps_peer_id": True,
        "manytype_fresh_install_reads_its_page_after_restore": True,
        "official_device_3_reads_its_page_after_restore": True,
    },
}
json.dump(summary, open(sys.argv[1], "w"), indent=2)
open(sys.argv[1], "a").write("\n")
PY

printf '\nPhase 67 passed.\n'

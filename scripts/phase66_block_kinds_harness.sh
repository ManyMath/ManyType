#!/usr/bin/env bash

set -euo pipefail

# Phase 66: the block kinds the ManyType editor writes, checked against the
# self-hosted official stack in both directions.
#
#   - Manytype-authored -> official-observed: bulleted and numbered list
#     items, a toggle with a block nested in it, a code block, a divider, a
#     text link, and a moved block, read back through the official client's
#     block tree (styles, nesting, order and Link marks).
#   - official-authored -> Manytype-observed: the same kinds written through
#     the official client's block RPCs, read back through ManyType's
#     structured replay (the view the app's editor uses).

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck disable=SC1091
source "$ROOT_DIR/scripts/lib/self_hosted_oracle.sh"

NETWORK_CONFIG_SRC="$ROOT_DIR/docker/any-sync/etc/client.yml"
ARTIFACT_DIR="$ROOT_DIR/test_vectors/phase66"
RUNTIME_METADATA_PATH="$ARTIFACT_DIR/runtime-metadata.json"
TOOL="$ROOT_DIR/packages/manytype_cli/tool/phase66_block_kinds.dart"

TMPDIR="$(mktemp -d)"
MANYTYPE_HOME="$TMPDIR/manytype-home"
OFFICIAL_ROOT="$TMPDIR/anytype-root"
NETWORK_YML="$TMPDIR/network.yml"
PROBE_BIN="$TMPDIR/official_client_grpc_probe"
INVITE_JSON="$TMPDIR/invite.json"
PUBLISH_JSON="$TMPDIR/publish.json"
CLI_NAME="phase66-anytype-cli-$$"

cleanup() {
  docker rm -f "$CLI_NAME" >/dev/null 2>&1 || true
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

run_cli() {
  local home="$1"
  shift
  oracle_run_cli "$home" "$@"
}

run_tool() {
  HOME="$MANYTYPE_HOME" dart run "$TOOL" "$@"
}

run_probe() {
  local action="$1"
  shift
  oracle_run_probe_binary "$PROBE_BIN" "$OFFICIAL_ROOT" "$action" "$@"
}

# Waits until the JSON in $2, refreshed by the command after $3, satisfies
# the Python expression $1 (with `data` bound to the JSON).
wait_for_json() {
  local expr="$1"
  local output_file="$2"
  local failure_message="$3"
  shift 3
  for _ in $(seq 1 60); do
    "$@" >"$output_file" 2>/dev/null || true
    if python3 - "$output_file" "$expr" <<'PY'
import json, os, sys
try:
    data = json.load(open(sys.argv[1]))
except Exception:
    raise SystemExit(1)
safe = {"any": any, "all": all, "len": len, "next": next, "str": str, "dict": dict, "list": list}
scope = {"__builtins__": {}, "data": data, "env": os.environ, **safe}
raise SystemExit(0 if eval(sys.argv[2], scope, {}) else 1)
PY
    then
      return 0
    fi
    sleep 2
  done
  fail "$failure_message"
}

json_field() {
  python3 -c 'import json,sys; v=json.load(open(sys.argv[1])).get(sys.argv[2], ""); print("" if v is None else v)' "$1" "$2"
}

printf '=== Phase 66: editor block kinds against the official client ===\n\n'

oracle_run_preflight
mkdir -p "$ARTIFACT_DIR" "$MANYTYPE_HOME" "$OFFICIAL_ROOT"
rm -f "$ARTIFACT_DIR"/*.json
cp "$NETWORK_CONFIG_SRC" "$NETWORK_YML"
oracle_export_runtime_env

printf 'Building official probe binary...\n'
oracle_build_probe_binary "$PROBE_BIN"

oracle_compose_up
ADD_HOST_ARGS=()
oracle_populate_add_host_args ADD_HOST_ARGS

PREFIX="phase66-$(date +%s%N)"
SCENARIO_STARTED_AT="$(date -u +%Y-%m-%dT%H:%M:%SZ)"

printf 'Preparing Manytype home and shared space...\n'
run_cli "$MANYTYPE_HOME" init >/dev/null
run_cli "$MANYTYPE_HOME" create "${PREFIX}-seed" >/dev/null
oracle_seed_live_space "$MANYTYPE_HOME" "$NETWORK_CONFIG_SRC" 10
run_cli "$MANYTYPE_HOME" --network-config "$NETWORK_CONFIG_SRC" sync >/dev/null

SPACE_ID="$(oracle_identity_json "$MANYTYPE_HOME" | oracle_json_stdin_field space_id)"
oracle_generate_invite_from_home "$MANYTYPE_HOME" "$PREFIX" "manytype" "$INVITE_JSON"
oracle_publish_invite "$MANYTYPE_HOME" "$NETWORK_YML" "$INVITE_JSON" "$PUBLISH_JSON" writer
INVITE_URL="$(oracle_invite_url_from_json "$PUBLISH_JSON")"
NETWORK_ID="$(sed -n 's/^networkId: //p' "$NETWORK_YML" | head -1)"
[[ -n "$INVITE_URL" && -n "$NETWORK_ID" ]] || fail 'could not prepare the invite'

printf 'Starting official anytype-cli service...\n'
oracle_start_cli_service "$CLI_NAME" "$OFFICIAL_ROOT" "$NETWORK_YML" ADD_HOST_ARGS
oracle_wait_for_grpc || fail 'anytype-cli gRPC did not become ready'
oracle_create_official_account "$OFFICIAL_ROOT" "$NETWORK_YML" ADD_HOST_ARGS phase66-bot >/dev/null
oracle_wait_for_cli_session "$OFFICIAL_ROOT" "$NETWORK_YML" ADD_HOST_ARGS || fail 'official CLI session did not become ready'

printf 'Joining the Manytype space from the official client...\n'
run_probe space-join --invite-url "$INVITE_URL" --network-id "$NETWORK_ID" --space-id "$SPACE_ID" \
  >"$ARTIFACT_DIR/official-join.json"
[[ -z "$(json_field "$ARTIFACT_DIR/official-join.json" error_code)" ]] || fail 'SpaceJoin returned an error'
sleep 5

# ---------------------------------------------------------------------------
printf 'Scenario 1/2: Manytype-authored block kinds -> official block tree...\n'
run_cli "$MANYTYPE_HOME" --network-config "$NETWORK_CONFIG_SRC" create --sync "$PREFIX manytype blocks" \
  >"$TMPDIR/m2o-create.txt"
M2O_OBJECT_ID="$(sed -n 's/^Created [^:]*: //p' "$TMPDIR/m2o-create.txt" | head -1)"
[[ -n "$M2O_OBJECT_ID" ]] || fail 'could not parse the Manytype object id'
run_tool author --object-id "$M2O_OBJECT_ID" --prefix "$PREFIX" >"$ARTIFACT_DIR/manytype_to_official_authored.json"
run_cli "$MANYTYPE_HOME" --network-config "$NETWORK_CONFIG_SRC" sync >/dev/null

M2O_EXPR="$(python3 - "$ARTIFACT_DIR/manytype_to_official_authored.json" <<'PY'
import json, sys
a = json.load(open(sys.argv[1]))
# by: block id -> block; parent: child id -> parent id. The content must sit
# directly under the page root, as the official editor puts it.
print(f'''(lambda by, parent: all([
  by.get({a["bulleted"]!r}, {{}}).get("style") == "Marked",
  by.get({a["numbered"]!r}, {{}}).get("style") == "Numbered",
  by.get({a["toggle"]!r}, {{}}).get("style") == "Toggle",
  by.get({a["code"]!r}, {{}}).get("style") == "Code",
  by.get({a["divider"]!r}, {{}}).get("kind") == "div",
  {a["nested"]!r} in by.get({a["toggle"]!r}, {{}}).get("children_ids", []),
  any(m.get("type") == "Link" and m.get("param") == {a["link_url"]!r} and m.get("from") == {a["link_start"]} and m.get("to") == {a["link_end"]} for m in by.get({a["linked"]!r}, {{}}).get("marks", [])),
  all(parent.get(i) == data.get("root_id") for i in [{a["code"]!r}, {a["bulleted"]!r}, {a["numbered"]!r}, {a["toggle"]!r}, {a["divider"]!r}, {a["linked"]!r}]),
  [i for i in by.get(data.get("root_id"), {{}}).get("children_ids", []) if i in {a["expected_order"]!r}] == [i for i in {a["expected_order"]!r} if i != {a["nested"]!r}],
]))({{b["id"]: b for b in data.get("block_tree", [])}}, {{c: b["id"] for b in data.get("block_tree", []) for c in b.get("children_ids", [])}})''')
PY
)"

wait_for_json "$M2O_EXPR" "$ARTIFACT_DIR/manytype_to_official_show.json" \
  'official client did not show the Manytype-authored block kinds under the page root' \
  run_probe object-show --space-id "$SPACE_ID" --object-id "$M2O_OBJECT_ID"

# ---------------------------------------------------------------------------
printf 'Scenario 2/2: official-authored block kinds -> Manytype replay...\n'
run_probe object-create --space-id "$SPACE_ID" --name "$PREFIX official blocks" >"$TMPDIR/o2m-create.json"
O2M_OBJECT_ID="$(json_field "$TMPDIR/o2m-create.json" object_id)"
[[ -n "$O2M_OBJECT_ID" ]] || fail 'could not create the official object'

create_block() {
  local style="$1"
  local text="$2"
  shift 2
  run_probe block-create --object-id "$O2M_OBJECT_ID" --block-style "$style" --text "$text" "$@" \
    >"$TMPDIR/o2m-block.json"
  [[ -z "$(json_field "$TMPDIR/o2m-block.json" error_code)" ]] || fail "BlockCreate failed for $style"
  json_field "$TMPDIR/o2m-block.json" block_id
}

O_BULLETED="$(create_block marked "$PREFIX official bulleted")"
O_NUMBERED="$(create_block numbered "$PREFIX official numbered")"
O_TOGGLE="$(create_block toggle "$PREFIX official toggle")"
O_NESTED="$(create_block paragraph "$PREFIX official inside toggle" --target-id "$O_TOGGLE" --position inner)"
O_CODE="$(create_block code "$PREFIX official code")"
O_DIVIDER="$(create_block divider "")"
O_LINK_TEXT="$PREFIX official see example"
O_LINKED="$(create_block paragraph "$O_LINK_TEXT")"
O_LINK_START="$(python3 -c 'import sys; print(sys.argv[1].index("example"))' "$O_LINK_TEXT")"
O_LINK_END="$((O_LINK_START + 7))"
O_LINK_URL="https://example.org/phase66-official"
run_probe block-set-link --object-id "$O2M_OBJECT_ID" --block-id "$O_LINKED" --text "$O_LINK_TEXT" \
  --link-from "$O_LINK_START" --link-to "$O_LINK_END" --link-url "$O_LINK_URL" >"$TMPDIR/o2m-link.json"
[[ -z "$(json_field "$TMPDIR/o2m-link.json" error_code)" ]] || fail 'BlockTextSetText with a link mark failed'
run_probe block-move --object-id "$O2M_OBJECT_ID" --ids "$O_CODE" --target-id "$O_BULLETED" --position top \
  >"$TMPDIR/o2m-move.json"
[[ -z "$(json_field "$TMPDIR/o2m-move.json" error_code)" ]] || fail 'BlockListMoveToExistingObject failed'

run_probe object-show --space-id "$SPACE_ID" --object-id "$O2M_OBJECT_ID" >"$ARTIFACT_DIR/official_to_manytype_official-show.json"
python3 - "$ARTIFACT_DIR/official_to_manytype_authored.json" <<PY
import json, sys
json.dump({
  "object_id": "$O2M_OBJECT_ID",
  "bulleted": "$O_BULLETED", "numbered": "$O_NUMBERED", "toggle": "$O_TOGGLE",
  "nested": "$O_NESTED", "code": "$O_CODE", "divider": "$O_DIVIDER",
  "linked": "$O_LINKED", "link_start": $O_LINK_START, "link_end": $O_LINK_END,
  "link_url": "$O_LINK_URL",
  "expected_order": ["$O_CODE", "$O_BULLETED", "$O_NUMBERED", "$O_TOGGLE", "$O_NESTED", "$O_DIVIDER", "$O_LINKED"],
}, open(sys.argv[1], "w"), indent=2)
PY

O2M_EXPR="$(python3 - "$ARTIFACT_DIR/official_to_manytype_authored.json" <<'PY'
import json, sys
a = json.load(open(sys.argv[1]))
print(f'''(lambda by, order: all([
  by.get({a["bulleted"]!r}, {{}}).get("style") == "Marked",
  by.get({a["numbered"]!r}, {{}}).get("style") == "Numbered",
  by.get({a["toggle"]!r}, {{}}).get("style") == "Toggle",
  by.get({a["code"]!r}, {{}}).get("style") == "Code",
  by.get({a["divider"]!r}, {{}}).get("is_divider") is True,
  by.get({a["nested"]!r}, {{}}).get("parent_id") == {a["toggle"]!r},
  by.get({a["nested"]!r}, {{}}).get("depth") == 1,
  any(l.get("url") == {a["link_url"]!r} and l.get("start") == {a["link_start"]} and l.get("end") == {a["link_end"]} for l in by.get({a["linked"]!r}, {{}}).get("links", [])),
  [i for i in order if i in {a["expected_order"]!r}] == {a["expected_order"]!r},
]))({{b["id"]: b for b in data.get("blocks", [])}}, [b["id"] for b in data.get("blocks", [])])''')
PY
)"

sync_and_read() {
  run_cli "$MANYTYPE_HOME" --network-config "$NETWORK_CONFIG_SRC" sync >/dev/null 2>&1 || true
  run_tool read --object-id "$O2M_OBJECT_ID"
}
wait_for_json "$O2M_EXPR" "$ARTIFACT_DIR/official_to_manytype_read.json" \
  'Manytype did not replay the official-authored block kinds' \
  sync_and_read

oracle_write_metadata "$RUNTIME_METADATA_PATH" \
  'phase66 editor block kinds against the self-hosted official stack' \
  "$NETWORK_YML" "$PROBE_BIN" \
  "$ARTIFACT_DIR/manytype_to_official_show.json" \
  "$ARTIFACT_DIR/official_to_manytype_read.json"

python3 - "$ARTIFACT_DIR/block-kinds-compatibility.json" <<PY
import json, sys, datetime
json.dump({
  "captured_at": datetime.datetime.now(datetime.timezone.utc).isoformat().replace("+00:00", "Z"),
  "scenario_started_at": "$SCENARIO_STARTED_AT",
  "scenario": "phase66 editor block kinds, both directions, self-hosted official stack",
  "space_id": "$SPACE_ID",
  "manytype_to_official": {
    "object_id": "$M2O_OBJECT_ID",
    "checked": ["bulleted (Marked)", "numbered", "toggle with a nested block", "code", "divider", "text link mark", "block move", "content under the page root"],
    "show_path": "test_vectors/phase66/manytype_to_official_show.json",
  },
  "official_to_manytype": {
    "object_id": "$O2M_OBJECT_ID",
    "checked": ["bulleted (Marked)", "numbered", "toggle with a nested block", "code", "divider", "text link mark", "block move"],
    "read_path": "test_vectors/phase66/official_to_manytype_read.json",
  },
  "success": True,
}, open(sys.argv[1], "w"), indent=2)
PY

printf '\nPhase 66 passed.\n'

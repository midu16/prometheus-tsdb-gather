#!/usr/bin/env bash
# Resolve and validate SNAPSHOT_DIR for forensic playback.
#
# Accepts any of:
#   1. The TSDB root (.../prometheus-snapshot/<TS>/)  -- preferred
#   2. The prometheus-snapshot/ parent
#   3. The quay-io-*/ gather image dir
#   4. A must-gather / gather root that contains quay-io-*/prometheus-snapshot/
#
# Prints the absolute TSDB root on stdout. Diagnostics go to stderr.
# Exit 0 on success; non-zero with a clear reason otherwise.
#
# Usage:
#   SNAPSHOT_DIR=$(./resolve-snapshot-dir.sh /path/to/gather-or-snapshot)
#   SNAPSHOT_DIR=$(./resolve-snapshot-dir.sh)   # uses $SNAPSHOT_DIR or newest under ../../demo-run
set -euo pipefail

is_tsdb_root() {
  local d="$1"
  [[ -d "$d" ]] || return 1
  # A plain TSDB root has at least one ULID block dir with meta.json, plus wal/.
  local meta
  meta=$(find "$d" -mindepth 2 -maxdepth 2 -type f -name meta.json 2>/dev/null | head -1 || true)
  [[ -n "$meta" && -d "$d/wal" ]]
}

pick_newest_ts() {
  local parent="$1"
  local newest=""
  local cand
  # Prefer directories that are real TSDB roots; skip .tar.zstd siblings etc.
  while IFS= read -r cand; do
    cand=${cand%/}
    if is_tsdb_root "$cand"; then
      newest="$cand"
      break
    fi
  done < <(ls -1dt "$parent"/*/ 2>/dev/null || true)
  [[ -n "$newest" ]] || return 1
  printf '%s\n' "$newest"
}

resolve_from() {
  local input="$1"
  input=$(readlink -f "$input")

  if is_tsdb_root "$input"; then
    printf '%s\n' "$input"
    return 0
  fi

  # .../prometheus-snapshot/<TS> typed one level too high
  if [[ -d "$input/prometheus-snapshot" ]]; then
    pick_newest_ts "$input/prometheus-snapshot"
    return $?
  fi

  # pointed at prometheus-snapshot/ itself
  if [[ "$(basename "$input")" == "prometheus-snapshot" ]]; then
    pick_newest_ts "$input"
    return $?
  fi

  # gather root / quay-io-* dir: find prometheus-snapshot dirs
  local parents
  parents=$(find "$input" -type d -name prometheus-snapshot 2>/dev/null | sort || true)
  if [[ -z "$parents" ]]; then
    echo "ERROR: no prometheus-snapshot/ under $input" >&2
    return 1
  fi
  local parent
  parent=$(printf '%s\n' "$parents" | tail -1)
  pick_newest_ts "$parent"
}

print_window() {
  local snap="$1"
  # Prefer gather metadata next to prometheus-snapshot/
  local meta_json
  meta_json=$(dirname "$(dirname "$snap")")/prometheus-metadata/time-window.json
  if [[ -f "$meta_json" ]]; then
    python3 - "$meta_json" <<'PY' || true
import json, sys
w = json.load(open(sys.argv[1]))
print(f"  gather window: {w.get('since')} -> {w.get('until')}  (include_wal={w.get('include_wal')})", file=sys.stderr)
PY
  fi
  # Always derive from on-disk block meta (authoritative for queries).
  # Prints to stderr so stdout stays a single path for $(...) capture.
  python3 - "$snap" <<'PY' || true
import json, sys
from datetime import datetime, timezone
from pathlib import Path
root = Path(sys.argv[1])
mins, maxs = [], []
blocks = 0
for meta in root.glob("*/meta.json"):
    m = json.loads(meta.read_text())
    mins.append(m["minTime"]); maxs.append(m["maxTime"]); blocks += 1
if not blocks:
    print("  blocks: none found", file=sys.stderr); sys.exit(0)
def fmt(ms):
    return datetime.fromtimestamp(ms/1000, tz=timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
print(f"  blocks on disk:          {blocks}", file=sys.stderr)
print(f"  block data window:       {fmt(min(mins))} -> {fmt(max(maxs))}", file=sys.stderr)
print("  NOTE: /tsdb-status Head Stats stay at 0 when WAL was not gathered;", file=sys.stderr)
print("        query THIS window in Graph/Grafana — not 'now'.", file=sys.stderr)
PY
}

main() {
  local input="${1:-${SNAPSHOT_DIR:-}}"
  if [[ -z "$input" ]]; then
    local demo
    demo=$(cd "$(dirname "$0")" && readlink -f ../../demo-run 2>/dev/null || true)
    if [[ -n "$demo" && -d "$demo" ]]; then
      input="$demo"
      echo "INFO: no argument / SNAPSHOT_DIR; probing $demo" >&2
    else
      echo "USAGE: $0 <gather-root|quay-io-*|prometheus-snapshot|.../<TS>>" >&2
      echo "   or: SNAPSHOT_DIR=... $0" >&2
      exit 2
    fi
  fi

  local resolved
  if ! resolved=$(resolve_from "$input"); then
    echo "ERROR: could not resolve a TSDB root from: $input" >&2
    echo "       expected a dir containing ULID blocks (*/meta.json) and wal/" >&2
    exit 1
  fi

  echo "SNAPSHOT_DIR = $resolved" >&2
  print_window "$resolved"
  printf '%s\n' "$resolved"
}

main "$@"

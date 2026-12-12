#!/usr/bin/env bash
# cleanup.sh
set -uo pipefail

here=$(cd "$(dirname "$0")" && pwd)
cli=${CC_CLEANUP_CLI:-}
for candidate in "$here/cleanup/cli.py" "${CLAUDE_CONFIG_DIR:-$HOME/.claude}/cleanup/cli.py"; do
  [ -z "$cli" ] && [ -f "$candidate" ] && cli=$candidate
done
[ -n "$cli" ] || { echo "cleanup package not found (cleanup/cli.py next to this script or in ~/.claude/cleanup/)" >&2; exit 2; }
exec python3 "$cli" "$@"

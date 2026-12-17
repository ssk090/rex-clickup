#!/usr/bin/env bash
# Checks the board's scripts against a fake `rex` on PATH. No network.
# Run: ./test.sh
set -eu
here=$(cd "$(dirname "$0")" && pwd)
fake=$(mktemp -d)
trap 'rm -rf "$fake"' EXIT
cache=$(mktemp -d)
export TMPDIR="$cache/"

# A rex that answers clickup_list and clickup_show.
mkdir -p "$fake/bin"
cat >"$fake/bin/rex" <<'SH'
#!/usr/bin/env bash
case "$2" in
  clickup_list) echo '{"tasks":[{"id":"CHP-1","title":"Fix the login","where":"Chip1 / Support","state":"in dev process","state_type":"custom","priority":"urgent","assignees":"Ada","url":"https://app.clickup.com/t/1"}]}' ;;
  clickup_show) echo '{"id":"CHP-1","title":"Fix the login","description":"Hello there","state":"in dev process","priority":"urgent","assignees":"Ada","list_name":"Support","updated":"2026-12-17","url":"https://app.clickup.com/t/1"}' ;;
  *) exit 1 ;;
esac
SH
chmod +x "$fake/bin/rex"
PATH="$fake/bin:$PATH"

rows=$("$here/bin/clickup-board" --rows)
# The id is the hidden first column, the name the second.
[ "$(printf '%s' "$rows" | cut -f1)" = "CHP-1" ] || { echo "row id wrong: $rows"; exit 1; }
printf '%s' "$rows" | cut -f2 | grep -q "Fix the login" || { echo "row text wrong: $rows"; exit 1; }

# Before the task is fetched, the panel is gibberish.
id=CHP-1
out=$(python3 "$here/bin/clickup-preview.py" "$id" "$TMPDIR/clickup-board-$USER" 70 "$here/bin/clickup-board" </dev/null)
printf '%s' "$out" | sed 's/\x1b\[[0-9;]*m//g' | grep -q "Fix the login" && { echo "pending panel showed real text"; exit 1; }
printf '%s' "$out" | sed 's/\x1b\[[0-9;]*m//g' | grep -q "status" || { echo "pending panel has no status row"; exit 1; }

# Once the task is in the cache and the reveal has finished, the real text is there.
c="$TMPDIR/clickup-board-$USER"
# The panel above started a fetch in the background; wait for it.
for _ in $(seq 1 50); do [ -e "$c/$id.json" ] && break; sleep 0.1; done
[ -e "$c/$id.json" ] || { echo "fetch never finished"; exit 1; }
# Each draw reveals a bit more, so draw until the reveal is done.
for _ in $(seq 1 12); do out=$(python3 "$here/bin/clickup-preview.py" "$id" "$c" 70 "$here/bin/clickup-board" </dev/null); done
printf '%s' "$out" | sed 's/\x1b\[[0-9;]*m//g' | grep -q "Fix the login" || { echo "loaded panel showed no title"; exit 1; }
printf '%s' "$out" | sed 's/\x1b\[[0-9;]*m//g' | grep -q "Hello there" || { echo "loaded panel showed no description"; exit 1; }

echo "ok"

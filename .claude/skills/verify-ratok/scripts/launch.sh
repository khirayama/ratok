#!/bin/sh
# Build dist/Ratok.app, seed fixture logs, and start an isolated `--preview` window.
# Prints the run dir and the evidence dir. Refuses to start while another run is live.
. "$(dirname "$0")/common.sh"
if [ -f "$BASE/current" ] && kill -0 "$(cat "$(cat "$BASE/current")/pid" 2>/dev/null)" 2>/dev/null; then
    echo "a verify run is still live ($(cat "$BASE/current")); run cleanup.sh first" >&2; exit 1
fi
id=$(date +%Y%m%d-%H%M%S)
RUN="$BASE/runs/$id"; EVIDENCE="$BASE/evidence/$id"
mkdir -p "$RUN" "$EVIDENCE"
(cd "$REPO" && sh scripts/build-app.sh) > "$RUN/build.log" 2>&1 || { tail -20 "$RUN/build.log" >&2; exit 1; }

# The preview shares UserDefaults (dev.ratok.mac) with the installed app: snapshot them for cleanup.
if defaults export "$DOMAIN" "$RUN/defaults-backup.plist" 2>/dev/null; then :; else touch "$RUN/defaults-absent"; fi

python3 -I "$(dirname "$0")/seed.py" "$RUN" > "$EVIDENCE/expected.json"
# Claude limits arrive through the status line bridge; feed the bundled helper the JSON Claude Code would.
reset=$(( $(date +%s) + 7200 ))
printf '{"rate_limits":{"five_hour":{"used_percentage":63.0,"resets_at":%s},"seven_day":{"used_percentage":21.0}}}' "$reset" \
    | "$HELPER" --capture-claude --support-directory "$RUN/support"

CLAUDE_CONFIG_DIR="$RUN/claude" CODEX_HOME="$RUN/codex" RATOK_SUPPORT_DIR="$RUN/support" \
    nohup "$BIN" --preview > "$RUN/app.log" 2>&1 &
echo $! > "$RUN/pid"
echo "$RUN" > "$BASE/current"
PID=$(cat "$RUN/pid")

i=0
until osascript -e "$(proc) to exists window \"Ratok Preview\"" 2>/dev/null | grep -q true; do
    i=$((i+1)); [ $i -lt 30 ] || { echo "window never appeared; see $RUN/app.log" >&2; exit 1; }
    sleep 1
done
echo "run=$RUN"
echo "evidence=$EVIDENCE"
echo "pid=$PID"

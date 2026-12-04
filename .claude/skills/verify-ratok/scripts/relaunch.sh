#!/bin/sh
# Restart the current run's preview with the same fixtures, support dir and isolation, without rebuilding
# or reseeding. Use it to test launch-time behavior (helper refresh, persisted settings) mid-run.
. "$(dirname "$0")/common.sh"
current_run
if kill -0 "$PID" 2>/dev/null; then
    kill "$PID"
    i=0; while kill -0 "$PID" 2>/dev/null && [ $i -lt 20 ]; do sleep 0.5; i=$((i+1)); done
fi
CLAUDE_CONFIG_DIR="$RUN/claude" CODEX_HOME="$RUN/codex" RATOK_SUPPORT_DIR="$RUN/support" \
    nohup "$BIN" --preview >> "$RUN/app.log" 2>&1 &
echo $! > "$RUN/pid"
PID=$(cat "$RUN/pid")
i=0
until osascript -e "$(proc) to exists window \"Ratok Preview\"" 2>/dev/null | grep -q true; do
    i=$((i+1)); [ $i -lt 30 ] || { echo "window never appeared; see $RUN/app.log" >&2; exit 1; }
    sleep 1
done
echo "pid=$PID"

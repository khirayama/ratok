#!/bin/sh
# Read-only: is the current run worth driving? Prints one line per check and exits non-zero on the first failure.
. "$(dirname "$0")/common.sh"
current_run
ok() { echo "ok   $1"; }
bad() { echo "FAIL $1" >&2; exit 1; }
kill -0 "$PID" 2>/dev/null && ok "pid $PID alive" || bad "pid $PID is gone (see $RUN/app.log)"
cmdline=$(ps -p "$PID" -o command=)
case "$cmdline" in "$BIN --preview"*) ok "process is dist/Ratok.app --preview" ;; *) bad "pid $PID is not our preview: $cmdline" ;; esac
envs=$(ps eww -p "$PID" -o command=)
for v in "CLAUDE_CONFIG_DIR=$RUN/claude" "CODEX_HOME=$RUN/codex" "RATOK_SUPPORT_DIR=$RUN/support"; do
    case "$envs" in *"$v"*) ok "isolated $v" ;; *) bad "missing $v: the preview may be reading real logs" ;; esac
done
newest=$(find "$REPO/Sources" "$REPO/Package.swift" -newer "$BIN" -type f | head -1)
[ -z "$newest" ] && ok "build is newer than Sources" || echo "warn $newest changed after the build: relaunch to test it"
sh "$(dirname "$0")/ax.sh" windowid "$PID" "Ratok Preview" > /dev/null && ok "preview window present, Accessibility granted" \
    || bad "no preview window or no Accessibility permission"
others=$(pgrep -x Ratok | grep -vx "$PID" | tr '\n' ' ')
[ -n "$others" ] && echo "info other Ratok processes (not ours, never touch): $others"
exit 0

#!/bin/sh
# Stop the run's process, restore the shared UserDefaults, delete fixtures. Evidence stays in dist/verify-ratok/evidence/.
. "$(dirname "$0")/common.sh"
current_run
if kill -0 "$PID" 2>/dev/null; then
    kill "$PID"
    i=0; while kill -0 "$PID" 2>/dev/null && [ $i -lt 20 ]; do sleep 0.5; i=$((i+1)); done
    kill -0 "$PID" 2>/dev/null && kill -9 "$PID"
fi
if [ -f "$RUN/defaults-backup.plist" ]; then
    # import merges into the domain, so keys the run added would survive it: drop the domain first.
    defaults delete "$DOMAIN" 2>/dev/null || true
    defaults import "$DOMAIN" "$RUN/defaults-backup.plist"
    defaults export "$DOMAIN" "$RUN/defaults-after.plist"
    if [ "$(plutil -p "$RUN/defaults-backup.plist")" != "$(plutil -p "$RUN/defaults-after.plist")" ]; then
        echo "WARN $DOMAIN differs from the backup after restore; backup kept at $EVIDENCE/defaults-backup.plist" >&2
        cp "$RUN/defaults-backup.plist" "$EVIDENCE/"
    fi
elif [ -f "$RUN/defaults-absent" ]; then
    defaults delete "$DOMAIN" 2>/dev/null || true
fi
rm -rf "$RUN"
rm -f "$BASE/current"
echo "stopped $PID, restored $DOMAIN defaults; evidence kept in $EVIDENCE"

#!/bin/sh
# Says whether the covered files still match the content the verification was last confirmed against.
set -eu
cd "$(dirname "$0")/../../../.."
status=0
while read -r path hash; do
    case "$path" in ''|'#'*) continue ;; esac
    now=$(git hash-object "$path")
    if [ "$now" = "$hash" ]; then echo "same    $path"; else echo "CHANGED $path (confirmed $hash, now $now)"; status=1; fi
done < .claude/skills/verify-incremental-scan/covered-files.txt
exit $status

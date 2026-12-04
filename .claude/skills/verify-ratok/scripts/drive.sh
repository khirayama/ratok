#!/bin/sh
# Drive the current run's preview process. The PID comes from the run, so the installed Ratok is never touched.
#   drive.sh dump [--full]              accessibility tree of every window of the run's process
#   drive.sh press <label>              AXPress the element whose title or description is <label>
#   drive.sh wait <text> [secs]         wait until some element's title/description/value/help contains <text>
#   drive.sh capture <name> [window]    save <name>.png (window screenshot) and <name>.txt (AX dump) to the evidence dir
. "$(dirname "$0")/common.sh"
current_run
ax="$(dirname "$0")/ax.sh"
cmd=${1:?usage: drive.sh dump|press|wait|capture ...}; shift
case "$cmd" in
    dump) exec sh "$ax" dump "$PID" "$@" ;;
    press) exec sh "$ax" press "$PID" "$@" ;;
    wait) exec sh "$ax" wait "$PID" "$@" ;;
    capture)
        name=${1:?capture needs a name}; window=${2:-Ratok Preview}
        wid=$(sh "$ax" windowid "$PID" "$window")
        screencapture -x -o -l "$wid" "$EVIDENCE/$name.png"
        sh "$ax" dump "$PID" > "$EVIDENCE/$name.txt"
        echo "$EVIDENCE/$name.png"; echo "$EVIDENCE/$name.txt" ;;
    *) echo "unknown command $cmd" >&2; exit 2 ;;
esac

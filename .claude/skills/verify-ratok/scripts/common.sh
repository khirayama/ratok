# Sourced by the other scripts. Resolves the repo root and the current run.
set -eu
REPO=$(cd "$(dirname "$0")/../../../.." && pwd)
BASE="$REPO/dist/verify-ratok"
APP="$REPO/dist/Ratok.app"
BIN="$APP/Contents/MacOS/Ratok"
HELPER="$APP/Contents/Helpers/RatokCLI"
DOMAIN=dev.ratok.mac
current_run() {
    [ -f "$BASE/current" ] || { echo "no current run: launch.sh first" >&2; exit 2; }
    RUN=$(cat "$BASE/current")
    EVIDENCE="$BASE/evidence/$(basename "$RUN")"
    PID=$(cat "$RUN/pid")
}
# AppleScript prefix that targets only the process this run started, never the installed Ratok.
proc() { printf 'tell application "System Events" to tell (first process whose unix id is %s)' "$PID"; }

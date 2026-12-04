#!/bin/sh
# Compile ax.swift once (rebuilt when the source changes), then run it: ax.sh dump|press|wait|windowid <pid> ...
. "$(dirname "$0")/common.sh"
src="$(cd "$(dirname "$0")" && pwd)/ax.swift"; out="$BASE/ax"
if [ ! -x "$out" ] || [ "$src" -nt "$out" ]; then
    mkdir -p "$BASE"; swiftc -O -o "$out" "$src" >&2
fi
exec "$out" "$@"

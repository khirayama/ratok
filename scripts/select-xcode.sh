#!/bin/sh
# Picks the Xcode that CI builds with: the pinned version when the runner image has it, otherwise the
# newest Xcode of the same major version, so an image update that drops the pinned one does not break
# the build. Package.swift needs Swift 6.2, which ships with Xcode 26.
#   RATOK_XCODE_VERSION     pinned version (default 26.2)
#   RATOK_APPLICATIONS_DIR  where Xcode is installed (default /Applications; for testing this script)
set -eu
pinned=${RATOK_XCODE_VERSION:-26.2}
applications=${RATOK_APPLICATIONS_DIR:-/Applications}
major=${pinned%%.*}
candidate=$applications/Xcode_$pinned.app
if [ ! -d "$candidate" ]; then
    candidate=$(find "$applications" -maxdepth 1 -name "Xcode_$major.*.app" -type d 2>/dev/null | sort -V | tail -n 1)
    if [ -z "$candidate" ]; then
        echo "No Xcode $major.x in $applications; installed:" >&2
        find "$applications" -maxdepth 1 -name 'Xcode*.app' >&2 || true
        exit 1
    fi
    echo "Xcode $pinned is not installed; using $(basename "$candidate")" >&2
fi
developer_dir=$candidate/Contents/Developer
echo "DEVELOPER_DIR=$developer_dir"
if [ -n "${GITHUB_ENV:-}" ]; then
    echo "DEVELOPER_DIR=$developer_dir" >> "$GITHUB_ENV"
fi

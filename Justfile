set shell := ["/bin/sh", "-cu"]

# Build the app bundle locally.
build:
    sh scripts/build-app.sh

# The old bundle is removed first: ditto onto an existing bundle keeps files the new build no longer has.
# Build, replace the installed app in /Applications, and start it again.
reinstall: build
    osascript -e 'quit app id "dev.ratok.mac"' 2>/dev/null || true
    rm -rf /Applications/Ratok.app
    ditto dist/Ratok.app /Applications/Ratok.app
    open /Applications/Ratok.app

# Open the locally built app from dist/.
open: build
    open dist/Ratok.app

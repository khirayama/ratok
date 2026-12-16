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
    sh scripts/install-cli.sh
    open /Applications/Ratok.app

# Link ~/.local/bin/ratok to the installed Ratok.app CLI helper.
install-cli:
    sh scripts/install-cli.sh

# Remove the ~/.local/bin/ratok symlink if it points to RatokCLI.
uninstall-cli:
    sh scripts/install-cli.sh --uninstall

# Open the locally built app from dist/.
open: build
    open dist/Ratok.app

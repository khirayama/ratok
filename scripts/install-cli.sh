#!/bin/sh
set -eu

target=${RATOK_CLI_TARGET:-/Applications/Ratok.app/Contents/Helpers/RatokCLI}
link=${RATOK_CLI_LINK:-$HOME/.local/bin/ratok}

case "${1:-}" in
    "")
        if [ ! -x "$target" ]; then
            echo "RatokCLI not found or not executable at: $target" >&2
            exit 1
        fi
        if [ -L "$link" ]; then
            dest=$(readlink "$link")
            if [ "$(basename "$dest")" != "RatokCLI" ]; then
                echo "Refusing to overwrite non-Ratok symlink at: $link -> $dest" >&2
                exit 1
            fi
        elif [ -e "$link" ]; then
            echo "Refusing to overwrite existing file at: $link" >&2
            exit 1
        fi
        mkdir -p "$(dirname "$link")"
        ln -sfn "$target" "$link"
        printf 'Linked: %s -> %s\n' "$link" "$target"
        ;;
    --uninstall)
        if [ -L "$link" ]; then
            dest=$(readlink "$link")
            if [ "$(basename "$dest")" != "RatokCLI" ]; then
                echo "Refusing to remove non-Ratok symlink at: $link -> $dest" >&2
                exit 1
            fi
            rm "$link"
            printf 'Removed: %s\n' "$link"
        elif [ -e "$link" ]; then
            echo "Refusing to remove non-Ratok file at: $link" >&2
            exit 1
        fi
        ;;
    *)
        echo "usage: sh scripts/install-cli.sh [--uninstall]" >&2
        exit 2
        ;;
esac

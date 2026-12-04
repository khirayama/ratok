# Claude Code connection

Connecting wraps the user's Claude Code status line so Ratok receives `rate_limits` on every status line refresh, while the original status line still prints. Disconnecting restores the original. The wrapper runs a copy of the Sparkle-free helper `Contents/Helpers/RatokCLI`, kept in the support directory and refreshed on each app launch.

## Sub-features

- `connect` rewrites `statusLine.command` to Ratok's wrapper, keeps other keys like padding, backs up the original, and copies the helper.
- `capture` stores 5時間 / 週間 / 追加利用 limits from the status line input and prints the original status line.
- `disconnect` restores the original status line and removes captured limits.
- `refresh-helper` replaces an outdated helper copy at launch while connected, including the Sparkle-linked app binary copied by earlier versions.

## How to get to it (user POV)

- Settings → Claude tab → Claude Code連携 → `接続` / `解除`.
- The Claude card's `Claude Codeと接続` button when no Claude limits are available.

## Driving it with drive.sh

Preconditions:

- Baseline from the README. The fixture `claude/settings.json` has `statusLine.command` `echo fixture-statusline` and `padding` 1.
- Settings window open on the Claude tab: `sh $D press メニュー`, `sleep 1`, `sh $D press 設定…`, `sh $D press Claude`. The dump shows `=未接続` and `[接続]`.

- **Connect.** Run `sh $D press 接続`. The dump shows `=接続済み` and `[解除]`. `RUN=$(cat dist/verify-ratok/current)`; `$RUN/claude/settings.json` now has `command` `/bin/sh '<run>/support/claude-statusline.sh'` and still `padding` 1; `$RUN/support/` has `claude-statusline.sh`, `previous-statusline.json`, `RatokCLI`, all owner-only. `cmp $RUN/support/RatokCLI dist/Ratok.app/Contents/Helpers/RatokCLI` succeeds and `otool -L $RUN/support/RatokCLI` lists no Sparkle.
- **Capture through the status line.** Run the configured command as Claude Code would: `echo '{"rate_limits":{"five_hour":{"used_percentage":55.0}}}' | /bin/sh "$RUN/support/claude-statusline.sh"`. Stdout is `fixture-statusline`, and `$RUN/support/claude-limits.json` has five_hour `usedPercent` 55. Also run the copy directly into a scratch dir: `echo '{"rate_limits":{"seven_day":{"used_percentage":9.0}}}' | $RUN/support/RatokCLI --capture-claude --support-directory "$RUN/direct"; echo $?` prints 0 and writes `$RUN/direct/claude-limits.json`. The wrapper hides the helper's stderr, so a dyld abort or crash only shows when run directly. (Exit 1 with empty stdin is the JSON parse failure, not a crash.)
- **Disconnect.** Run `sh $D press 解除`. The dump shows `=未接続`; `settings.json` is back to `echo fixture-statusline` with padding 1, and `$RUN/support/` is empty: the wrapper, helper, backup and `claude-limits.json` are all removed. While connected, the tab explains that running Claude Code sessions show no status line until they restart.
- **Symlinked settings.** Move `$RUN/claude/settings.json` to `$RUN/dotfiles/claude-settings.json` and link it back (`ln -s ../dotfiles/claude-settings.json $RUN/claude/settings.json`). Connect and disconnect: the link stays a link (`ls -l`), the target holds the change and then the original again, and no `.ratok-*` temporary file is left in `$RUN/dotfiles`. A dangling link is refused with an error under the button and left untouched.
- **Refresh a stale helper.** While connected, plant the old, broken kind of copy: `cp dist/Ratok.app/Contents/MacOS/Ratok $RUN/support/RatokCLI`. Run `sh .claude/skills/verify-ratok/scripts/relaunch.sh` (same fixtures and isolation, new PID). Within a few seconds of launch, `cmp $RUN/support/RatokCLI dist/Ratok.app/Contents/Helpers/RatokCLI` succeeds again. Only an app bundle refreshes the helper; the preview runs from `dist/Ratok.app`, so it qualifies.
- **Proof.** Copy `settings.json` and `support/` into the evidence dir after each step, plus `sh $D capture claude-connect-<step> Ratokの設定`.

## Gotchas

- Until 2026-12-04 the helper was a copy of the app binary, which loads Sparkle from `@executable_path/../Frameworks` and aborted in dyld outside the bundle; `2>/dev/null` in the wrapper hid it. Keep checking the copied helper directly and with `otool -L`, since the wrapper never surfaces that failure.
- With the fixture `CLAUDE_CONFIG_DIR`, connect writes only inside the run dir. Never launch without it: connect would rewrite the user's real `~/.claude/settings.json`.
- In the dashboard, the Claude card usually shows the user's real account limits, so the `Claude Codeと接続` button there may not appear. Use the settings tab.
- Restart the preview only with `relaunch.sh`. A hand-started process with a relative path or missing variables fails `doctor.sh` and may read the real logs.

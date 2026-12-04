---
name: verify-ratok
description: Drive the real Ratok macOS app (SwiftUI menu bar usage dashboard for ChatGPT, Claude and OpenCode Go) the way a user does, against seeded fixture logs, and capture screenshots plus accessibility dumps as proof. Use when a change to Sources/Ratok, Sources/RatokCLI or Sources/UsageCore must be shown working in the app, not only in `swift test`; for dashboard figures, periods, breakdowns, limits, the settings window, the menu bar preview, or the Claude Code status line connection.
---

# Verify Ratok

Ratok is a menu bar app. Its popover cannot be driven reliably, so verification runs the same `Dashboard` view in the app's own `--preview` mode, a normal window titled `Ratok Preview`. The settings window (`Ratokの設定`) opens from it exactly as from the menu bar, and its "メニューバーのプレビュー" image renders `MenuBarLabel`, which is how the menu bar itself gets verified.

All helpers live in `.claude/skills/verify-ratok/scripts/` and run from any directory. Every run has a run dir `dist/verify-ratok/runs/<id>/` (fixtures, pid, defaults backup, app log) and an evidence dir `dist/verify-ratok/evidence/<id>/` that survives cleanup. `dist/` is gitignored.

## Isolation: read this first

- The user's installed `/Applications/Ratok.app` is usually running. Never quit, kill, or script it. Every helper targets only the PID the run started; `pkill Ratok` or `osascript 'quit app "Ratok"'` would kill the user's copy.
- One run at a time. `launch.sh` refuses to start while a run is live.
- Logs and the status line bridge are isolated: the preview gets `CLAUDE_CONFIG_DIR`, `CODEX_HOME` and `RATOK_SUPPORT_DIR` pointing into the run dir, so it reads fixture logs and writes `settings.json`, `claude-limits.json`, the status line wrapper and the copied `RatokCLI` helper there. `HOME` is not honored by Foundation, so those variables are the only isolation lever.
- Not isolated, by design of the app:
  - UserDefaults (`dev.ratok.mac`) are shared with the installed app. `launch.sh` exports them and `cleanup.sh` replaces the domain with the export, so period, grouping, language and menu bar settings you change during a run are undone. Skip cleanup and the user's settings stay changed.
  - Claude and OpenCode Go limits come from the user's real accounts (Keychain token → Anthropic / OpenCode usage endpoints), read-only. They override the fixture Claude limits as soon as they arrive, so never assert exact Claude or OpenCode Go percentages in the dashboard; assert on ChatGPT limits, which come only from fixture logs, and on `claude-limits.json` for the bridge.
  - The OpenCode Go API key is stored in the real login Keychain (`dev.ratok.mac.opencode-go`). Do not press 保存 or 削除 in the key sheet unless the task is that feature and the user agreed; there is no backup.

## Launch

```sh
sh .claude/skills/verify-ratok/scripts/launch.sh
```

It builds `dist/Ratok.app` with `scripts/build-app.sh` (about 5 s incremental, a few minutes cold), exports the defaults, writes fixture logs with `seed.py`, seeds Claude limits through the bundled helper `Contents/Helpers/RatokCLI`, starts `dist/Ratok.app/Contents/MacOS/Ratok --preview`, and waits for the `Ratok Preview` window. It prints `run=`, `evidence=` and `pid=`. `expected.json` in the evidence dir lists the fixture totals.

To restart the app mid-run (launch-time behavior, persisted settings) without rebuilding or reseeding, use `sh .claude/skills/verify-ratok/scripts/relaunch.sh`; it keeps the run dir and isolation and records the new PID.

Ready means the scan landed, not only that the window exists. Before asserting, wait for a fixture figure:

```sh
sh .claude/skills/verify-ratok/scripts/drive.sh wait "38,500 tokens" 30
```

The fixture is timestamped minutes before launch, so it shows in every period (今日 included). Fixture totals: ChatGPT (OpenAI API) input 9,000 / output 3,500 / cache read 4,500; Claude (Anthropic API) input 38,500 / output 6,400 / cache read 30,000 / write 6,000; OpenCode Go 0. Models: `gpt-5.5`, `claude-opus-5-5` (26,000 / 5,500), `claude-sonnet-5-5` (12,500 / 900). ChatGPT limits: 5時間 42%, 週間 17%.

To verify against other data, edit `seed.py` or drop extra `.jsonl` files into the run dir's `claude/projects/` or `codex/sessions/`, then press `使用状況を更新` (English `Refresh usage`). Never point the preview at the real `~/.claude` or `~/.codex`.

## Doctor

```sh
sh .claude/skills/verify-ratok/scripts/doctor.sh
```

Read-only. Checks the PID is alive and is our `--preview` binary, that the three isolation variables are in its environment, that the build is newer than `Sources/` (a warning means relaunch to test your edit), and that the window is reachable through Accessibility. It lists other Ratok PIDs as "not ours". Run it first whenever something looks off.

## Drive

`drive.sh` wraps a compiled Accessibility driver (`ax.swift`, built once into `dist/verify-ratok/ax`). The calling terminal needs Accessibility permission; without it the driver exits 3 with the System Settings path. Screenshots need Screen Recording permission for the terminal.

```sh
D=.claude/skills/verify-ratok/scripts/drive.sh
sh $D dump                 # every window's AX tree: role "title" [description] =value help=…
sh $D dump --full          # same, without cutting help text at 90 characters
sh $D press 今日            # AXPress by title or description (segments, buttons, tabs, menu items)
sh $D wait "9,000 tokens"  # poll until some title/description/value/help contains the text
sh $D capture <name>       # <name>.png + <name>.txt into the evidence dir; add a window title as 2nd arg
```

Stable handles in the dashboard. The language comes from the user's shared defaults: an installation from before 2026-12-04 without a saved language shows Japanese, and a first launch follows the macOS language (this Mac prefers `en-JP`, so a fresh profile shows English). The English labels in `Sources/Ratok` apply when the language is English:

- Period segments: `今日`, `7日間`, `30日間`, `今月` (AXRadioButton, `=1` when selected).
- Breakdown segments: `モデル別`, `effort別`, `モデル×effort`, `ツール別`, `ツール×モデル`.
- Refresh: button `使用状況を更新` (English `Refresh usage`). Gear menu: `メニュー` (English `Menu`), then `設定…`, `アップデートを確認…`, `Ratokを終了`. Since 2026-12-04 the menu is rebuilt when the language changes, so its accessible title switches without a relaunch. ⌘, (sent with System Events to our PID after `set frontmost to true`) opens Settings through the main menu, ⌘W closes the front window.
- Totals: AX element `入力トークン` / `出力トークン` whose help is the exact count (`help=38,500 tokens`); cards appear in the order ChatGPT, Claude, OpenCode Go.
- Breakdown rows: one AX element per row whose label is `<model>、入力 … トークン、出力 … トークン、推定コスト …`; its help repeats the detailed figures.
- Limits: `=5時間` / `=週間` followed by `=42% 使用 · 残58%`; bars are AXUnknown `[5時間の使用率]`.
- Settings window `Ratokの設定`: tabs `一般`, `ChatGPT`, `Claude`, `OpenCode Go` (AXRadioButton); toggles are AXCheckBox with no title, so locate them by the AXStaticText just before them in `dump`.

Driving the gear menu: `press メニュー`, sleep 1, `press 設定…`.

For a toggle without a title, or anything AXPress cannot reach, use System Events on our PID only: `osascript -e 'tell application "System Events" to tell (first process whose unix id is <pid>) to …'`. `entire contents` returns nothing for this SwiftUI tree, so walk with the driver instead. Address windows by index (`get name of every window` first; the order changes with focus), and write the whole element path inline in every command: a reference stored in an AppleScript variable is resolved again by the Japanese window title, which fails with -1728. The settings form's first control is `pop up button 1 of group 1 of scroll area 1 of group 1 of tab group 1 of group 1 of window <n>` (the language picker on 一般, the visibility checkbox is `checkbox 1` of the same group on a provider tab).

Command-line surfaces:

- `--diagnose`: `CLAUDE_CONFIG_DIR=<run>/claude CODEX_HOME=<run>/codex RATOK_SUPPORT_DIR=<run>/support dist/Ratok.app/Contents/Helpers/RatokCLI --diagnose` (the app binary accepts the same arguments) prints today's totals per endpoint. It also reads the real Keychain and network for account limits.
- The status line helper: `dist/Ratok.app/Contents/Helpers/RatokCLI --capture-claude --support-directory <dir>` reads status line JSON on stdin. It must run from any location (the bridge copies it into the support dir), so test a copy, not the bundled path.

## Evidence

Each proof goes in the run's evidence dir: a `capture` before the action, a `capture` after it, and the file side effects (copy fixture files you assert on into the evidence dir before cleanup deletes the run dir).

- Exercise the user path: press the segment, the menu item, the tab. Never set UserDefaults with `defaults write` to fake a choice, and never call into UsageCore from a test harness as proof of UI behavior.
- Capture the action and the resulting state: the `=1` on the pressed segment plus the figures that changed.
- Verify side effects too: `settings.json`, `claude-statusline.sh`, `previous-statusline.json`, `RatokCLI` and `claude-limits.json` in the run dir; `defaults read dev.ratok.mac <key>` for persisted settings (read only).
- The fixture replaces the logs, not the parsers. When a change concerns a log format, add a fixture line in that format rather than mocking the scanner.
- Look at the PNG, not only the text. Layout, truncation and colors only show there.

## Cleanup

```sh
sh .claude/skills/verify-ratok/scripts/cleanup.sh
```

Kills only the run's PID, replaces the defaults domain with the backup (or deletes it if it did not exist) and warns if the result differs from the backup, deletes the run dir, and keeps `dist/verify-ratok/evidence/<id>/`. Run it after every attempt, failed ones included, so no preview window or changed defaults are left behind. Old evidence dirs are not pruned automatically; delete them when the user no longer needs them.

## Feature map

`features/README.md` indexes one file per user-facing feature with its journey and proof. When a change touches a feature, drive every entry point that feature's file lists.

# Ratok verification map

This directory is the maintained source for verifying what a Ratok user sees and changes. Read the index before driving the app, then use the matching feature file as the recipe.

## Baseline preconditions

- Launch with `sh .claude/skills/verify-ratok/scripts/launch.sh`. It starts `dist/Ratok.app --preview` against fixture logs in `dist/verify-ratok/runs/<id>/`.
- `sh .claude/skills/verify-ratok/scripts/doctor.sh` passes every check.
- `sh .claude/skills/verify-ratok/scripts/drive.sh wait "38,500 tokens" 30` succeeds, so the fixture scan has landed.
- The dashboard starts on whatever period and breakdown the user last chose (shared UserDefaults). Press the segment you need first; never assume the starting selection.
- Never drive the installed `/Applications/Ratok.app`. All commands below act on the run's PID.

## Driving conventions

- `D=.claude/skills/verify-ratok/scripts/drive.sh` in every recipe.
- Press controls by their accessible title or description (`sh $D press 今日`). Read state from `sh $D dump`: `=1` marks a selected segment or an on checkbox, and help text carries exact token counts.
- The UI follows `表示言語` in the shared defaults: Japanese for installations from before 2026-12-04, the macOS language on a first launch. If it is English, the English labels in `Sources/Ratok` apply instead.
- Settings changes persist to the user's real defaults until `cleanup.sh` restores them. Always run cleanup.

## Proof and skip reporting

- Capture before and after every action: `sh $D capture <feature>-<step>-before`, act, `sh $D capture <feature>-<step>-after`. Each capture writes a PNG and an AX dump into the evidence dir.
- Look at the PNG. The menu bar preview is an image with no accessible text, so it is verified only by looking.
- For file side effects, copy the files into the evidence dir before cleanup deletes the run dir.
- Record the feature file and entry point with each artifact.
- An unreachable path is reported with the command tried and the unmet precondition, never as verified through another path.

## Feature entry contract

Each feature file starts with an H1 title and one paragraph describing the user-visible behavior, then exactly four H2 sections in this order: `Sub-features`, `How to get to it (user POV)`, `Driving it with drive.sh` (starting with `Preconditions:`), `Gotchas`.

## Features

- [Usage dashboard](./usage-dashboard.md) covers token totals per endpoint, periods, breakdowns, cost and refresh.
- [Subscription limits](./subscription-limits.md) covers limit bars, reset times and staleness per provider.
- [Settings and menu bar](./settings-menubar.md) covers the settings window, provider tabs and the menu bar preview.
- [Claude Code connection](./claude-code-connection.md) covers connecting and disconnecting the status line bridge and capturing limits through it.
- [OpenCode Go API key](./opencode-go-key.md) covers the key status and editor. Saving writes the real Keychain.

# Settings and menu bar

The settings window (`Ratokの設定`) has a live menu bar preview at the top and four tabs. 一般 sets language, remaining-or-used percentages, the % sign, the cost and token period, cache inclusion and update checks. Each provider tab sets whether the provider shows, its short name, which limit windows appear in the menu bar, and whether cost and tokens appear there.

## Sub-features

- `open` opens the window from the gear menu.
- `general` changes language, percentage mode, % sign, period and cache inclusion.
- `provider` toggles visibility, name, limit windows, cost and token count per provider.
- `preview` renders the menu bar label for the current choices.
- `persist` saves every choice across launches.

## How to get to it (user POV)

- Click the gear (`メニュー`) at the bottom right of the dashboard and choose `設定…`.
- Press ⌘, while the dashboard has focus.

## Driving it with drive.sh

Preconditions:

- Baseline from the README.

- **Open settings.** Run `sh $D press メニュー`, `sleep 1`, `sh $D press 設定…`. A window `AXWindow "Ratokの設定"` appears in the dump with tab `[一般] =1`.
- **Change percentage mode.** Run `sh $D capture settings-before Ratokの設定`, then `sh $D press 使用量`. The dump shows `[使用量] =1`, and `defaults read dev.ratok.mac menuBarPercentageMode` prints `used`.
- **Check the preview.** Run `sh $D capture settings-after Ratokの設定` and open the PNG. The preview line under `メニューバーのプレビュー` shows ChatGPT as `42/17%` (used); with 残量 it shows the remaining percentages.
- **Provider tab.** Run `sh $D press ChatGPT` (the tab). Checkboxes `[5時間]` and `[週間]` choose the windows; untitled checkboxes follow `=ダッシュボードとメニューバーに表示`, `=名称「…」`, `=推定コスト（API換算）`, `=トークン量`. Toggle one with System Events on our PID (see SKILL.md) and re-capture the preview.
- **Hide a provider.** Turn off ダッシュボードとメニューバーに表示 on a provider tab. That provider's card disappears from `Ratok Preview` and its icon from the preview image.

## Gotchas

- The preview image has no accessible text. Only the PNG proves what the menu bar shows.
- The gear's accessible title follows the app language right away (the menu is rebuilt on a language change since 2026-12-04). The main menu's 設定… / Ratokを終了 items switch too.
- Every choice writes the user's real `dev.ratok.mac` defaults. cleanup.sh restores them; skipping it leaves the user's installed app with your choices on its next launch.
- `press ChatGPT` or `press Claude` hits the settings tab only because the settings window is searched first; with settings closed, there is no element with that title and the press fails.
- The update toggles are inert in the preview (`この起動方法では更新を利用できません`). Verify update behavior only in a real build with a feed URL.
- Untitled checkboxes cannot be pressed by label with drive.sh.

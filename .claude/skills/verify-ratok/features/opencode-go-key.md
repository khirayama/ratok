# OpenCode Go API key

The OpenCode Go tab shows where the API key was found (Keychain, environment, Claude settings, opencode auth file, or not found) and lets the user set, change or remove a key saved in Keychain. With a key, the OpenCode Go card shows 5時間, 週間 and 月間 usage from the OpenCode usage API.

## Sub-features

- `status` shows the key source or that none was found.
- `edit` opens the key editor from 設定… / 変更….
- `save` stores the key in Keychain and fetches usage.
- `remove` deletes the Ratok-saved key.

## How to get to it (user POV)

- Settings → OpenCode Go tab → 設定… or 変更….
- The OpenCode Go card's `APIキーを設定…` / `APIキーを変更…` button.

## Driving it with drive.sh

Preconditions:

- Baseline from the README. The key status reflects the user's real Keychain and `~/.claude/settings.json`, which the fixture cannot replace.
- The user has agreed to a Keychain change before any save or remove step.

- **Read status.** Run `sh $D press メニュー`, `sleep 1`, `sh $D press 設定…`, `sh $D press "OpenCode Go"`, then `sh $D dump` and read the text after `=状態`.
- **Open and cancel the editor.** Run `sh $D press 変更…` (or `設定…`), capture, then `sh $D press キャンセル`. The status returns unchanged. This path writes nothing.
- **Save or remove.** Only with the user's agreement: note the current key source first, then press 保存 or 削除, verify with `security find-generic-password -s dev.ratok.mac.opencode-go -a api-key` (exit 0 when present, 44 when absent), and restore the original state by hand.

## Gotchas

- There is no Keychain isolation and no backup. A saved or removed key changes the user's installed Ratok immediately.
- The OpenCode Go card's limits are real account data; the fixture adds no OpenCode Go log usage, so its token figures are 0.
- The settings tab title is `OpenCode Go` with a space; quote it in `press`.

# Subscription limits

Each card ends with サブスクリプション制限: a bar per window (5時間, 週間, and for OpenCode Go 月間) with used and remaining percent, the reset time and countdown, and when the values were fetched. ChatGPT also shows the Plus plan and a staleness note; Claude links to claude.ai for reset credits.

## Sub-features

- `bars` shows `<n>% 使用 · 残<m>%` and a bar per window. A past reset shows 再取得待ち, and the menu bar shows `—` instead of repeating the last figure.
- `reset` shows `リセット <date>` with a countdown; past resets show 再取得待ち instead of a guess.
- `fetched` shows `取得 <age>` with the exact time in help.
- `codex-plan` shows the plan badge (Plus) from the log.

## How to get to it (user POV)

- Open the dashboard and look at the bottom of each card.

## Driving it with drive.sh

Preconditions:

- Baseline from the README. Fixture ChatGPT limits: 5時間 42% (reset about 3 hours after launch), 週間 17%.

- **Read ChatGPT limits.** Run `sh $D dump | grep -E '使用 · 残'`. The first card's lines read `=42% 使用 · 残58%` and `=17% 使用 · 残83%`, and the header has `=Plus`.
- **Read reset.** The line after the 5時間 bar reads `=リセット <today> <time>` about 3 hours after launch, followed by a countdown.
- **Reset passing.** To test the past-reset state, write a Codex token_count line whose `resets_at` is in the past (seconds since epoch) into `codex/sessions/2026/demo/rollout.jsonl`, run `sh $D press 使用状況を更新`, and wait for `再取得待ち`.
- **Proof.** `sh $D capture limits`.

## Gotchas

- Claude and OpenCode Go limits come from the user's real accounts while signed in and replace fixture values, so their exact percentages are not assertable. Assert on structure (bars present, reset text present) for those cards and on numbers only for ChatGPT.
- Codex reset credits (リセット権) come from `codex app-server`, which fails under the fixture `CODEX_HOME`; the ChatGPT card shows no reset credits in a verify run. That is expected.
- Countdowns move. Assert on the reset clock time, not on the countdown text.

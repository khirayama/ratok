# Usage dashboard

The dashboard shows, per endpoint card (ChatGPT / OpenAI API, Claude / Anthropic API, OpenCode Go / OpenCode Go API), input and output tokens, cache read and write, an API-rate cost estimate, and a breakdown table for the chosen period and grouping.

## Sub-features

- `totals` shows input, output, cache read and cache write per endpoint.
- `period` switches between 今日, 7日間, 30日間 and 今月, in the cards' header too.
- `breakdown` groups rows by モデル別, effort別, モデル×effort, ツール別 or ツール×モデル.
- `cost` shows the estimated USD per card and per row, with unpriced tokens marked.
- `refresh` re-reads logs on 更新 and every 30 seconds.

## How to get to it (user POV)

- Click the Ratok item in the menu bar; the popover is the dashboard (verified through the `Ratok Preview` window, the same view).
- Choose a period segment or a breakdown segment at the top.
- Press the refresh button (`使用状況を更新`) at the top right.

## Driving it with drive.sh

Preconditions:

- Baseline from the README. Fixture totals are in `expected.json` in the evidence dir.

- **Pick a period.** Press 今日. Run `sh $D press 今日`. The dump shows `AXRadioButton [今日] =1` and each card header shows `=今日`.
- **Read totals.** Run `sh $D dump | grep -E 'トークン help='`. The six lines read, in card order, `9,000`, `3,500`, `38,500`, `6,400`, `0`, `0` tokens; cache lines read `キャッシュ読込 4.5K`, `キャッシュ読込 30K`, `書込 6K`.
- **Switch breakdown.** Press effort別. Run `sh $D press effort別`. Rows change from model names to labels such as `high、入力 9,000 トークン、出力 3,500 トークン、推定コスト $0.13`; a row's help gives its exact input and output.
- **Check cost.** In the model breakdown, the `claude-opus-5-5` row help reads `API換算 推定コスト: $0.14` and `単価未対応: 0 tokens`; the Claude card shows `$0.16`, the ChatGPT card `$0.13`.
- **Refresh with new data.** Append a line to the run's `claude/projects/demo/session.jsonl` (copy an existing line, change `message.id` to another `msg_01` + 22 characters, `requestId`, and the tokens), then run `sh $D press 使用状況を更新` and `sh $D wait "<new total> tokens"`. The Claude totals grow by exactly the new line (1,000 input / 600 output gives 39,500 / 7,000).
- **Proof.** `sh $D capture dashboard-before` before the action, `sh $D capture dashboard-after` after it.

## Gotchas

- The starting period is the user's saved choice, so a total that "does not match" may just be another period. Press the period first.
- A Claude record counts as Anthropic only with an Anthropic-format id (`msg_` + 24 base62) and a Claude model. Other ids or models land in the OpenCode Go card; that is the feature, not a bug in the fixture.
- Codex token_count values are cumulative. A new Codex line must carry a larger `total_token_usage`, or it counts as zero.
- Compact figures (`38.5K`) hide off-by-small errors. Assert on the help text with exact counts.

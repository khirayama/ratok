#!/usr/bin/env python3
"""Write deterministic Claude Code / Codex logs for a verification run.

Usage: seed.py <run-dir>

Creates <run-dir>/claude/projects/demo/session.jsonl, <run-dir>/claude/settings.json and
<run-dir>/codex/sessions/2026/demo/rollout.jsonl, timestamped a few minutes ago so the
"Today" period counts them, and prints the expected totals as JSON. Claude limits are
seeded separately by launch.sh through the bundled RatokCLI helper.
"""
import json
import pathlib
import sys
from datetime import datetime, timedelta, timezone

run = pathlib.Path(sys.argv[1])
now = datetime.now(timezone.utc)


def stamp(minutes_ago):
    return (now - timedelta(minutes=minutes_ago)).strftime("%Y-%m-%dT%H:%M:%S.000Z")


# Anthropic-format message IDs: msg_ + 24 base62 characters, Claude model -> Anthropic API endpoint.
claude_rows = [
    ("msg_01AAAAAAAAAAAAAAAAAAAAAA", "claude-opus-5-5", "high", 1200, 3400),
    ("msg_01BBBBBBBBBBBBBBBBBBBBBB", "claude-opus-5-5", "high", 800, 2100),
    ("msg_01CCCCCCCCCCCCCCCCCCCCCC", "claude-sonnet-5-5", "medium", 500, 900),
]
claude_dir = run / "claude/projects/demo"
claude_dir.mkdir(parents=True, exist_ok=True)
with open(claude_dir / "session.jsonl", "w") as f:
    for i, (mid, model, effort, inp, out) in enumerate(claude_rows):
        f.write(json.dumps({
            "type": "assistant", "timestamp": stamp(30 - i * 5), "requestId": f"req_{i}",
            "perTurnEffort": effort,
            "message": {"id": mid, "model": model, "usage": {
                "input_tokens": inp, "output_tokens": out,
                "cache_read_input_tokens": 10000, "cache_creation_input_tokens": 2000}},
        }) + "\n")

# Codex: cumulative token_count events; the scanner counts the deltas.
codex_dir = run / "codex/sessions/2026/demo"
codex_dir.mkdir(parents=True, exist_ok=True)
reset = int((now + timedelta(hours=3)).timestamp())
with open(codex_dir / "rollout.jsonl", "w") as f:
    f.write(json.dumps({"type": "session_meta", "timestamp": stamp(25),
                        "payload": {"id": "demo-session", "model_provider": "openai"}}) + "\n")
    f.write(json.dumps({"type": "turn_context", "timestamp": stamp(25),
                        "payload": {"model": "gpt-5.5", "effort": "high"}}) + "\n")
    for i, (total_in, total_out) in enumerate([(4000, 1500), (9000, 3500)]):
        f.write(json.dumps({"type": "event_msg", "timestamp": stamp(20 - i * 5), "payload": {
            "type": "token_count",
            "info": {"total_token_usage": {"input_tokens": total_in, "output_tokens": total_out,
                                           "cached_input_tokens": total_in // 2}},
            "rate_limits": {"limit_id": "codex", "plan_type": "plus",
                            "primary": {"used_percent": 42.0, "window_minutes": 300, "resets_at": reset},
                            "secondary": {"used_percent": 17.0, "window_minutes": 10080}},
        }}) + "\n")

# An existing user status line, so "connect" has something to wrap and "disconnect" something to restore.
with open(run / "claude/settings.json", "w") as f:
    json.dump({"statusLine": {"type": "command", "command": "echo fixture-statusline", "padding": 1}}, f)

claude_in = sum(r[3] + 10000 + 2000 for r in claude_rows)
claude_out = sum(r[4] for r in claude_rows)
print(json.dumps({
    "claude": {"input": claude_in, "output": claude_out, "cacheRead": 30000, "cacheWrite": 6000},
    "codex": {"input": 9000, "output": 3500, "cacheRead": 4500},
    "codexLimits": {"primary": 42.0, "secondary": 17.0},
}))

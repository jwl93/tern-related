#!/usr/bin/env python3
"""End timestamps (epoch ms) of the thinking blocks in an omp session's
current turn (after its last user message), in order, as JSON."""
import json
import sys
from datetime import datetime, timezone


def parse_ms(ts):
    if not isinstance(ts, str) or not ts:
        return None
    text = ts.strip()
    if text.endswith("Z"):
        text = text[:-1] + "+00:00"
    try:
        dt = datetime.fromisoformat(text)
    except ValueError:
        return None
    if dt.tzinfo is None:
        dt = dt.replace(tzinfo=timezone.utc)
    return int(dt.timestamp() * 1000)


def main():
    if len(sys.argv) < 2:
        print("[]")
        return
    stamps = []
    try:
        with open(sys.argv[1], "r", encoding="utf-8", errors="replace") as fh:
            for line in fh:
                line = line.strip()
                if not line:
                    continue
                # Skip lines that cannot be a user boundary or a thinking block.
                if (
                    '"role":"user"' not in line
                    and '"role": "user"' not in line
                    and '"type":"thinking"' not in line
                ):
                    continue
                try:
                    event = json.loads(line)
                except Exception:
                    continue
                if event.get("type") != "message":
                    continue
                message = event.get("message")
                if not isinstance(message, dict):
                    continue
                role = message.get("role")
                if role == "user":
                    stamps = []
                    continue
                if role != "assistant":
                    continue
                content = message.get("content")
                if not isinstance(content, list):
                    continue
                count = sum(
                    1
                    for block in content
                    if isinstance(block, dict) and block.get("type") == "thinking"
                )
                if count <= 0:
                    continue
                ms = parse_ms(event.get("timestamp"))
                if ms is None:
                    continue
                for _ in range(count):
                    stamps.append(ms)
    except OSError:
        print("[]")
        return
    print(json.dumps(stamps))


if __name__ == "__main__":
    main()

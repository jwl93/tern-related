#!/usr/bin/env python3
"""Aggregate today's DeepSeek token usage from local omp session logs.

DeepSeek's API publishes no usage endpoint; this mirrors the local ledger
behind `omp stats --json`, filtered to today (local time) and to the
deepseek provider. Output is one small JSON object on stdout.
"""

import json
import os
import sys
import time
from datetime import datetime, timedelta, timezone


def parse_ts(value):
    if isinstance(value, (int, float)):
        return datetime.fromtimestamp(value / 1000.0, tz=timezone.utc)
    if isinstance(value, str):
        text = value.strip()
        if text.endswith("Z"):
            text = text[:-1] + "+00:00"
        try:
            dt = datetime.fromisoformat(text)
        except ValueError:
            return None
        if dt.tzinfo is None:
            dt = dt.replace(tzinfo=timezone.utc)
        return dt.astimezone(timezone.utc)
    return None


def sessions_root():
    override = os.environ.get("OMP_SESSION_DIR")
    if override:
        return override
    home = os.environ.get("HOME") or os.environ.get("USERPROFILE") or os.path.expanduser("~")
    return os.path.join(home, ".omp", "agent", "sessions")


def main():
    now_local = datetime.now().astimezone()
    day_start_local = now_local.replace(hour=0, minute=0, second=0, microsecond=0)
    day_end_local = day_start_local + timedelta(days=1)
    day_start = day_start_local.astimezone(timezone.utc)
    day_end = day_end_local.astimezone(timezone.utc)
    min_mtime = day_start.timestamp()

    requests = 0
    tokens = {"input": 0, "output": 0, "cacheRead": 0, "cacheWrite": 0}
    cost = 0.0

    root = sessions_root()
    files = []
    if os.path.isdir(root):
        for dirpath, _dirnames, filenames in os.walk(root):
            for name in filenames:
                if not name.endswith(".jsonl"):
                    continue
                path = os.path.join(dirpath, name)
                try:
                    if os.path.getmtime(path) < min_mtime:
                        continue
                except OSError:
                    continue
                files.append(path)

    for path in files:
        try:
            handle = open(path, "r", encoding="utf-8", errors="replace")
        except OSError:
            continue
        with handle:
            for line in handle:
                if '"usage"' not in line:
                    continue
                try:
                    record = json.loads(line)
                except ValueError:
                    continue
                kind = record.get("type")
                if kind == "message":
                    message = record.get("message") or {}
                    usage = message.get("usage")
                    provider = message.get("provider")
                    model = message.get("model")
                elif kind == "model_usage":
                    usage = record.get("usage")
                    provider = record.get("provider")
                    model = record.get("model")
                else:
                    continue
                if not isinstance(usage, dict):
                    continue
                if provider is not None:
                    if provider != "deepseek":
                        continue
                elif not (isinstance(model, str) and model.startswith("deepseek")):
                    continue
                when = parse_ts(record.get("timestamp"))
                if when is None or when < day_start or when >= day_end:
                    continue

                requests += 1
                for key in tokens:
                    value = usage.get(key)
                    if isinstance(value, (int, float)):
                        tokens[key] += value
                usage_cost = usage.get("cost")
                if isinstance(usage_cost, dict):
                    total = usage_cost.get("total")
                    if isinstance(total, (int, float)):
                        cost += total

    result = {
        "day": day_start_local.strftime("%Y-%m-%d"),
        "requests": requests,
        "input": tokens["input"],
        "output": tokens["output"],
        "cacheRead": tokens["cacheRead"],
        "cacheWrite": tokens["cacheWrite"],
        "cost": round(cost, 6),
        "generatedAt": int(time.time()),
    }
    sys.stdout.buffer.write(
        json.dumps(result, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
    )
    sys.stdout.buffer.write(b"\n")


if __name__ == "__main__":
    main()

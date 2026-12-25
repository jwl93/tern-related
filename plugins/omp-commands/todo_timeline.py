#!/usr/bin/env python3
"""Todo snapshots from an omp session JSONL: [{at: epoch ms, phases: [...]}]."""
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


def normalize_phases(raw):
    phases = []
    if not isinstance(raw, list):
        return phases
    for phase in raw:
        if not isinstance(phase, dict):
            continue
        tasks = []
        items = phase.get("tasks")
        if not isinstance(items, list):
            items = phase.get("items")
        if not isinstance(items, list):
            items = []
        for task in items:
            if not isinstance(task, dict):
                continue
            notes = task.get("notes")
            note = ""
            if isinstance(notes, list) and notes and isinstance(notes[-1], str):
                note = notes[-1]
            tasks.append(
                {
                    "content": str(task.get("content") or task.get("text") or ""),
                    "status": str(task.get("status") or "pending"),
                    "note": note,
                }
            )
        phases.append(
            {
                "name": str(phase.get("name") or phase.get("title") or ""),
                "tasks": tasks,
            }
        )
    return phases


def main():
    if len(sys.argv) < 2:
        print("[]")
        return
    snapshots = []
    try:
        with open(sys.argv[1], "r", encoding="utf-8", errors="replace") as fh:
            for line in fh:
                line = line.strip()
                if not line:
                    continue
                # Todo snapshots are rare; skip parsing unrelated lines.
                if '"todo"' not in line:
                    continue
                try:
                    event = json.loads(line)
                except Exception:
                    continue
                if event.get("type") != "message":
                    continue
                message = event.get("message")
                if not isinstance(message, dict) or message.get("role") != "toolResult":
                    continue
                if message.get("toolName") != "todo" or message.get("isError") is True:
                    continue
                details = message.get("details")
                if not isinstance(details, dict):
                    continue
                phases_raw = details.get("phases")
                if not isinstance(phases_raw, list):
                    continue
                at = parse_ms(event.get("timestamp"))
                if at is None:
                    continue
                snapshots.append({"at": at, "phases": normalize_phases(phases_raw)})
    except OSError:
        print("[]")
        return
    sys.stdout.buffer.write(
        json.dumps(snapshots, ensure_ascii=False).encode("utf-8")
    )


if __name__ == "__main__":
    main()

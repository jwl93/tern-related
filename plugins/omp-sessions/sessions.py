#!/usr/bin/env python3
"""List recent omp sessions as JSON for the omp-sessions plugin.

Scans ~/.omp/agent/sessions/<encoded-cwd>/*.jsonl and reports the title, cwd,
session id, first user message snippet and file mtime (newest first).
"""
import json
import os
import sys
from pathlib import Path

HEAD_BYTES = 64 * 1024
LIMIT = 40


def first_user_text(message):
    content = message.get("content")
    parts = []
    if isinstance(content, str):
        parts.append(content)
    elif isinstance(content, list):
        for part in content:
            if isinstance(part, dict) and part.get("type") == "text":
                text = part.get("text")
                if isinstance(text, str):
                    parts.append(text)
    return " ".join(" ".join(parts).split())[:80]


def read_session(path):
    try:
        stat = path.stat()
        with open(path, "r", encoding="utf-8", errors="replace") as fh:
            head = fh.read(HEAD_BYTES)
    except OSError:
        return None
    title = ""
    cwd = ""
    sid = ""
    first_user = ""
    has_message = False
    for line in head.splitlines():
        try:
            event = json.loads(line)
        except Exception:
            continue
        kind = event.get("type")
        if kind == "title" and not title:
            title = str(event.get("title") or "").strip()
        elif kind == "session":
            cwd = str(event.get("cwd") or "")
            sid = str(event.get("id") or "")
        elif kind == "message":
            message = event.get("message")
            if isinstance(message, dict):
                has_message = True
                if not first_user and message.get("role") == "user":
                    first_user = first_user_text(message)
    if not sid or not has_message:
        return None
    return {
        "path": str(path),
        "title": title or first_user or sid[:8],
        "cwd": cwd,
        "id": sid,
        "mtime": int(stat.st_mtime),
        "first_user": first_user,
    }


def main():
    root = Path(os.environ.get("OMP_SESSIONS_DIR") or (Path.home() / ".omp" / "agent" / "sessions"))
    items = []
    if root.is_dir():
        try:
            dirs = [entry for entry in root.iterdir() if entry.is_dir()]
        except OSError:
            dirs = []
        for directory in dirs:
            try:
                files = list(directory.glob("*.jsonl"))
            except OSError:
                continue
            for file in files:
                if not file.is_file():
                    continue
                item = read_session(file)
                if item is not None:
                    items.append(item)
    items.sort(key=lambda item: item["mtime"], reverse=True)
    # Tern spawns Python without a UTF-8 console on Windows; write bytes so
    # non-ASCII session titles never fail on the console code page.
    sys.stdout.buffer.write(
        json.dumps(items[:LIMIT], ensure_ascii=False).encode("utf-8")
    )


if __name__ == "__main__":
    main()

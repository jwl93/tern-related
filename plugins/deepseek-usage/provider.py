#!/usr/bin/env python3
"""Provider of the newest model used in an omp session JSONL file.

Prints {"provider": "...", "model": "..."} as JSON. Scans backwards so a
23 MB session file only costs reading the tail. Recognizes, newest first:

- `model_change` events: `"model": "provider/model"`
- `committed-head` custom events: `"modelKey": "provider\\0model\\0"`
- assistant messages: `message.provider` / `message.model`

A model served through another subscription provider (e.g. a MiniMax Token Plan
`minimax-code-cn/DeepSeek-Flash`) keeps its own provider here, so the quota
widget can tell it apart from the same model on another provider.
"""
import json
import os
import sys

CHUNK = 256 * 1024
MAX_BYTES = 8 * 1024 * 1024


def emit(provider, model):
    print(json.dumps({"provider": provider or "", "model": model or ""}))


def provider_of_event(event):
    kind = event.get("type")
    if kind == "model_change":
        model = event.get("model")
        if isinstance(model, str) and "/" in model:
            provider, _, name = model.partition("/")
            if provider:
                return provider, name
    elif kind == "custom" and event.get("customType") == "committed-head":
        data = event.get("data")
        if isinstance(data, dict):
            key = data.get("modelKey")
            if isinstance(key, str) and key:
                parts = key.split("\x00")
                provider = parts[0] if parts else ""
                model = parts[1] if len(parts) > 1 else ""
                if provider:
                    return provider, model
    elif kind == "message":
        message = event.get("message")
        if isinstance(message, dict) and message.get("role") == "assistant":
            provider = message.get("provider")
            if isinstance(provider, str) and provider:
                model = message.get("model")
                return provider, model if isinstance(model, str) else ""
    return None


def scan(path):
    try:
        size = os.path.getsize(path)
    except OSError:
        return
    if size <= 0:
        return
    pos = size
    leftover = b""
    scanned = 0
    with open(path, "rb") as fh:
        while pos > 0 and scanned < MAX_BYTES:
            step = min(CHUNK, pos)
            pos -= step
            scanned += step
            fh.seek(pos)
            block = fh.read(step) + leftover
            lines = block.split(b"\n")
            if pos > 0:
                leftover = lines.pop(0) if lines else b""
            else:
                leftover = b""
            for raw in reversed(lines):
                raw = raw.strip()
                if not raw or b"provider" not in raw and b"model_change" not in raw and b"modelKey" not in raw:
                    continue
                try:
                    event = json.loads(raw.decode("utf-8", "replace"))
                except Exception:
                    continue
                if not isinstance(event, dict):
                    continue
                found = provider_of_event(event)
                if found is not None:
                    return found
    return None


def main():
    if len(sys.argv) < 2:
        emit("", "")
        return
    found = scan(sys.argv[1])
    if found is None:
        emit("", "")
    else:
        emit(found[0], found[1])


if __name__ == "__main__":
    main()

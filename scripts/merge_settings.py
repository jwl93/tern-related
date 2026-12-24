#!/usr/bin/env python3
"""Merge the portable Tern settings patch into a machine's settings.json.

Top-level keys in the patch replace the matching keys in the target. Other
machine-specific keys (start_folder, carly, plugins_disabled, ...) are kept.
"""

import json
import os
import sys
import tempfile


def load_object(path, missing_ok=False):
    try:
        with open(path, "r", encoding="utf-8") as handle:
            value = json.load(handle)
    except FileNotFoundError:
        if missing_ok:
            return {}
        raise
    if not isinstance(value, dict):
        raise ValueError(f"{path}: expected a JSON object")
    return value


def main():
    args = sys.argv[1:]
    if len(args) < 2:
        raise SystemExit("usage: merge_settings.py PATCH SETTINGS [--check]")
    patch_path, target_path = args[0], args[1]
    check = "--check" in args[2:]

    patch = load_object(patch_path)
    current = load_object(target_path, missing_ok=True)

    changed = [key for key, value in patch.items() if current.get(key) != value]
    if check:
        if changed:
            print("settings mismatch: " + ", ".join(changed))
            raise SystemExit(1)
        print("settings match " + patch_path)
        return

    if not changed:
        print("settings already up to date: " + target_path)
        return

    merged = dict(current)
    merged.update(patch)
    directory = os.path.dirname(os.path.abspath(target_path))
    os.makedirs(directory, exist_ok=True)
    mode = None
    try:
        mode = os.stat(target_path).st_mode & 0o777
    except FileNotFoundError:
        pass
    fd, temp_path = tempfile.mkstemp(prefix=".settings.", suffix=".tmp", dir=directory)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            json.dump(merged, handle, ensure_ascii=False, indent=2)
            handle.write("\n")
        if mode is not None:
            os.chmod(temp_path, mode)
        os.replace(temp_path, target_path)
    except BaseException:
        try:
            os.unlink(temp_path)
        except OSError:
            pass
        raise
    print("updated settings keys: " + ", ".join(changed))


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, json.JSONDecodeError) as error:
        print(f"merge_settings.py: {error}", file=sys.stderr)
        raise SystemExit(1)

# OMP Commands

Left-docked execution panel for the focused omp session. It lists the latest
shell and eval commands newest first with their start time, duration and active
todo task, and renders the session's todo checklist with per-phase progress
above them.

## Install

```sh
tern plugin install github.com/jwl93/tern-related/plugins/omp-commands
```

## Features

- Shows the ten latest `bash` and `eval` commands of the focused omp session,
  newest first, with status icon, start time (`HH:MM:SS`, or `MM-DD HH:MM` on
  other days), duration and the full wrapped command text.
- Reads omp's todo snapshots from the session JSONL (`todo_timeline.py`) and
  renders phases, tasks and progress (`done/total`) at the top of the panel.
  Each command gets the active phase/task at its start time as a badge when
  known.
- Header shows the agent state and total command count; clicking the title
  collapses or expands the panel (state kept in plugin `kv`).
- Shares the left dock column with `agent-panel` and `omp-thinking`, moving
  below the thinking panel while it is visible and taking the remaining column
  height. Drag its bottom grip to shorten it, or double-click the grip to
  restore the default height (stored in plugin `kv`).
- Only appears when the focused pane is an omp chat session.

## Requirements

- omp (managed by Tern).
- Python 3 on `PATH` to read todo snapshots (`/usr/bin/python3` on macOS,
  `python` on Windows; override with `PYTHON_BIN`). On Windows the script
  writes UTF-8 bytes so non-ASCII todo text does not depend on the console code page.

## Files

| File | Purpose |
| --- | --- |
| `plugin.toml` | Manifest (id `omp-commands`) |
| `window.luau` | Reads the focused omp transcript and todo snapshots, feeds the panel model |
| `ui.luau`, `panel.css` | Docked panel UI |
| `todo_timeline.py` | Extracts todo snapshots from an omp session JSONL |

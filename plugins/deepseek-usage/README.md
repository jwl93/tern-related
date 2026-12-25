# DeepSeek Usage

Widget-bar plugin showing the DeepSeek API balance and today's estimated omp
token usage. The widget appears only while the focused pane is an agent using a
DeepSeek model.

## Install

```sh
tern plugin install github.com/jwl93/tern-related/plugins/deepseek-usage
```

## Features

- Shows the DeepSeek account balance from the official `/user/balance` endpoint
  and today's estimated requests, input/output tokens, cache hits and cost from
  local omp session logs.
- Only visible when the focused agent's model contains `deepseek`; updates every
  minute in the host half and immediately when the focused model changes.
- Warns in the widget tone when the balance is low, and reports balance or usage
  errors inline.

## Configuration

The API key is read from the environment Tern starts from, or from `~/.zshrc`:

```sh
export DEEPSEEK_API_KEY='sk-...'
```

`ANTHROPIC_AUTH_TOKEN` is also accepted as a fallback. On Windows, set one of
these variables in the environment Tern starts from (user/system environment
variables); `~/.zshrc` is only used on macOS/Linux.

## Requirements

- Python 3 on `PATH` (override with `PYTHON_BIN`).
- A valid DeepSeek API key for the balance request; usage is a local estimate
  from omp session logs (DeepSeek exposes no usage API).

## Files

| File | Purpose |
| --- | --- |
| `plugin.toml` | Manifest (id `deepseek-usage`) |
| `host.luau` | Polls balance and local omp usage into plugin `kv` |
| `window.luau` | Shows or hides the widget for the focused model |
| `widget.luau`, `deepseek-usage.css` | Widget rendering and styles |
| `usage.py` | Aggregates today's omp usage for the DeepSeek provider |

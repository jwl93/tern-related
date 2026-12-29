# DeepSeek Usage

Widget-bar plugin showing the DeepSeek API balance and today's estimated omp
token usage. The widget appears only while the focused pane is an agent using
the DeepSeek provider. A DeepSeek model served through another subscription
provider (for example `minimax-code-cn/DeepSeek-Flash` from a MiniMax Token
Plan) keeps its own provider, so it does not show this balance widget.

## Install

```sh
tern plugin install github.com/jwl93/tern-related/plugins/deepseek-usage
```

## Features

- Shows the DeepSeek account balance from the official `/user/balance` endpoint
  and today's estimated requests, input/output tokens, cache hits and cost from
  local omp session logs.
- Shows the current official
  [DeepSeek billing period](https://api-docs.deepseek.com/zh-cn/quick_start/pricing)
  as `高峰` or `低谷` in the widget bar, with the current tier, Beijing time,
  next transition and pricing rule in the hover card. Peak is Monday–Friday
  09:00–12:00 and 14:00–18:00 Beijing time (excluding Chinese statutory
  holidays); all other times are off-peak, priced at half the peak rate.
- Only visible when the focused agent's newest omp session provider contains
  `deepseek` (falls back to the model name if the provider cannot be read);
  updates every minute in the host half and immediately when the focused agent
  or provider changes.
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

- Python 3 on `PATH` (override with `PYTHON_BIN`); also used by `provider.py`
  to read the focused omp session's newest provider.
- A valid DeepSeek API key for the balance request; usage is a local estimate
  from omp session logs (DeepSeek exposes no usage API).
- The peak/off-peak holiday calendar in `usage.py` covers Chinese statutory
  holidays for 2026–2027, following the State Council notices. Update
  `HOLIDAY_RANGES` when the next year's schedule is published.

## Files

| File | Purpose |
| --- | --- |
| `plugin.toml` | Manifest (id `deepseek-usage`) |
| `host.luau` | Polls balance and local omp usage into plugin `kv` |
| `window.luau` | Shows or hides the widget for the focused provider/model |
| `provider.py` | Reads the newest provider/model from the omp session JSONL |
| `widget.luau`, `deepseek-usage.css` | Widget rendering and styles |
| `usage.py` | Aggregates today's omp usage and computes the peak/off-peak billing period |

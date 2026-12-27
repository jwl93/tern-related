# Skill Marketplace for Tern

Searches [SkillHub](https://skillhub.cn) (Tencent's domestic ClawHub mirror and
community) inside Tern and installs agent skills under `~/.agents/skills/`.

## Install

```sh
tern plugin install github.com/jwl93/tern-related/plugins/skill-market
```

## Features

- fetches the SkillHub catalog over the domestic `api.skillhub.cn` endpoint,
  sorted by downloads, and caches the last result plus a 10-minute TTL
- SkillHub caps each page at 100 skills; the UI shows loaded/total counts
  and loads additional pages on demand with **加载更多** (or `m`)
- remote keyword search (debounced) with local 分类 / 来源 filters and tabs for
  全部 / 已安装 / 已认证 / 社区
- detail card with description, author, version, download/star/install counts,
  tags, SkillHub namespace/slug, source link and copy-link action
- installs and updates a skill by downloading its zip, validating archive paths
  (no zip-slip / absolute paths) and extracting it to `~/.agents/skills/<slug>`
- records `.skill-origin.json` (source, namespace, slug, version, url) so
  updates and removals stay scoped to skills installed by this plugin
- lists manually installed local skills separately under the 已安装 filter and
  removes only after an explicit confirmation step
- shows the full install log on failure

Third-party skills can contain executable scripts. The detail card warns about
this; review a skill's `SKILL.md` and scripts before running it.

## Open it

- Command palette: **打开技能市场**
- Widget bar: pin **技能市场** (`skill-market/skill-market`) in Edit widgets;
  click it or its card's **打开市场** button
- Keyboard: `/` or ⌘F focus search, ↑↓ move, Enter/o open SkillHub or a local
  directory, `i` install/update, `d` remove (then `y` to confirm), `m` load
  more, `r` refresh, Tab cycle tabs, Esc close or clear

## Requirements

- `curl.exe` (Windows) or `curl` (Unix) for downloading skill zips; PowerShell
  5+ on Windows, `unzip` or `tar` on Unix.
- Tern 1.0.x with `tern.fetch`, `tern.fs`, `tern.process.spawn` and `tern.kv`.

## Files

- `catalog.luau` — text and entry-matching helpers
- `store.luau` — SkillHub API client, cache, local skill scan, install/remove
  process launcher
- `host.luau` — the `skill-market.market` block UI and operation lifecycle
- `window.luau` — palette command, widget entry, widget action
- `scripts/install-skill.ps1` / `scripts/install-skill.sh` — zip download,
  path validation and extraction

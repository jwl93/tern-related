# Plugin Marketplace for Tern

Browses the [Awesome Tern](https://github.com/theblazehen/awesome-tern) catalog
inside Tern with search and filters, and installs, updates or removes plugins
through the `tern plugin` CLI.

## Install

```sh
tern plugin install github.com/jwl93/tern-related/plugins/marketplace
```

## Features

A single Tern plugin that turns the Awesome Tern community catalog into an
in-Tern marketplace:

- fetches and caches `list.yml` from Awesome Tern (GitHub contents API raw, then raw.githubusercontent.com, then jsDelivr fallback; 6 h TTL)
- searches names, descriptions, categories, sources, and kinds
- filters by type (全部 / 插件 / 已安装 / 应用 / 其他); tab counts follow the
  active search, 分类 and 来源 filters
- filters by **分类** (grouped Awesome Tern categories with facet counts) and
  **来源** (GitHub owner or site host), both searchable and counted against the
  other active filters
- shows a result summary with active filter conditions and one-click clear
- shows installed state, version, load status, and origin of every plugin
- installs / updates (`--force`) / uninstalls / unlinks plugins via `tern plugin`
- lists locally installed plugins that are not in the catalog (`已安装` filter)
- opens source pages, copies install commands, and shows CLI output

## Open it

- Command palette: **打开插件市场**
- Widget bar: pin **插件市场** (marketplace/market) in Edit widgets; it shows
  `插件 N` and clicking it or its card's **打开插件** button opens the block
- Keyboard: `/` or ⌘F focus search, ↑↓ move, Enter/o open source, `i` install or
  update, `d` remove (then `y` to confirm), `r` refresh, Tab cycle type
  filters, Esc close an open filter or clear active filters

## Files

- `catalog.luau` — Awesome Tern YAML subset parser, install source translation,
  repo identity matching, text helpers
- `store.luau` — shared host state: catalog fetch + cache, installed inventory,
  `tern plugin list --json` scanning, CLI spawn
- `host.luau` — the `marketplace.market` block UI and operation lifecycle
- `window.luau` — palette command, widget-bar entry, widget action

Operations survive plugin reloads: a successful install triggers Tern's plugin
reload, which restarts this block; its saved busy state carries the child PID
and the new VM finishes the operation through the host `process_exit` event.

## Install during development

```sh
tern plugin link ~/code/tern-related/plugins/marketplace
tern plugin reload marketplace
```

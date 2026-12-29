# QuoteWatchMenuBar

A tiny macOS menu bar app for the same watchlist as the Tern `quote-watch` plugin. It reads `watchlist.json` and `kv.json` from Tern's plugin data directory, so symbols added in Tern and the primary symbol set in Tern's widget card are picked up automatically.

- Every watched symbol is tiled as its own menu bar item in watchlist order: `名称 价格 涨跌幅 [最低: …  开盘: …  最高: …]` plus a 34×14 intraday sparkline on the right, using the high-contrast dashboard palette: red `#F2495C` for up, green `#73BF69` for down. Low/open/high come from the same quote payload's `qt` fields (missing or zero values render as `—`). The sparkline is built from the same `minute`/`usMinute` response's minute prices (falling back to prev-close → last price when fewer than two points exist), with the same red/green tone and a subtle fill.
- Clicking any item opens one shared dropdown: every watched symbol (primary marked with `●`), click a row to copy it, current market status, `刷新`, `订阅行情…`, `管理订阅…`, `在 Finder 显示自选文件`, `退出`.
- `订阅行情…` accepts a code (`sh600519`, `hk00700`, `usNVDA`, bare codes) or a name (`贵州茅台`, `腾讯`) and searches Tencent smartbox for matching stocks; the result is appended to the same `watchlist.json` (max 24) and picked up by Tern's widget automatically.
- `管理订阅…` removes a symbol from `watchlist.json`.
- Polls every 5 seconds during trading or pre-open auctions (HK 09:00–09:30, A-share 09:15–09:30) and every 30 seconds while closed.
- Uses the same Tencent quote endpoint and `ifzq.gtimg.cn` → `proxy.finance.qq.com` fallback as the plugin.

## Build / install

```sh
./build.sh            # build build/QuoteWatchMenuBar.app
./build.sh --install  # copy to ~/Applications and launch
```

The app is an accessory (`LSUIElement`) app: it has no Dock icon and lives only in the menu bar. To start it at login, add it under System Settings › General › Login Items. It is not sandboxed and only reads/writes Tern's local plugin data plus the quote/search endpoints.

On macOS 26 Tahoe in Dark mode the default menu bar can pick up the wallpaper's tint (e.g. blue) because it is transparent. For a solid black menu bar behind the quotes, enable System Settings › Accessibility › Display › Reduce transparency; this also makes the Dock and other translucent surfaces opaque. `Show menu bar background` alone only adds a translucent blurred strip.

## Data locations

- Watchlist: `~/Library/Application Support/Tern/plugin-data/quote-watch/watchlist.json`
- Primary symbol: `primary` in `~/Library/Application Support/Tern/plugin-data/quote-watch/kv.json` (marks the Tern widget's pinned symbol; the menu bar shows all watchlist symbols).

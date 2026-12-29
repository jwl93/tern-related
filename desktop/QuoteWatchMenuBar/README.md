# QuoteWatchMenuBar

A tiny macOS menu bar app for the same watchlist as the Tern `quote-watch` plugin. It reads `watchlist.json` and `kv.json` from Tern's plugin data directory, so symbols added in Tern and the primary symbol set in Tern's widget card are picked up automatically.

- Menu bar text: `名称 价格 涨跌幅` for the primary symbol (red up, green down).
- Dropdown: every watched symbol with price and percent change; click a row to copy it.
- `刷新` refreshes immediately; `在 Finder 显示自选文件` reveals the watchlist; `退出` quits.
- Polls every 5 seconds during trading or pre-open auctions (HK 09:00–09:30, A-share 09:15–09:30) and every 30 seconds while closed.
- Uses the same Tencent quote endpoint and `ifzq.gtimg.cn` → `proxy.finance.qq.com` fallback as the plugin.

## Build / install

```sh
./build.sh            # build build/QuoteWatchMenuBar.app
./build.sh --install  # copy to ~/Applications and launch
```

The app is an accessory (`LSUIElement`) app: it has no Dock icon and lives only in the menu bar. To start it at login, add it under System Settings › General › Login Items. It is not sandboxed and only reads Tern's local plugin data plus the quote endpoint.

## Data locations

- Watchlist: `~/Library/Application Support/Tern/plugin-data/quote-watch/watchlist.json`
- Primary symbol: `primary` in `~/Library/Application Support/Tern/plugin-data/quote-watch/kv.json`

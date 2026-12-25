# WeChat ClawBot Bridge

Widget-bar plugin showing the binding between a WeChat ClawBot account and the
current omp session, plus the local bridge process health and message stats.

## Install

```sh
tern plugin install github.com/jwl93/tern-related/plugins/wechat-bridge
```

## State

The widget polls JSON files written by the local ClawBot bridge (`bridge.json`,
`bridge-state.json`, `heartbeat.json`). It never reads `account.json` (which
contains the login token), makes no network requests, and only displays the
binding/status fields locally in Tern. By default it reads
`~/.wechat-clawbot-bridge/.state` (`%USERPROFILE%\.wechat-clawbot-bridge\.state`
on Windows); set `WECHAT_BRIDGE_STATE_DIR` in Tern's environment to point at
another bridge state directory. Keep the bridge's `.state/` directory private
and never commit it.

Add the widget id `wechat-bridge/binding` to Tern's `widgets` setting (this
repository's `config/settings.patch.json` already includes it).

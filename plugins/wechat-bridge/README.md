# WeChat ClawBot Bridge

Widget-bar plugin showing the binding between a WeChat ClawBot account and the
current omp session, plus the local bridge process health and message stats.

## Install

```sh
tern plugin install github.com/jwl93/tern-related/plugins/wechat-bridge
```

## State

The widget polls JSON files written by the local ClawBot bridge (`account.json`,
`bridge.json`, `bridge-state.json`, `heartbeat.json`). By default it reads
`C:/share/work/terns/wechat-clawbot-bridge/.state`; set
`WECHAT_BRIDGE_STATE_DIR` in Tern's environment to point at another bridge state
directory.

Add the widget id `wechat-bridge/binding` to Tern's `widgets` setting (this
repository's `config/settings.patch.json` already includes it).

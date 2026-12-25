# Remote Servers for Tern

A Tern plugin for managing SSH servers and getting to a shell or a health
check fast.

## Install

```sh
tern plugin install github.com/jwl93/tern-related/plugins/remote-servers
```

## Features

- Server inventory stored in Tern plugin KV, seeded with `root@203.0.113.10`.
- **Connect** opens `ssh` in a new tab, **Split** opens it in a split beside
  the manager. Both use the user's SSH agent / default keys, or an optional
  `IdentityFile`.
- **Health check** probes every server asynchronously over
  `ssh -T -o BatchMode=yes` and shows online/offline status, latency, hostname
  and kernel; stale servers are rechecked automatically (5-minute TTL).
- **Diagnostics** collects system, load, CPU/memory, disk, top processes,
  failed systemd units, Docker containers and listening ports in one read-only
  remote script and shows the output in a sheet.
- Compact virtualized server list (one line per machine: name, address and
  short status) with a compact selected-server action card, so large
  inventories stay scannable.
- Search the server list by name, address, host, user or note: press `/`, click
  the search field, or use its clear button. `Esc` clears and closes the search.
- Add, edit, delete servers with address parsing (`user@host[:port]`, `host`,
  optional identity file and note).
- Import concrete `Host` entries from `~/.ssh/config` with one click or `i`.
- Widget-bar entry with per-server quick **连接 / 分屏** buttons in its hover
  card; clicking the widget opens the manager.
- Palette commands: **打开远程服务器**, **快速连接远程服务器…** and
  **让 AI 生成远程命令…**.
- **Terminal-bound omp**: every SSH connection opened by the plugin gets exactly
  one native omp agent pane below the terminal (the terminal keeps focus). The
  manager split and tab launches reuse the user's current/last remote-layout
  sizes: the manager-vs-terminal width share and the terminal-vs-omp height
  share are captured from the existing layout and updated whenever a divider is
  dragged. They fall back to terminal 62% / omp 38% only before a layout exists.
  The omp pane is bound to that terminal pane ID and
  told how to read and drive it with `tern capture`, `tern run` and `tern send`.
  Talk to omp directly in that pane; follow-up questions stay in the same
  session, and no extra omp or answer pane is opened per question. The mapping
  survives plugin reloads; closing the terminal closes its omp, and closing the
  omp pane gives the space back to the terminal. Manager AI actions reuse the
  bound omp when one exists.
- **问 AI / AI 分屏**: send the diagnostic output, health check and current SSH
  terminal context (selected text, else the last 120 lines with scrollback) to
  a new native Tern agent session. The agent runs locally with passwordless SSH
  access. The plugin does not override Tern/omp's approval mode; the prompt
  enforces read-only checks and requires explicit confirmation before any
  mutation.
- **AI 命令 / 让 AI 生成远程命令…**: describe a goal in a prompt; the agent
  reads the server context and produces explained, copy-ready commands with
  risks and rollback notes. It is told not to execute mutating commands.

On Windows, the terminal launcher uses PowerShell single-quote quoting for
paths or SSH arguments containing spaces or special characters.

## Keyboard

| Key | Action |
| --- | --- |
| `↑` / `↓` or `j` / `k` | Select server |
| `/` | Focus server search |
| `Enter` or `c` | Connect in a new tab |
| `s` | Connect in a split |
| `d` | Run diagnostics and open the result sheet |
| `t` | Test connection |
| `g` | AI command generator |
| `e` | Edit server |
| `a` | Add server |
| `i` | Import `~/.ssh/config` |
| `r` | Refresh all statuses |
| `x` | Delete (then `y` to confirm) |
| `Esc` | Clear search, close overlay / cancel |

Inside the add/edit form: `Tab` / `Shift+Tab` cycle fields, `Enter` saves,
`Esc` cancels.

Inside the diagnostics sheet: `a` asks AI (new tab), `r` reruns, `c` copies
the output, `Esc` closes. The AI tab/panel gets a Markdown context file in
`<plugin-data>/ai/`; the plugin appends the SSH terminal excerpt (if a
connection opened from the manager is still alive) and the user goal.

The legacy `AI 问答` bar block remains only so already-open bar panes keep
working; new connections do not create it. Close an old bar pane if present.
Go straight to the omp pane below the terminal to ask questions.

## Files

- `servers.luau` — shared address parsing, SSH argv/command builder, KV
  inventory access, `~/.ssh/config` parser, diagnostics scripts and AI context
  Markdown builder.
- `host.luau` — manager block UI, health checks, diagnostics, inventory
  mutations, AI context file creation and the host widget.
- `window.luau` — palette commands and the `tern-remote-servers:` link router
  that opens SSH tabs/splits and launches AI sessions via `cx.agents:start`.
- `remote-servers.css` — legacy styling for old AI bar panes.

## Development

During development, link the folder so Tern reloads on save:

```sh
tern plugin unlink remote-servers
tern plugin link ~/code/tern-related/plugins/remote-servers
```

The example server uses the existing key / ssh-agent. For a server that needs
a specific key, set **私钥文件** in the form (for example
`~/.ssh/id_ed25519`).

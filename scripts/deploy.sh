#!/usr/bin/env bash
# Deploy the portable Tern plugins, themes and settings from this repository.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=scripts/lib.sh
source "$ROOT/scripts/lib.sh"

CONFIG_DIR="$(detect_config_dir)"
TERN_BIN="$(detect_tern_bin || true)"
PYTHON_BIN="$(detect_python_bin || true)"

if [[ -z "$TERN_BIN" || ! -x "$TERN_BIN" ]]; then
	echo "error: Tern CLI not found. Install Tern, or set TERN_BIN=/path/to/tern." >&2
	exit 1
fi
if [[ -z "$PYTHON_BIN" ]]; then
	echo "error: python3 is required (used by the DeepSeek usage widget and settings merge)." >&2
	exit 1
fi

PLUGIN_DIR="$CONFIG_DIR/plugins"
THEME_DIR="$CONFIG_DIR/themes"
SETTINGS="$CONFIG_DIR/settings.json"
PATCH="$ROOT/config/settings.patch.json"

echo "Tern config: $CONFIG_DIR"
echo "Tern CLI:    $TERN_BIN ($("$TERN_BIN" --version 2>/dev/null | head -n 1))"
mkdir -p "$PLUGIN_DIR" "$THEME_DIR"

if [[ -f "$SETTINGS" ]] && ! "$PYTHON_BIN" "$ROOT/scripts/merge_settings.py" "$PATCH" "$SETTINGS" --check >/dev/null 2>&1; then
	backup="$SETTINGS.bak.$(date +%Y%m%d-%H%M%S)"
	cp -p "$SETTINGS" "$backup"
	echo "Backed up settings to $backup"
fi

for plugin_dir in "$ROOT"/plugins/*; do
	[[ -d "$plugin_dir" ]] || continue
	id="$(basename "$plugin_dir")"
	if [[ -f "$PLUGIN_DIR/$id.path" ]]; then
		echo "Unlinking dev-linked plugin $id"
		"$TERN_BIN" plugin unlink "$id"
	fi
	"$TERN_BIN" plugin install "$plugin_dir" --force
done

cp "$ROOT"/themes/*.css "$THEME_DIR/"
echo "Installed themes: dark-tern-hud.css, light-tern-hud.css"

"$PYTHON_BIN" "$ROOT/scripts/merge_settings.py" "$PATCH" "$SETTINGS"

cat <<EOF

Deployment complete.

Next steps:
  1. Restart Tern, or use the command palette:
       Reload settings
       Reload plugins
  2. DeepSeek widget: export DEEPSEEK_API_KEY (or ANTHROPIC_AUTH_TOKEN) in the
     environment Tern starts from, or put it in ~/.zshrc.
  3. Remote Servers: open 远程服务器 to add/import servers. The plugin seeds the
     example root@203.0.113.10 until its inventory is edited.
  4. Run ./scripts/doctor.sh to check plugin, theme, settings and dependency state.
EOF

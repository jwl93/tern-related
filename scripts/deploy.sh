#!/usr/bin/env bash
# Deploy the portable Tern plugins, themes and settings from this repository.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=scripts/lib.sh
source "$ROOT/scripts/lib.sh"

 CONFIG_DIR="$(detect_config_dir)"
 TERN_BIN="$(detect_tern_bin || true)"
 PYTHON_BIN="$(detect_python_bin || true)"
 OMP_BIN="$(detect_omp_bin || true)"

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

case "$(uname -s)" in
	Windows_NT | MINGW* | MSYS* | CYGWIN*) is_windows=1 ;;
	*) is_windows=0 ;;
esac

for plugin_dir in "$ROOT"/plugins/*; do
	[[ -d "$plugin_dir" ]] || continue
	id="$(basename "$plugin_dir")"
	installed_dir="$PLUGIN_DIR/$id"
	was_linked=0
	if [[ -f "$PLUGIN_DIR/$id.path" ]]; then
		echo "Unlinking dev-linked plugin $id"
		"$TERN_BIN" plugin unlink "$id"
		was_linked=1
	fi
	if [[ "$was_linked" == "0" && -d "$installed_dir" ]] && diff -qr "$plugin_dir" "$installed_dir" >/dev/null 2>&1; then
		echo "Plugin $id is up to date"
		continue
	fi
	if [[ "$is_windows" == "1" && -d "$installed_dir" ]]; then
		# A running Tern keeps loaded plugin files open on Windows, so
		# install --force cannot replace them. Unload and remove first.
		removed=0
		for attempt in 1 2 3 4 5; do
			if "$TERN_BIN" plugin remove "$id" >/dev/null 2>&1; then
				removed=1
				break
			fi
			sleep 1
		done
		if [[ "$removed" != "1" ]]; then
			echo "error: failed to unload existing plugin $id" >&2
			exit 1
		fi
	fi
	# Each install reloads the daemon; on Windows the next copy can race a
	# plugin file the reload still has open (os error 32), so retry.
	installed=0
	for attempt in 1 2 3 4 5; do
		if "$TERN_BIN" plugin install "$plugin_dir" --force; then
			installed=1
			break
		fi
		echo "plugin install $id failed (attempt $attempt); retrying…" >&2
		sleep 1
	done
	if [[ "$installed" != "1" ]]; then
		echo "error: failed to install plugin $id" >&2
		exit 1
	fi
	sleep 0.5
done

cp "$ROOT"/themes/*.css "$THEME_DIR/"
echo "Installed themes: dark-tern-hud.css, light-tern-hud.css"

 "$PYTHON_BIN" "$ROOT/scripts/merge_settings.py" "$PATCH" "$SETTINGS"

OMP_PATCH="$ROOT/config/omp.patch"
OMP_TITLE="$ROOT/config/TITLE_SYSTEM.md"
OMP_AGENTS="$ROOT/config/AGENTS.md"
if [[ -n "$OMP_BIN" && -x "$OMP_BIN" ]]; then
	OMP_AGENT_DIR="$("$OMP_BIN" config path 2>/dev/null | tr -d '\r\n' || true)"
	if [[ -z "$OMP_AGENT_DIR" ]]; then
		echo "error: cannot read omp config path (set OMP_BIN=/path/to/omp)." >&2
		exit 1
	fi
	mkdir -p "$OMP_AGENT_DIR"
	omp_changed=0
	while IFS='=' read -r key value || [[ -n "$key" ]]; do
		[[ -z "$key" || "$key" == \#* ]] && continue
		current="$("$OMP_BIN" config get "$key" 2>/dev/null | tr -d '\r\n' || true)"
		if [[ "$current" != "$value" ]]; then
			omp_changed=1
		fi
	done < "$OMP_PATCH"
	if [[ "$omp_changed" == "1" && -f "$OMP_AGENT_DIR/config.yml" ]]; then
		omp_backup="$OMP_AGENT_DIR/config.yml.bak.$(date +%Y%m%d-%H%M%S)"
		cp -p "$OMP_AGENT_DIR/config.yml" "$omp_backup"
		echo "Backed up omp config to $omp_backup"
	fi
	while IFS='=' read -r key value || [[ -n "$key" ]]; do
		[[ -z "$key" || "$key" == \#* ]] && continue
		"$OMP_BIN" config set "$key" "$value" >/dev/null
	done < "$OMP_PATCH"
	echo "Applied omp portable settings: $OMP_AGENT_DIR/config.yml"
	if [[ -f "$OMP_TITLE" ]]; then
		if [[ -f "$OMP_AGENT_DIR/TITLE_SYSTEM.md" ]] && ! cmp -s "$OMP_TITLE" "$OMP_AGENT_DIR/TITLE_SYSTEM.md"; then
			title_backup="$OMP_AGENT_DIR/TITLE_SYSTEM.md.bak.$(date +%Y%m%d-%H%M%S)"
			cp -p "$OMP_AGENT_DIR/TITLE_SYSTEM.md" "$title_backup"
			echo "Backed up omp title prompt to $title_backup"
		fi
		cp "$OMP_TITLE" "$OMP_AGENT_DIR/TITLE_SYSTEM.md"
		echo "Installed omp title prompt: $OMP_AGENT_DIR/TITLE_SYSTEM.md"
	fi
	if [[ -f "$OMP_AGENTS" ]]; then
		if [[ -f "$OMP_AGENT_DIR/AGENTS.md" ]] && ! cmp -s "$OMP_AGENTS" "$OMP_AGENT_DIR/AGENTS.md"; then
			agents_backup="$OMP_AGENT_DIR/AGENTS.md.bak.$(date +%Y%m%d-%H%M%S)"
			cp -p "$OMP_AGENT_DIR/AGENTS.md" "$agents_backup"
			echo "Backed up omp user AGENTS.md to $agents_backup"
		fi
		cp "$OMP_AGENTS" "$OMP_AGENT_DIR/AGENTS.md"
		echo "Installed omp user AGENTS.md: $OMP_AGENT_DIR/AGENTS.md"
	fi
else
	echo "warning: omp not found; skipped omp settings, TITLE_SYSTEM.md and user AGENTS.md (set OMP_BIN=/path/to/omp)." >&2
fi

cat <<EOF

Deployment complete.

Next steps:
  1. Restart Tern, or use the command palette:
       Reload settings
       Reload plugins
  2. DeepSeek widget: export DEEPSEEK_API_KEY (or ANTHROPIC_AUTH_TOKEN) in the
     environment Tern starts from, or put it in ~/.zshrc on macOS/Linux (use
     the Tern environment / user environment variables on Windows).
  3. Remote Servers: open 远程服务器 to add/import servers. The plugin seeds the
     example root@203.0.113.10 until its inventory is edited.
  4. Run ./scripts/doctor.sh to check plugin, theme, omp settings and dependency state.
EOF

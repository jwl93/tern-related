#!/usr/bin/env bash
# Verify that the Tern plugins, themes, settings and dependencies are in place.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=scripts/lib.sh
source "$ROOT/scripts/lib.sh"

FAILS=0
WARNS=0
ok() { printf '✓ %s\n' "$*"; }
warn() { printf '! %s\n' "$*"; WARNS=$((WARNS + 1)); }
fail() { printf '✗ %s\n' "$*"; FAILS=$((FAILS + 1)); }

CONFIG_DIR="$(detect_config_dir || true)"
USER_HOME="$(user_home)"
TERN_BIN="$(detect_tern_bin || true)"
PYTHON_BIN="$(detect_python_bin || true)"
OMP_BIN="$(detect_omp_bin || true)"

if [[ -n "$CONFIG_DIR" ]]; then
	if [[ -d "$CONFIG_DIR" ]]; then
		ok "Tern config: $CONFIG_DIR"
	else
		fail "Tern config directory missing: $CONFIG_DIR (launch Tern once, or set TERN_CONFIG_DIR)"
	fi
else
	fail "Cannot determine Tern config directory"
fi

if [[ -n "$TERN_BIN" && -x "$TERN_BIN" ]]; then
	ok "Tern CLI: $TERN_BIN ($("$TERN_BIN" --version 2>/dev/null | head -n 1))"
else
	fail "Tern CLI not found (install Tern or set TERN_BIN)"
fi

if [[ -n "$PYTHON_BIN" && -x "$PYTHON_BIN" ]]; then
	ok "python3: $PYTHON_BIN ($("$PYTHON_BIN" --version 2>&1 | head -n 1))"
else
	fail "python3 not found (needed by DeepSeek usage widget and settings merge)"
fi

if [[ -n "$OMP_BIN" && -x "$OMP_BIN" ]]; then
	ok "omp: $OMP_BIN ($("$OMP_BIN" --version 2>/dev/null | head -n 1))"
else
	warn "omp not found (needed for the AI panes in Remote Servers)"
fi

OMP_AGENT_DIR=""
if [[ -n "$OMP_BIN" && -x "$OMP_BIN" ]]; then
	OMP_AGENT_DIR="$("$OMP_BIN" config path 2>/dev/null | tr -d '\r\n' || true)"
fi
if [[ -n "$OMP_AGENT_DIR" && -f "$OMP_AGENT_DIR/config.yml" ]]; then
	ok "omp config: $OMP_AGENT_DIR/config.yml"
else
	warn "omp config missing: ${OMP_AGENT_DIR:-$USER_HOME/.omp/agent}/config.yml (configure omp before using AI panes)"
fi

if [[ -n "$OMP_BIN" && -x "$OMP_BIN" && -n "$OMP_AGENT_DIR" ]]; then
	if [[ -f "$ROOT/config/omp.patch" ]]; then
		omp_settings_ok=1
		while IFS='=' read -r key value || [[ -n "$key" ]]; do
			[[ -z "$key" || "$key" == \#* ]] && continue
			current="$("$OMP_BIN" config get "$key" 2>/dev/null | tr -d '\r\n' || true)"
			if [[ "$current" != "$value" ]]; then
				fail "omp setting $key is '$current' (expected '$value', run deploy.sh)"
				omp_settings_ok=0
			fi
		done < "$ROOT/config/omp.patch"
		if [[ "$omp_settings_ok" == "1" ]]; then
			ok "omp settings: portable settings match (config/omp.patch)"
		fi
	fi
	if [[ -f "$ROOT/config/TITLE_SYSTEM.md" ]]; then
		if [[ ! -f "$OMP_AGENT_DIR/TITLE_SYSTEM.md" ]]; then
			fail "omp title prompt missing: $OMP_AGENT_DIR/TITLE_SYSTEM.md (run deploy.sh)"
		elif ! cmp -s "$ROOT/config/TITLE_SYSTEM.md" "$OMP_AGENT_DIR/TITLE_SYSTEM.md"; then
			fail "omp title prompt differs: $OMP_AGENT_DIR/TITLE_SYSTEM.md (run deploy.sh)"
		else
			ok "omp title prompt: Chinese title rules match"
		fi
	fi
	if [[ -f "$ROOT/config/AGENTS.md" ]]; then
		if [[ ! -f "$OMP_AGENT_DIR/AGENTS.md" ]]; then
			fail "omp user AGENTS.md missing: $OMP_AGENT_DIR/AGENTS.md (run deploy.sh)"
		elif ! cmp -s "$ROOT/config/AGENTS.md" "$OMP_AGENT_DIR/AGENTS.md"; then
			fail "omp user AGENTS.md differs: $OMP_AGENT_DIR/AGENTS.md (run deploy.sh)"
		else
			ok "omp user AGENTS.md: Chinese thinking rules match"
		fi
	fi
fi

if command -v ssh >/dev/null 2>&1; then
	ok "ssh: $(command -v ssh)"
else
	fail "ssh not found (needed by Remote Servers)"
fi

if [[ -n "$TERN_BIN" && -x "$TERN_BIN" ]]; then
	list_json="$("$TERN_BIN" plugin list --json 2>/dev/null || true)"
	if [[ -z "$list_json" ]]; then
		fail "Cannot read plugin list from Tern"
	else
		for plugin_dir in "$ROOT"/plugins/*; do
			[[ -d "$plugin_dir" ]] || continue
			id="$(basename "$plugin_dir")"
			expected_version="$(sed -n 's/^version = "\(.*\)"/\1/p' "$plugin_dir/plugin.toml" | head -n 1 | tr -d '\r')"
			info="$(printf '%s' "$list_json" | "$PYTHON_BIN" -c '
import json, sys
want = sys.argv[1]
try:
    data = json.load(sys.stdin)
except Exception:
    print("|")
    raise SystemExit(0)
for plugin in data.get("plugins", []):
    if plugin.get("id") == want:
        print(str(plugin.get("status") or "") + "|" + str(plugin.get("version") or ""))
        break
else:
    print("|")
' "$id" | tr -d '\r')"
			status="${info%%|*}"
			installed_version="${info##*|}"
			if [[ -z "$status" ]]; then
				fail "plugin $id: not installed"
			elif [[ "$status" != "ready" ]]; then
				fail "plugin $id: status is '$status' (expected ready)"
			elif [[ -n "$expected_version" && "$installed_version" != "$expected_version" ]]; then
				fail "plugin $id: installed $installed_version, repo has $expected_version (run deploy.sh)"
			else
				ok "plugin $id: ${installed_version:-?} $status"
			fi
		done
	fi
fi

if [[ -n "$CONFIG_DIR" ]]; then
	for theme in dark-tern-hud.css light-tern-hud.css; do
		target="$CONFIG_DIR/themes/$theme"
		if [[ ! -f "$target" ]]; then
			fail "theme missing: $target"
		elif ! cmp -s "$ROOT/themes/$theme" "$target"; then
			fail "theme differs from repo: $target (run deploy.sh)"
		else
			ok "theme: $theme"
		fi
	done

	settings="$CONFIG_DIR/settings.json"
	if [[ ! -f "$settings" ]]; then
		fail "settings missing: $settings (run deploy.sh)"
	elif [[ -n "$PYTHON_BIN" ]]; then
		if "$PYTHON_BIN" "$ROOT/scripts/merge_settings.py" "$ROOT/config/settings.patch.json" "$settings" --check >/dev/null 2>&1; then
			ok "settings: portable settings match"
		else
			fail "settings differ from config/settings.patch.json (run deploy.sh)"
		fi
	fi
fi

if [[ -n "${DEEPSEEK_API_KEY:-}" || -n "${ANTHROPIC_AUTH_TOKEN:-}" ]]; then
	ok "DeepSeek API key: present in environment"
elif [[ -f "$USER_HOME/.zshrc" ]] && grep -Eq '^[[:space:]]*(export[[:space:]]+)?(DEEPSEEK_API_KEY|ANTHROPIC_AUTH_TOKEN)[[:space:]]*=' "$USER_HOME/.zshrc"; then
	ok "DeepSeek API key: present in ~/.zshrc"
else
	warn "DeepSeek API key not found (set DEEPSEEK_API_KEY/ANTHROPIC_AUTH_TOKEN in Tern's environment, or ~/.zshrc on macOS/Linux)"
fi

echo
if [[ "$FAILS" -gt 0 ]]; then
	printf 'doctor: %d failed, %d warning(s)\n' "$FAILS" "$WARNS"
	exit 1
fi
printf 'doctor: OK, %d warning(s)\n' "$WARNS"

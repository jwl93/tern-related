# Shared helpers for the Tern environment scripts. Source this file.

detect_config_dir() {
	if [[ -n "${TERN_CONFIG_DIR:-}" ]]; then
		printf '%s\n' "$TERN_CONFIG_DIR"
		return
	fi
	case "$(uname -s)" in
		Darwin)
			printf '%s\n' "$HOME/Library/Application Support/Tern"
			;;
		Linux)
			printf '%s\n' "${XDG_CONFIG_HOME:-$HOME/.config}/tern"
			;;
		Windows_NT | MINGW* | MSYS* | CYGWIN*)
			if [[ -n "${APPDATA:-}" ]]; then
				printf '%s\n' "$APPDATA/Tern"
				return
			fi
			echo "Unsupported platform: $(uname -s). Set TERN_CONFIG_DIR to Tern's config directory." >&2
			return 1
			;;
		*)
			echo "Unsupported platform: $(uname -s). Set TERN_CONFIG_DIR to Tern's config directory." >&2
			return 1
			;;
	esac
}

detect_tern_bin() {
	if [[ -n "${TERN_BIN:-}" ]]; then
		printf '%s\n' "$TERN_BIN"
		return
	fi
	if command -v tern >/dev/null 2>&1; then
		command -v tern
		return
	fi
	for candidate in \
		"/Applications/Tern.app/Contents/MacOS/tern" \
		"$HOME/Applications/Tern.app/Contents/MacOS/tern"; do
		if [[ -x "$candidate" ]]; then
			printf '%s\n' "$candidate"
			return
		fi
	done
	return 1
}

# HOME is not always exported (e.g. Windows Git Bash); fall back to USERPROFILE.
user_home() {
	if [[ -n "${HOME:-}" ]]; then
		printf '%s\n' "$HOME"
		return
	fi
	if [[ -n "${USERPROFILE:-}" ]]; then
		printf '%s\n' "$USERPROFILE"
		return
	fi
	printf '%s\n' ~
}

detect_python_bin() {
	if [[ -n "${PYTHON_BIN:-}" ]]; then
		printf '%s\n' "$PYTHON_BIN"
		return
	fi
	command -v python3 || return 1
}

detect_omp_bin() {
	if [[ -n "${OMP_BIN:-}" ]]; then
		printf '%s\n' "$OMP_BIN"
		return
	fi
	if command -v omp >/dev/null 2>&1; then
		command -v omp
		return
	fi
	local config_dir
	config_dir="$(detect_config_dir 2>/dev/null || true)"
	for candidate in \
		"$config_dir/omp/bin/omp" \
		"${LOCALAPPDATA:-}/Tern/omp/bin/omp" \
		"$(user_home)/Library/Application Support/Tern/omp/bin/omp" \
		"${XDG_CONFIG_HOME:-$(user_home)/.config}/tern/omp/bin/omp"; do
		if [[ -n "$candidate" && -x "$candidate" ]]; then
			printf '%s\n' "$candidate"
			return
		fi
	done
	return 1
}

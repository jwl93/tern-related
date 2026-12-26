#!/usr/bin/env bash
set -euo pipefail

url="${1:?url required}"
dest="${2:?dest required}"
tmp="$(mktemp "${TMPDIR:-/tmp}/skill-market-XXXXXX.zip")"
cleanup() { rm -f "$tmp"; }
trap cleanup EXIT

mkdir -p "$(dirname "$dest")"
curl -fsSL --noproxy '*' --connect-timeout 15 --max-time 120 "$url" -o "$tmp"

validate_entries() {
  local name
  while IFS= read -r name; do
    [[ -z "$name" ]] && continue
    case "$name" in
      /*|../*|*/../*|*/..|..) echo "unsafe archive path: $name" >&2; return 1 ;;
    esac
  done
}

rm -rf "$dest"
mkdir -p "$dest"

if command -v unzip >/dev/null 2>&1; then
  validate_entries < <(unzip -Z1 "$tmp")
  unzip -q -o "$tmp" -d "$dest"
elif command -v tar >/dev/null 2>&1; then
  validate_entries < <(tar -tf "$tmp")
  tar -xf "$tmp" -C "$dest"
else
  echo "neither unzip nor tar is available" >&2
  exit 1
fi

if [[ ! -f "$dest/SKILL.md" ]]; then
  rm -rf "$dest"
  echo "archive does not contain SKILL.md" >&2
  exit 1
fi

echo "installed $dest"

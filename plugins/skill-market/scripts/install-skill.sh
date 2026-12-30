#!/usr/bin/env bash
set -euo pipefail

dest_root="${1:?dest root required}"
shift
if [[ $# -eq 0 ]]; then
  echo "no packages given" >&2
  exit 1
fi

mkdir -p "$dest_root"

list_zip() {
  local file="$1"
  if command -v unzip >/dev/null 2>&1; then
    unzip -Z1 "$file"
  elif command -v python3 >/dev/null 2>&1; then
    python3 -c 'import sys, zipfile
for n in zipfile.ZipFile(sys.argv[1]).namelist():
    print(n)' "$file"
  else
    echo "neither unzip nor python3 is available" >&2
    return 1
  fi
}

extract_zip() {
  local file="$1" dest="$2"
  if command -v unzip >/dev/null 2>&1; then
    unzip -q -o "$file" -d "$dest"
  else
    python3 -m zipfile -e "$file" "$dest"
  fi
}

validate_entries() {
  local file="$1" name
  while IFS= read -r name; do
    [[ -z "$name" ]] && continue
    case "$name" in
      /*|../*|*/../*|*/..|..) echo "unsafe archive path: $name" >&2; return 1 ;;
    esac
  done < <(list_zip "$file")
}

for pkg in "$@"; do
  IFS='|' read -r -a parts <<< "$pkg"
  id="${parts[0]:-}"
  if [[ -z "$id" || "$id" == */* || "$id" == *..* ]]; then
    echo "invalid skill id: $id" >&2
    exit 1
  fi
  if [[ ${#parts[@]} -lt 2 ]]; then
    echo "no URLs for $id" >&2
    exit 1
  fi
  urls=("${parts[@]:1}")
  dest="$dest_root/$id"
  tmp="$(mktemp "${TMPDIR:-/tmp}/skill-market-XXXXXX.zip")"
  downloaded=0
  for url in "${urls[@]}"; do
    echo "downloading $id"
    if curl -fsSL --noproxy '*' --connect-timeout 15 --max-time 180 "$url" -o "$tmp"; then
      downloaded=1
      break
    fi
  done
  if [[ $downloaded -ne 1 ]]; then
    rm -f "$tmp"
    echo "download failed: $id" >&2
    exit 1
  fi
  validate_entries "$tmp" || { rm -f "$tmp"; exit 1; }
  rm -rf "$dest"
  mkdir -p "$dest"
  extract_zip "$tmp" "$dest"
  rm -f "$tmp"
  if [[ ! -f "$dest/SKILL.md" ]]; then
    rm -rf "$dest"
    echo "archive does not contain SKILL.md: $id" >&2
    exit 1
  fi
  echo "installed $id"
done

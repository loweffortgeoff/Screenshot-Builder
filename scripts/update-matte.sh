#!/bin/zsh
set -euo pipefail

# Download the latest (or specified) Matte GitHub Release and install it to /Applications/Matte.app.
# Usage: ./scripts/update-matte.sh [tag]

repo="${MATTE_REPO:-loweffortgeoff/Screenshot-Builder}"

if ! command -v gh >/dev/null 2>&1; then
  print -u2 "Error: GitHub CLI (gh) is required. Install with: brew install gh"
  exit 1
fi

if ! gh auth status >/dev/null 2>&1; then
  print -u2 "Error: gh is not authenticated. Run: gh auth login"
  exit 1
fi

if pgrep -lf 'Matte\.app/Contents/MacOS/ScreenshotBuilder' 2>/dev/null | grep -vq -- '--mcp'; then
  print -u2 "Error: Matte is currently open. Quit Matte before updating."
  exit 1
fi

tmp_dir="$(mktemp -d)"
trap 'rm -rf "$tmp_dir"' EXIT

if (( $# >= 1 )); then
  print "Downloading Matte $1 from $repo..."
  gh release download "$1" --repo "$repo" --pattern 'Matte-*.zip' --dir "$tmp_dir"
else
  print "Downloading latest Matte release from $repo..."
  gh release download --repo "$repo" --pattern 'Matte-*.zip' --dir "$tmp_dir"
fi

zips=("$tmp_dir"/Matte-*.zip(N))
if (( ${#zips} == 0 )); then
  print -u2 "Error: no Matte-*.zip asset found in that release."
  exit 1
fi

ditto -x -k "${zips[1]}" "$tmp_dir/unpacked"
if [[ ! -d "$tmp_dir/unpacked/Matte.app" ]]; then
  print -u2 "Error: Matte.app not found inside ${zips[1]:t}."
  exit 1
fi

xattr -dr com.apple.quarantine "$tmp_dir/unpacked/Matte.app" 2>/dev/null || true

# Swap the bundle so any running --mcp process keeps its open inode until restart.
if [[ -d /Applications/Matte.app ]]; then
  mv /Applications/Matte.app "$tmp_dir/Matte.old.app"
fi
mv "$tmp_dir/unpacked/Matte.app" /Applications/Matte.app

installed_version="$(defaults read /Applications/Matte.app/Contents/Info.plist CFBundleShortVersionString 2>/dev/null || print unknown)"
installed_build="$(defaults read /Applications/Matte.app/Contents/Info.plist CFBundleVersion 2>/dev/null || print unknown)"
print "Updated /Applications/Matte.app to $installed_version (build $installed_build)."

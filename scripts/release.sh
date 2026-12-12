#!/bin/zsh
set -euo pipefail

# Build Matte (release), publish a GitHub Release zip, and install locally to /Applications/Matte.app.
# Usage: ./scripts/release.sh [version]
# Example: ./scripts/release.sh 2026.12.12

cd "${0:A:h}/.."

if ! command -v gh >/dev/null 2>&1; then
  print -u2 "Error: GitHub CLI (gh) is required. Install with: brew install gh"
  exit 1
fi

if ! gh auth status >/dev/null 2>&1; then
  print -u2 "Error: gh is not authenticated. Run: gh auth login"
  exit 1
fi

branch="$(git branch --show-current)"
if [[ "$branch" != "main" ]]; then
  print -u2 "Error: release from main (current branch: $branch)."
  exit 1
fi

if [[ -n "$(git status --porcelain)" ]]; then
  print -u2 "Error: working tree has uncommitted changes. Commit or stash them first."
  exit 1
fi

git fetch origin main --tags --quiet

if [[ "$(git rev-parse HEAD)" != "$(git rev-parse origin/main)" ]]; then
  print -u2 "Error: local main is out of sync with origin/main. Pull or push main first."
  exit 1
fi

if pgrep -lf 'Matte\.app/Contents/MacOS/ScreenshotBuilder' 2>/dev/null | grep -vq -- '--mcp'; then
  print -u2 "Error: Matte is currently open. Quit Matte before releasing."
  exit 1
fi

if (( $# >= 1 )); then
  version="${1#v}"
else
  base_version="$(date +%Y.%m.%d)"
  version="$base_version"
  suffix=2
  while git rev-parse "v$version" >/dev/null 2>&1; do
    version="${base_version}.${suffix}"
    (( suffix++ ))
  done
fi

tag="v$version"
if git rev-parse "$tag" >/dev/null 2>&1; then
  print -u2 "Error: tag $tag already exists."
  exit 1
fi

build_number="$(git rev-list --count HEAD)"
print "Building Matte $version (build $build_number)..."
SB_CONFIG=release SB_VERSION="$version" SB_BUILD="$build_number" ./scripts/build-app.sh

zip_path="$PWD/build/Matte-${version}.zip"
rm -f "$zip_path"
ditto -c -k --sequesterRsrc --keepParent "$PWD/build/Matte.app" "$zip_path"

print "Publishing GitHub Release $tag..."
gh release create "$tag" "$zip_path" \
  --target main \
  --title "Matte $version" \
  --generate-notes

rm -f "$zip_path"

# Install into /Applications/Matte.app by swapping the bundle so any running --mcp process is not crashed.
stage_dir="$(mktemp -d)"
trap 'rm -rf "$stage_dir"' EXIT
ditto "$PWD/build/Matte.app" "$stage_dir/Matte.app"
if [[ -d /Applications/Matte.app ]]; then
  mv /Applications/Matte.app "$stage_dir/Matte.old.app"
fi
mv "$stage_dir/Matte.app" /Applications/Matte.app

print "Installed /Applications/Matte.app ($version, build $build_number)."
print "On your other Mac, run: ./scripts/update-matte.sh"

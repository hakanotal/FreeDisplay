#!/bin/bash
# Build the DMG and publish it as a GitHub Release.
#
#   ./scripts/release.sh            # version from project.yml (MARKETING_VERSION), tag v<version>
#   ./scripts/release.sh 2.1        # explicit version
#
# Requires the GitHub CLI (`gh auth login`) and the commit you want to release pushed.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

PROJECT_VERSION="$(sed -n 's/^ *MARKETING_VERSION: *"\{0,1\}\([^"]*\)"\{0,1\}$/\1/p' project.yml)"
VERSION="${1:-$PROJECT_VERSION}"
VERSION="${VERSION#v}"
if [ "$VERSION" != "$PROJECT_VERSION" ]; then
  echo "ERROR: Requested version ($VERSION) does not match MARKETING_VERSION in project.yml ($PROJECT_VERSION)."
  exit 1
fi
TAG="v${VERSION}"
DMG="build/FreeDisplay-${VERSION}.dmg"

# Installed copies only accept updates signed with FreeDisplay's certificate.
source "$ROOT/scripts/signing.sh"
fd_has_signing_identity || { echo "ERROR: no \"$FD_SIGN_IDENTITY\" on this Mac. Run scripts/setup-signing.sh (--import the backup)."; exit 1; }

echo "=== Building release ${TAG} ==="
./scripts/build-dmg.sh

# Check the app in the zip, the way the in-app updater sees it.
ZIP="build/FreeDisplay-${VERSION}.zip"
UNPACKED="$(mktemp -d)"
ditto -x -k "$ZIP" "$UNPACKED"
fd_require_release_signature "$UNPACKED/FreeDisplay.app" || { rm -rf "$UNPACKED"; exit 1; }
rm -rf "$UNPACKED"

# Release notes: the "## v<version>" section of CHANGELOG.md (up to the next "## " heading)
NOTES="$(mktemp)"
awk -v ver="## v${VERSION}" '
  index($0, ver) == 1 { found = 1; next }
  found && /^## / { exit }
  found { print }
' CHANGELOG.md > "$NOTES"
if [ ! -s "$NOTES" ]; then
  echo "No '## v${VERSION}' section in CHANGELOG.md; using generated notes"
  NOTES_ARGS=(--generate-notes)
else
  NOTES_ARGS=(--notes-file "$NOTES")
fi

echo "=== Creating GitHub Release ${TAG} ==="
gh release create "$TAG" \
  --title "FreeDisplay ${TAG}" \
  "${NOTES_ARGS[@]}" \
  "$DMG" "$DMG.sha256" "$ZIP" "$ZIP.sha256"

rm -f "$NOTES"
echo "=== Release ${TAG} published ==="

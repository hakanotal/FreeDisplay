# Code-signing helpers shared by the build scripts. Source it: `source scripts/signing.sh`.
#
# Builds are signed with FreeDisplay's self-signed certificate when this Mac has it (create it
# once with scripts/setup-signing.sh). The certificate keeps the app's designated requirement
# the same in every build, so:
# - macOS keeps the Device Control / Accessibility permission after an update (an ad-hoc
#   signature changes with every build, and macOS then asks for the permission again);
# - the in-app updater only installs an update signed with the same certificate.
# Without the certificate, builds are signed ad hoc (fine for local development, not for
# releases).

FD_SIGN_IDENTITY="FreeDisplay Code Signing"
FD_SIGN_KEYCHAIN="$HOME/Library/Keychains/freedisplay-signing.keychain-db"
# The signing keychain's (generated) password is kept in the login keychain under this name.
FD_SIGN_PASSWORD_SERVICE="FreeDisplay code signing keychain"

fd_has_signing_identity() {
  [ -f "$FD_SIGN_KEYCHAIN" ] && security find-generic-password -s "$FD_SIGN_PASSWORD_SERVICE" >/dev/null 2>&1
}

fd_unlock_signing_keychain() {
  local password
  password="$(security find-generic-password -s "$FD_SIGN_PASSWORD_SERVICE" -w 2>/dev/null)" || return 1
  security unlock-keychain -p "$password" "$FD_SIGN_KEYCHAIN"
}

# SHA-1 of the signing certificate (what a designated requirement's `certificate leaf` names).
fd_signing_identity_hash() {
  security find-identity -p codesigning "$FD_SIGN_KEYCHAIN" 2>/dev/null \
    | awk -v name="\"$FD_SIGN_IDENTITY\"" 'index($0, name) { print $2; exit }'
}

# fd_sign_app <app bundle> <entitlements file>
fd_sign_app() {
  local app="$1" entitlements="$2"
  xattr -cr "$app"
  if fd_has_signing_identity && fd_unlock_signing_keychain; then
    echo "==> Signing with \"$FD_SIGN_IDENTITY\""
    codesign --force --sign "$FD_SIGN_IDENTITY" --keychain "$FD_SIGN_KEYCHAIN" \
      --entitlements "$entitlements" "$app"
  else
    echo "==> Signing ad hoc (no \"$FD_SIGN_IDENTITY\" on this Mac; see scripts/setup-signing.sh)"
    codesign --force --sign - --entitlements "$entitlements" "$app"
  fi
  codesign --verify --strict "$app"
}

# Fails unless <app bundle> is signed with FreeDisplay's certificate AND matches the certificate
# hash compiled into UpdateService.swift. Releases must match: older copies reject anything else.
fd_require_release_signature() {
  local app="$1" hash pinned script_dir update_service
  hash="$(fd_signing_identity_hash)"
  script_dir="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
  update_service="$script_dir/../FreeDisplay/Services/UpdateService.swift"
  if [ -f "$update_service" ]; then
    pinned="$(sed -n 's/.*certificate leaf = H"\([0-9a-fA-F]\{40\}\)".*/\1/p' "$update_service" | head -n 1)"
  fi
  if [ -z "$hash" ] || ! codesign -d -r- "$app" 2>&1 | grep -qi "certificate leaf = H\"$hash\""; then
    echo "ERROR: $app is not signed with \"$FD_SIGN_IDENTITY\". Run scripts/setup-signing.sh (or restore the backup with --import) first."
    return 1
  fi
  if [ -n "${pinned:-}" ] && ! codesign -d -r- "$app" 2>&1 | grep -qi "certificate leaf = H\"$pinned\""; then
    echo "ERROR: $app certificate ($hash) does not match UpdateService.swift pinned hash ($pinned)."
    return 1
  fi
}

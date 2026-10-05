#!/usr/bin/env bash
# One-time, run by hand: moves Pane's release keys (the Developer ID certificate and
# the Sparkle EdDSA key) out of the login keychain into a keychain of their own, which
# stays locked except while scripts/release.sh runs. Anything running as you can use
# what's in the login keychain; this way nothing can sign a fake Pane or a fake update
# without the release keychain's password.
#
#   scripts/setup-release-keychain.sh /Volumes/<USB drive>/pane-eddsa-key.txt
#
# First it saves a backup of the EdDSA key to that file: keep it offline (a USB drive
# in a drawer, or your password manager), since without the key no copy of Pane can
# ever be updated again. macOS asks to allow access to each key along the way.
# Nothing is removed from the login keychain until its copy is checked.
set -euo pipefail
cd "$(dirname "$0")/.."

fail() { echo "$*" >&2; exit 1; }

BACKUP="${1:-}"
[ -n "$BACKUP" ] || fail "Usage: scripts/setup-release-keychain.sh <backup file for the EdDSA key, e.g. on a USB drive>"
[ ! -e "$BACKUP" ] || fail "$BACKUP already exists."

KEYCHAIN="$HOME/Library/Keychains/pane-release.keychain-db"
LOGIN="$HOME/Library/Keychains/login.keychain-db"
SPARKLE_BIN="$PWD/.build/artifacts/sparkle/Sparkle/bin"
SERVICE="https://sparkle-project.org"
PINNED_KEY="$(cat scripts/sparkle-public-key.txt)"
[ -x "$SPARKLE_BIN/generate_keys" ] || fail "Build once first (make app) so Sparkle's tools are there."
[ ! -e "$KEYCHAIN" ] || fail "$KEYCHAIN already exists."

DEVELOPER_ID="$(security find-identity -v -p codesigning "$LOGIN" | awk '/Developer ID Application/ { print $2; exit }')"
[ -n "$DEVELOPER_ID" ] || fail "No Developer ID Application certificate in the login keychain."
[ "$("$SPARKLE_BIN/generate_keys" --account Pane -p)" = "$PINNED_KEY" ] ||
  fail "The EdDSA key in the login keychain isn't scripts/sparkle-public-key.txt."

echo "==> Backing up the EdDSA key to $BACKUP"
"$SPARKLE_BIN/generate_keys" --account Pane -x "$BACKUP"
chmod 600 "$BACKUP"

echo
echo "Choose a password for the release keychain (not your login password)."
read -r -s -p "Password: " PASSWORD; echo
read -r -s -p "Again: " AGAIN; echo
[ -n "$PASSWORD" ] && [ "$PASSWORD" = "$AGAIN" ] || fail "The passwords didn't match."

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

echo "==> Making $KEYCHAIN"
security create-keychain -p "$PASSWORD" "$KEYCHAIN"
# Locks itself after 5 minutes and when the Mac sleeps.
security set-keychain-settings -l -u -t 300 "$KEYCHAIN"
security unlock-keychain -p "$PASSWORD" "$KEYCHAIN"

echo "==> Copying the Developer ID certificate"
EXPORT_PASSWORD="$(uuidgen)"
security export -k "$LOGIN" -t identities -f pkcs12 -P "$EXPORT_PASSWORD" -o "$TMP/identities.p12"
security import "$TMP/identities.p12" -k "$KEYCHAIN" -P "$EXPORT_PASSWORD" -T /usr/bin/codesign >/dev/null
# Lets codesign use it without asking, once the keychain is unlocked.
security set-key-partition-list -S apple-tool:,apple: -s -k "$PASSWORD" "$KEYCHAIN" >/dev/null
security find-identity -v -p codesigning "$KEYCHAIN" | grep -q "$DEVELOPER_ID" ||
  fail "The Developer ID didn't copy; nothing was removed. Delete $KEYCHAIN and try again."

echo "==> Copying the EdDSA key"
KEY="$(security find-generic-password -a Pane -s "$SERVICE" -w "$LOGIN")"
security add-generic-password -a Pane -s "$SERVICE" -l "Private key for signing Sparkle updates" \
  -T "$SPARKLE_BIN/sign_update" -T "$SPARKLE_BIN/generate_keys" -w "$KEY" "$KEYCHAIN"
[ "$(security find-generic-password -a Pane -s "$SERVICE" -w "$KEYCHAIN")" = "$KEY" ] ||
  fail "The EdDSA key didn't copy; nothing was removed. Delete $KEYCHAIN and try again."
KEY=""

echo "==> Removing both from the login keychain"
security delete-identity -Z "$DEVELOPER_ID" "$LOGIN" >/dev/null
security delete-generic-password -a Pane -s "$SERVICE" "$LOGIN" >/dev/null

# Check it the way release.sh will use it: in the search list while unlocked.
SEARCH_LIST=()
while read -r ITEM; do SEARCH_LIST+=("$ITEM"); done < <(security list-keychains -d user | sed 's/^ *"//; s/"$//')
security list-keychains -d user -s "${SEARCH_LIST[@]}" "$KEYCHAIN"
FOUND_KEY="$("$SPARKLE_BIN/generate_keys" --account Pane -p || true)"
FOUND_ID="$(security find-identity -v -p codesigning | grep -c "$DEVELOPER_ID" || true)"
security list-keychains -d user -s "${SEARCH_LIST[@]}"
security lock-keychain "$KEYCHAIN"
[ "$FOUND_KEY" = "$PINNED_KEY" ] && [ "$FOUND_ID" -ge 1 ] ||
  fail "Moved, but the check failed: the keys are in $KEYCHAIN; the backup is $BACKUP."

echo
echo "Done. The release keys are in $KEYCHAIN, locked; scripts/release.sh asks for its"
echo "password. Move $BACKUP somewhere offline now."

#!/bin/bash
# Copies the Sparkle signing key from the login Keychain to the SPARKLE_ED_PRIVATE_KEY secret in
# the `publish` environment. Run it yourself: macOS asks before the key tool may read the key.
#
# Cut and Run shares its update key with Frame Job and Doctored. This never creates a key, and it
# stops when the Keychain holds a different one, because installed copies would reject every update.
# The private key goes only through a file in a private temporary folder, which is always removed.
set -euo pipefail

REPO="kpgalligan/cutandrun"
SECRET="SPARKLE_ED_PRIVATE_KEY"
PUBLIC_KEY="v0qZeH0YUq+E1zznO2RjbaKZcIMuKSWM1hfEAuz7otI="
SPARKLE_VERSION="2.10.1"
# The checksum in Sparkle's Package.swift at that tag.
SPARKLE_SHA256="4c2e48a3e50ebcc2c88a58a4c7264a1a99c3c31857ce754357afb9cdb323022a"
SPARKLE_URL="https://github.com/sparkle-project/Sparkle/releases/download/$SPARKLE_VERSION/Sparkle-for-Swift-Package-Manager.zip"

fail() { echo "error: $1" >&2; exit 1; }

command -v gh > /dev/null || fail "the GitHub command line tool (gh) is not installed"
gh secret list --env publish --repo "$REPO" > /dev/null || fail "cannot read the publish environment of $REPO"

umask 077
DIR="$(mktemp -d)"
trap 'rm -rf "$DIR"' EXIT
trap 'exit 1' HUP INT TERM

# GENERATE_KEYS can name a copy of the tool that is already on this Mac.
GENERATE_KEYS="${GENERATE_KEYS:-}"
if [ -z "$GENERATE_KEYS" ]; then
  echo "Downloading Sparkle $SPARKLE_VERSION..."
  curl -fsSL "$SPARKLE_URL" -o "$DIR/sparkle.zip"
  echo "$SPARKLE_SHA256  $DIR/sparkle.zip" | shasum -a 256 --check --status || fail "the Sparkle download does not match its checksum"
  unzip -q "$DIR/sparkle.zip" bin/generate_keys -d "$DIR"
  GENERATE_KEYS="$DIR/bin/generate_keys"
fi

echo "Checking the key in the login Keychain. macOS may ask you to allow it."
FOUND="$("$GENERATE_KEYS" -p)" || fail "no Sparkle key could be read from the login Keychain"
[ "$FOUND" = "$PUBLIC_KEY" ] || fail "the Keychain holds a different Sparkle key (public key $FOUND)"

"$GENERATE_KEYS" -x "$DIR/key" > /dev/null || fail "the key could not be exported"
[ -s "$DIR/key" ] || fail "the exported key is empty"
gh secret set "$SECRET" --env publish --repo "$REPO" < "$DIR/key"

NAMES="$(gh secret list --env publish --repo "$REPO")"
grep -q "^$SECRET" <<< "$NAMES" || fail "$SECRET is not listed after saving it"
echo "Done. $SECRET is in the publish environment of $REPO."

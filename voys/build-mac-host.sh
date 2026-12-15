#!/bin/bash
# Add these manifests to the signed installer, outside the app sandbox.
set -eu
out=${1:?Output package path required}
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
for vendor in Google/Chrome Microsoft/Edge; do
    dest="$stage/Library/$vendor/NativeMessagingHosts"
    mkdir -p "$dest"
    cat > "$dest/ai.thoughtvault.voys.json" <<JSON
{
  "name": "ai.thoughtvault.voys",
  "description": "ThoughtVault",
  "path": "/Applications/ThoughtVault.app/Contents/MacOS/ThoughtVault",
  "type": "stdio",
  "allowed_origins": ["chrome-extension://cmoomemicldofnahdgakaegfldgapiik/"]
}
JSON
done
pkgbuild --root "$stage" --identifier ai.thoughtvault.voys --version 1 "$out"

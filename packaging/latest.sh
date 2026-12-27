#!/usr/bin/env bash
# Writes latest.json, which tells installed copies about a release.
# Usage: UPDATE_KEY="$(cat key.pem)" latest.sh VERSION SETUP_EXE > latest.json
set -euo pipefail

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

sha256="$(sha256sum < "$2" | cut -d ' ' -f 1)"
printf '{"version":"%s","sha256":"%s"}' "$1" "$sha256" > "$work/signed"
(umask 077 && printf '%s\n' "$UPDATE_KEY" > "$work/key.pem")
openssl pkeyutl -sign -rawin -inkey "$work/key.pem" -in "$work/signed" -out "$work/signature"

# A signature the installed updaters would refuse must not be published.
openssl base64 -d -A -in "$(dirname "$0")/update-key.pub" -out "$work/public.der"
openssl pkeyutl -verify -rawin -pubin -keyform DER -inkey "$work/public.der" -in "$work/signed" -sigfile "$work/signature" >&2

jq -n --rawfile signed "$work/signed" --arg signature "$(openssl base64 -A -in "$work/signature")" \
  '{$signed, $signature}'

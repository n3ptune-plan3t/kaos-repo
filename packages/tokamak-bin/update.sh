#!/usr/bin/env bash
# Point PKGBUILD at the newest upstream Tokamak image
set -euo pipefail
cd "$(dirname "$0")"

read -r sum raw < <(curl -fsSL https://download.tokam.ac/updates/v1/stable/tokamak.sha256)
raw=${raw#\*}
[[ $sum =~ ^[0-9a-f]{64}$ && $raw =~ ^[A-Za-z0-9._/+-]+\.raw$ && $raw != *..* ]] ||
  { echo "unexpected manifest: $sum $raw" >&2; exit 1; }
grep -q "$sum" PKGBUILD && { echo "already up to date"; exit 0; }
ver=$(curl -fsSL https://nicco.love/tokamak/download.json |
  python3 -c 'import json,sys; print(json.load(sys.stdin)["version"])')
[[ $ver =~ ^[0-9]+$ ]] || { echo "unexpected version: $ver" >&2; exit 1; }

sed -i -e "s|^pkgver=.*|pkgver=$ver|" -e "s|^pkgrel=.*|pkgrel=1|" \
  -e "s|^_raw=.*|_raw='$raw'|" \
  -e "s|^sha256sums=('[^']*'|sha256sums=('$sum'|" PKGBUILD
echo "PKGBUILD -> $ver ($raw)"

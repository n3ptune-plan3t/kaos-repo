#!/usr/bin/env bash
# Runs ONCE, after all build jobs, inside the KaOS builder container (from the
# repo checkout, by build-repo.yml via `docker run`).
#
# Inputs:
#   out/*.pkg.tar.*                 packages built in this run
#   existing/assets.txt             names already on the release
#   existing/<repo>.db.tar.gz       the currently published db (if any)
# Outputs, in out/: updated <repo>.db / .files, and stale.txt (assets to delete)
set -euo pipefail

REPO_NAME="${REPO_NAME:?REPO_NAME is required}"
OUT="$PWD/out"; EXISTING="$PWD/existing"; PUBLISHED="$EXISTING/assets.txt"
mkdir -p "$OUT" "$EXISTING"; touch "$PUBLISHED"; cd "$OUT"
: > stale.txt

pkgname_of() {  # foo-1.2-1-x86_64.pkg.tar.zst -> foo
  sed -E 's/-[^-]+-[^-]+-[^-]+\.pkg\.tar\..*$//' <<<"$1"
}
is_pkgfile() { [[ "$1" == *.pkg.tar.* && "$1" != *.sig ]]; }

mapfile -t new < <(ls -1 ./*.pkg.tar.* 2>/dev/null | grep -v '\.sig$' | xargs -r -n1 basename)
(( ${#new[@]} )) || { echo "nothing new to publish"; exit 0; }

for f in "${new[@]}"; do
  name="$(pkgname_of "$f")"
  # older versions of this package already on the release become stale
  while read -r a; do
    if [[ -n "$a" && "$a" != "$f" ]] && is_pkgfile "$a" && [[ "$(pkgname_of "$a")" == "$name" ]]; then
      echo "$a" >> stale.txt
    fi
  done < "$PUBLISHED"
done
sort -u -o stale.txt stale.txt

# database: start from the published one, add everything built in this run
[[ -f "$EXISTING/$REPO_NAME.db.tar.gz" ]] && cp "$EXISTING/$REPO_NAME.db.tar.gz" .
repo-add "$REPO_NAME.db.tar.gz" "${new[@]}"
# release assets are plain files: replace symlinks with real copies
for kind in db files; do
  if [[ -e "$REPO_NAME.$kind.tar.gz" ]]; then
    rm -f "$REPO_NAME.$kind"; cp "$REPO_NAME.$kind.tar.gz" "$REPO_NAME.$kind"
  fi
done
rm -f ./*.old
ls -la "$OUT"

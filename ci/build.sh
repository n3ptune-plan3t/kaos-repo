#!/usr/bin/env bash
# Builds ONE package inside the KaOS builder container (run as root, from the
# repo checkout, by build-repo.yml via `docker run`).
#
# Inputs:
#   packages/$PKG/PKGBUILD
#   existing/assets.txt             names already on the release
#
# Outputs, in out/:
#   *.pkg.tar.*                     packages built now (empty if up to date)
# The database is NOT touched here: build jobs run in parallel and ci/publish.sh
# (one job, after all builds) adds every new package to it.
#
# Env:
#   PKG        package folder name under packages/      (required)
#   REPO_NAME  pacman repo / db name                    (required)
#   TAG        release tag hosting the repo             (default x86_64)
#   FORCE      "true" rebuilds even if published        (default false)
#   MAKEPKG_FLAGS  extra makepkg flags, e.g. --skippgpcheck
set -euo pipefail

PKG="${PKG:?PKG is required}"
REPO_NAME="${REPO_NAME:?REPO_NAME is required}"
TAG="${TAG:-x86_64}"
FORCE="${FORCE:-false}"
EXISTING="$PWD/existing"
OUT="$PWD/out"
SRC="$PWD/packages/$PKG"
PUBLISHED="$EXISTING/assets.txt"
BUILD=/home/builder/build

mkdir -p "$OUT" "$EXISTING"; touch "$PUBLISHED"
[[ -f "$SRC/PKGBUILD" ]] || { echo "::error::$SRC/PKGBUILD not found"; exit 1; }

# speed: parallel downloads, every core for compiling, fast zstd. The workflow
# mounts a cached pacman package dir on /var/cache/pacman/pkg and a source
# cache on /srcdest, so repeated runs do not download the same files again.
grep -q '^ParallelDownloads' /etc/pacman.conf ||
  sed -i '/^\[options\]/a ParallelDownloads = 10' /etc/pacman.conf
cat >> /etc/makepkg.conf <<'EOF'
MAKEFLAGS="-j$(nproc)"
COMPRESSZST=(zstd -c -T0 -3 -)
SRCDEST=/srcdest
EOF
mkdir -p /srcdest
trap 'pacman -Sc --noconfirm >/dev/null 2>&1 || true' EXIT   # keep the saved cache small

# warn when the builder image is old (it is rebuilt weekly)
if [[ -f /etc/kaos-builder-image ]]; then
  built="$(cat /etc/kaos-builder-image)"
  age=$(( ( $(date +%s) - $(date -d "$built" +%s) ) / 86400 )) || age=0
  (( age > 10 )) && echo "::warning::builder image is $age days old (built $built)"
fi

# If a db is already published, add the repo to this container's pacman so
# dependencies on your own packages resolve (and -Syu sees them).
if grep -qxF "$REPO_NAME.db" "$PUBLISHED"; then
  cat >> /etc/pacman.conf <<EOF

[$REPO_NAME]
SigLevel = Optional TrustAll
Server = https://github.com/${GITHUB_REPOSITORY}/releases/download/${TAG}
EOF
fi

# KaOS is a rolling release: bring the whole container up to date BEFORE any
# package is built, so it is always built against the newest libraries. The
# image is only rebuilt weekly, so this runs on every build. Mirrors can be
# mid-sync or flaky, so retry; never build on a stale or half-updated system.
sync_system() {
  local try
  for try in 1 2 3; do
    if pacman -Syu --noconfirm --needed base-devel git sudo shadow; then
      return 0
    fi
    echo "::warning::pacman -Syu failed (attempt $try/3), retrying in $((try * 10))s"
    sleep $((try * 10))
  done
  echo "::error::pacman -Syu failed; refusing to build on a stale system"
  return 1
}

echo "::group::Update build container (pacman -Syu)"
sync_system
pacman --version | sed -n '2p'
echo "::endgroup::"

id builder &>/dev/null || useradd -m builder
echo 'builder ALL=(ALL) NOPASSWD: ALL' > /etc/sudoers.d/builder
chmod 0440 /etc/sudoers.d/builder
chown -R builder:builder /srcdest
# run a command as the unprivileged user without PAM or extra tools:
# coreutils' chroot can switch uid/gid via --userspec (root's own "/" as the new root)
as_builder() {
  chroot --userspec=builder:builder / \
    env HOME=/home/builder USER=builder LOGNAME=builder PATH="$PATH" "$@"
}
rm -rf "$BUILD"; mkdir -p "$BUILD"
work="$BUILD/$PKG"
cp -a "$SRC" "$work"; chown -R builder:builder "$BUILD"

mapfile -t want < <(as_builder bash -c "cd '$work' && makepkg --packagelist" | xargs -r -n1 basename)
echo "expected files: ${want[*]:-unknown}"

# skip when everything is already published (-git/-svn/-hg compute pkgver at build time)
if [[ "$FORCE" != "true" && "$PKG" != *-git && "$PKG" != *-svn && "$PKG" != *-hg && ${#want[@]} -gt 0 ]]; then
  all_there=true
  for f in "${want[@]}"; do grep -qxF "$f" "$PUBLISHED" || { all_there=false; break; }; done
  if $all_there; then echo "up to date, nothing to do"; exit 0; fi
fi

# install build/runtime dependencies as root (makepkg -s would need sudo + PAM)
as_builder bash -c "cd '$work' && makepkg --printsrcinfo" > "$BUILD/$PKG.srcinfo"
mapfile -t deps < <(awk -F' = ' '/^[[:space:]]*(depends|makedepends|checkdepends)(_x86_64)? = /{print $2}' "$BUILD/$PKG.srcinfo" | sort -u)
echo "dependencies: ${deps[*]:-none}"
if (( ${#deps[@]} )); then
  # if a mirror synced since the -Syu above (404 / stale db), upgrade again
  # and retry once, so deps and the rest of the system stay consistent
  pacman -S --noconfirm --needed "${deps[@]}" || {
    echo "::warning::dependency install failed; running pacman -Syu and retrying"
    pacman -Syu --noconfirm --needed "${deps[@]}"
  }
fi
as_builder bash -c "cd '$work' && makepkg -f --noconfirm ${MAKEPKG_FLAGS:-}"

mapfile -t new < <(cd "$work" && ls -1 ./*.pkg.tar.* 2>/dev/null | grep -v '\.sig$' | xargs -r -n1 basename)
(( ${#new[@]} )) || { echo "::error::makepkg produced no package"; exit 1; }

for f in "${new[@]}"; do cp -f "$work/$f" "$OUT/$f"; done
ls -la "$OUT"

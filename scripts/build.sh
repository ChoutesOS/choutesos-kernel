#!/usr/bin/env bash
# Builds one ChoutesOS kernel with linux-tkg, then its NVIDIA drivers (scripts/nvidia.sh).
#   scripts/build.sh BUILD [OUT]
#     BUILD  v3 or lts-v1 (a file in builds/)
#     OUT    folder for the packages (default: out/BUILD)
# Runs as a normal user on Arch Linux with base-devel, git, clang, llvm, lld, and the other
# packages that linux-tkg lists. The build machine's own processor never matters: every build
# has a fixed target (builds/*.cfg), and scripts/verify-config.sh fails on anything else.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD="${1:?usage: scripts/build.sh v3|lts-v1 [OUT]}"
OUT="${2:-$ROOT/out/$BUILD}"
TKG_COMMIT="$(cat "$ROOT/TKG_COMMIT")"
PKGREL="${PKGREL:-1}"
[ -f "$ROOT/builds/$BUILD.cfg" ] || { echo "unknown build: $BUILD" >&2; exit 2; }
[ "$(id -u)" -ne 0 ] || { echo "run as a normal user (makepkg)" >&2; exit 2; }

WORK="$ROOT/work/$BUILD"
rm -rf "$WORK"
mkdir -p "$WORK" "$OUT"
git clone -q https://github.com/Frogging-Family/linux-tkg.git "$WORK/linux-tkg"
git -C "$WORK/linux-tkg" checkout -q "$TKG_COMMIT"
cd "$WORK/linux-tkg"

# One settings file for this build: the shared settings, then the build's own.
cat "$ROOT/builds/common.cfg" "$ROOT/builds/$BUILD.cfg" > "$WORK/choutes.cfg"
sed -i "s|^_EXT_CONFIG_PATH=.*|_EXT_CONFIG_PATH=\"$WORK/choutes.cfg\"|" customization.cfg
grep -q "^_EXT_CONFIG_PATH=\"$WORK/choutes.cfg\"" customization.cfg
cp "$ROOT"/fragments/*.myfrag .
# Our own release number of the package.
sed -i "s/^pkgrel=.*/pkgrel=$PKGREL/" PKGBUILD

# The kernel sources come from kernel.org; when kernel.org refuses the download, from its mirrors of
# the same stable tags (GitHub, then Google). Only a failed download is tried again: any other
# failure stops the build at once.
built=0
for mirror in kernel.org gregkh googlesource.com; do
  sed -i "s|^_git_mirror=.*|_git_mirror=\"$mirror\"|" "$WORK/choutes.cfg"
  echo "== kernel sources from $mirror"
  if PKGDEST="$OUT" makepkg -s --noconfirm --skippgpcheck --nosign </dev/null; then built=1; break; fi
  [ -f linux-src-git/Makefile ] && break
  echo "== the kernel sources could not be downloaded from $mirror:"
  tail -n 25 logs/git_work.log.txt 2>/dev/null || true
  rm -rf linux-src-git linux-kernel.git src pkg
done
if [ "$built" != 1 ]; then
  for f in logs/*.txt; do [ -f "$f" ] && { echo "== $f (end)"; tail -n 60 "$f"; }; done
  [ -d logs ] && tar -C logs -czf "$OUT/logs-$BUILD.tar.gz" .
  exit 1
fi
cp kernelconfig.new "$OUT/config-$BUILD"
cp "$WORK/choutes.cfg" "$OUT/choutes-$BUILD.cfg"
[ -d logs ] && tar -C logs -czf "$OUT/logs-$BUILD.tar.gz" .
"$ROOT/scripts/verify-config.sh" "$BUILD" "$OUT"

# The NVIDIA drivers for this kernel, signed with its key (NVIDIA_BUILD=0 skips them).
if [ "${NVIDIA_BUILD:-1}" != 0 ]; then
  KEYDIR="$(mktemp -d)"
  trap 'rm -rf "$KEYDIR"' EXIT
  cp "$WORK/linux-tkg/linux-src-git/certs/signing_key.pem" "$WORK/linux-tkg/linux-src-git/certs/signing_key.x509" "$KEYDIR/"
  chmod 600 "$KEYDIR/signing_key.pem"
  # The kernel sources are no longer needed: room for the drivers on the build machine.
  rm -rf "$WORK/linux-tkg/linux-src-git" "$WORK/linux-tkg/linux-kernel.git"
  "$ROOT/scripts/nvidia.sh" "$BUILD" "$OUT" "$KEYDIR"
fi

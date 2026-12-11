#!/usr/bin/env bash
# Builds the NVIDIA drivers for one ChoutesOS kernel, right after that kernel, with nvidia-all
# by Frogging-Family (pinned in NVIDIA_COMMIT; the series are in NVIDIA_SERIES).
#   scripts/nvidia.sh BUILD OUT KEYDIR
#     BUILD   v3 or lts-v1
#     OUT     the folder with the kernel packages; the NVIDIA packages are added there
#     KEYDIR  the folder with signing_key.pem and signing_key.x509 of this kernel build
# The kernel modules of NVIDIA are signed with the key of the kernel they belong to, like the
# kernel's own modules: they load on every computer, also with Secure Boot. The key exists only
# while this build runs; it is never published. Each module package needs exactly the kernel it
# was built for, so a kernel and its NVIDIA modules always arrive together.
# The programs of the drivers (utils, 32-bit libraries, OpenCL, NVIDIA Settings) do not depend on the
# kernel; only the v3 build publishes them.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD="${1:?usage: scripts/nvidia.sh BUILD OUT KEYDIR}"
OUT="${2:?usage: scripts/nvidia.sh BUILD OUT KEYDIR}"
KEYDIR="${3:?usage: scripts/nvidia.sh BUILD OUT KEYDIR}"
NV_COMMIT="$(cat "$ROOT/NVIDIA_COMMIT")"
PKGBASE="$(sed -n 's/^_custom_pkgbase="\(.*\)"$/\1/p' "$ROOT/builds/$BUILD.cfg")"
[ -n "$PKGBASE" ] || { echo "no _custom_pkgbase in builds/$BUILD.cfg" >&2; exit 2; }
[ -s "$KEYDIR/signing_key.pem" ] && [ -s "$KEYDIR/signing_key.x509" ] || { echo "the signing key of the kernel is missing" >&2; exit 2; }

# The kernel and its headers, so that nvidia-all builds for exactly this kernel.
kpkg="$(ls "$OUT/$PKGBASE"-[0-9]*.pkg.tar.zst | head -n 1)"
hpkg="$(ls "$OUT/$PKGBASE"-headers-[0-9]*.pkg.tar.zst | head -n 1)"
# (no initramfs here: the container never starts this kernel)
sudo pacman -U --noconfirm --assume-installed initramfs "$kpkg" "$hpkg" >/dev/null
KVER="$(pacman -Q "$PKGBASE" | awk '{print $2}')"
echo "NVIDIA drivers for $PKGBASE $KVER"

# The newest driver of a series, as NVIDIA publishes it (for open modules: the newest that also has
# the open module source).
latest() {
  local series="$1" kind="$2" all open
  all="$(curl -fsSL --retry 3 https://download.nvidia.com/XFree86/Linux-x86_64/ | grep -oE "${series}\.[0-9]+(\.[0-9]+)?/" | tr -d / | sort -Vu)"
  if [ "$kind" = open ]; then
    open="$(curl -fsSL --retry 3 https://download.nvidia.com/XFree86/NVIDIA-kernel-module-source/ \
      | grep -oE "NVIDIA-kernel-module-source-${series}\.[0-9]+(\.[0-9]+)?\.tar\.xz" | sed -E 's/NVIDIA-kernel-module-source-//;s/\.tar\.xz//' | sort -Vu)"
    grep -Fx -f <(echo "$open") <<<"$all" | sort -V | tail -n 1
  else
    echo "$all" | tail -n 1
  fi
}

mkdir -p "$OUT/nvidia-logs"
grep -v '^#' "$ROOT/NVIDIA_SERIES" | while read -r series kind; do
  [ -n "${series:-}" ] || continue
  version="$(latest "$series" "$kind")"
  [ -n "$version" ] || { echo "no NVIDIA driver found for series $series" >&2; exit 1; }
  echo "== NVIDIA $version ($kind modules)"
  W="$ROOT/work/nvidia-$BUILD-$series"
  rm -rf "$W"
  git clone -q https://github.com/Frogging-Family/nvidia-all.git "$W"
  git -C "$W" checkout -q "$NV_COMMIT"
  # Every answer is given here, so that the build never stops to ask.
  cat >> "$W/customization.cfg" <<EOF

# ---- ChoutesOS ($BUILD) ----
_EXT_CONFIG_PATH=""
_driver_branch="regular"
_driver_version="$version"
_open_source_modules="$([ "$kind" = open ] && echo true || echo false)"
_dkms="false"
_set_default="true"
_series_in_pkgname="true"
_kerneloverride="$PKGBASE"
_module_signing="true"
_module_signing_key="$KEYDIR/signing_key.pem"
_module_signing_cert="$KEYDIR/signing_key.x509"
_abort_on_patch_error="true"
_user_patches="false"
_lib32="true"
_opencl="true"
_nvsettings="true"
_flatpak="false"
_blacklist_nouveau="true"
_only_update_if_newer="false"
_local_package_storing="false"
_nvidia_patch_enc_fbc="false"
EOF
  # The module package needs exactly this kernel (pacman then never updates one without the other).
  grep -q 'depends=("${_kernel_pkgname}" "${_branchname}-utils-tkg=${pkgver}")' "$W/PKGBUILD"
  sed -i "s|depends=(\"\${_kernel_pkgname}\" \"\${_branchname}-utils-tkg=\${pkgver}\")|depends=(\"\${_kernel_pkgname}=$KVER\" \"\${_branchname}-utils-tkg=\${pkgver}\")|" "$W/PKGBUILD"
  grep -q "depends=(\"\${_kernel_pkgname}=$KVER\"" "$W/PKGBUILD"
  dest="$W/pkgs"; mkdir -p "$dest"
  (cd "$W" && PKGDEST="$dest" makepkg -s --noconfirm --skippgpcheck --nosign </dev/null) || {
    [ -d "$W/logs" ] && tar -C "$W/logs" -czf "$OUT/nvidia-logs/$BUILD-$series.tar.gz" .
    echo "NVIDIA $version could not be built for $PKGBASE" >&2; exit 1; }
  [ -d "$W/logs" ] && tar -C "$W/logs" -czf "$OUT/nvidia-logs/$BUILD-$series.tar.gz" .

  # Every NVIDIA module is signed with the key of this kernel.
  mod="$(ls "$dest/$PKGBASE"-nvidia-*.pkg.tar.zst | head -n 1)"
  [ -n "$mod" ] || { echo "no module package for $PKGBASE" >&2; exit 1; }
  chk="$(mktemp -d)"
  bsdtar -xf "$mod" -C "$chk" usr/lib/modules
  n=0
  while IFS= read -r ko; do
    plain="$chk/check.ko"
    case "$ko" in
      *.zst) zstd -qdc "$ko" > "$plain" ;;
      *.xz) xz -dc "$ko" > "$plain" ;;
      *) cp "$ko" "$plain" ;;
    esac
    signer="$(modinfo -F signer "$plain" 2>/dev/null || true)"
    [ -n "$signer" ] || { echo "FAIL  $(basename "$ko") is not signed" >&2; exit 1; }
    n=$((n + 1))
  done < <(find "$chk" -name 'nvidia*.ko*')
  rm -rf "$chk"
  [ "$n" -gt 0 ] || { echo "FAIL  no NVIDIA module in $(basename "$mod")" >&2; exit 1; }
  echo "ok    $n NVIDIA modules signed for $PKGBASE $KVER"

  # The module packages always; the programs only from the v3 build (they are the same for both).
  for f in "$dest"/*.pkg.tar.zst; do
    case "$(basename "$f")" in
      "$PKGBASE"-nvidia-*) cp "$f" "$OUT/" ;;
      *) [ "$BUILD" = v3 ] && cp "$f" "$OUT/" ;;
    esac
  done
  echo "$version $kind" >> "$OUT/nvidia-$BUILD.txt"
  rm -rf "$W"
done
ls -1 "$OUT" | grep -i nvidia

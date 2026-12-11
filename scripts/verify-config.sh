#!/usr/bin/env bash
# Fails when a built kernel is not what ChoutesOS promises.
#   scripts/verify-config.sh BUILD OUT
# Checks the kernel configuration (EEVDF, 1000 Hz, full preemption, Clang ThinLTO, sched-ext,
# NTsync, MGLRU, BBR, module signing and the keyrings of Secure Boot) and the processor target
# written into the Makefile of the headers package:
# exactly the target of the build, never "native" and never another level.
set -uo pipefail
BUILD="${1:?usage: verify-config.sh BUILD OUT}"
OUT="${2:?usage: verify-config.sh BUILD OUT}"
cfg="$OUT/config-$BUILD"
fail=0
want() { grep -qx "$1" "$cfg" && echo "ok    $1" || { echo "FAIL  $1"; fail=1; }; }
case "$BUILD" in
  v3) march="x86-64-v3" ;;
  lts-v1) march="x86-64" ;;
  *) echo "unknown build: $BUILD"; exit 2 ;;
esac
[ -f "$cfg" ] || { echo "FAIL  no configuration $cfg"; exit 1; }
want "CONFIG_CC_IS_CLANG=y"
want "CONFIG_LTO_CLANG_THIN=y"
want "CONFIG_HZ_1000=y"
want "CONFIG_HZ=1000"
want "CONFIG_PREEMPT=y"
want "CONFIG_SCHED_CLASS_EXT=y"
want "CONFIG_NTSYNC=m"
want "CONFIG_LRU_GEN=y"
want "CONFIG_LRU_GEN_ENABLED=y"
want "CONFIG_TCP_CONG_BBR=y"
want "CONFIG_DEFAULT_TCP_CONG=\"bbr\""
# Secure Boot: signed modules, the keys of shim trusted, no lockdown forced by the kernel itself.
want "CONFIG_EFI_STUB=y"
want "CONFIG_MODULE_SIG=y"
want "CONFIG_MODULE_SIG_ALL=y"
want "CONFIG_MODULE_SIG_HASH=\"sha512\""
want "# CONFIG_MODULE_SIG_FORCE is not set"
want "CONFIG_SECONDARY_TRUSTED_KEYRING=y"
want "CONFIG_INTEGRITY_PLATFORM_KEYRING=y"
want "CONFIG_INTEGRITY_MACHINE_KEYRING=y"
want "CONFIG_LOAD_UEFI_KEYS=y"
# Android apps (Waydroid, directive v12 §12.2) need the binder of the kernel (C or Rust).
if grep -qE "^CONFIG_ANDROID_BINDER_IPC(_RUST)?=y" "$cfg"; then echo "ok    Android binder (Waydroid)"; else echo "FAIL  no Android binder"; fail=1; fi
# ChoutesOS (directive v12 §43.1): the kernel release names its track, so that the two kernels never
# share a modules folder; checked in the built package.
pkgbase="$(sed -n 's/^_custom_pkgbase="\(.*\)"$/\1/p' "$OUT/choutes-$BUILD.cfg" | tail -n 1)"
kpkg="$(ls "$OUT/$pkgbase"-[0-9]*.pkg.tar.zst 2>/dev/null | head -n 1)"
listing="$( [ -n "$kpkg" ] && bsdtar -tf "$kpkg" 2>/dev/null )"
if grep -qE "^usr/lib/modules/[^/]+-$pkgbase/pkgbase\$" <<<"$listing"; then
  echo "ok    kernel release ends with -$pkgbase"
else
  echo "FAIL  kernel release of $pkgbase does not end with -$pkgbase"; fail=1
fi
want "CONFIG_LOCK_DOWN_KERNEL_FORCE_NONE=y"
grep -q "^CONFIG_SCHED_BORE=y\|^CONFIG_SCHED_ALT=y\|^CONFIG_SCHED_PDS=y\|^CONFIG_SCHED_BMQ=y" "$cfg" \
  && { echo "FAIL  another scheduler than EEVDF"; fail=1; } || echo "ok    EEVDF (no other scheduler)"
# NR_CPUS: the default of the kernel configuration, never the cores of the build machine (at least 64).
ncpus="$(sed -n 's/^CONFIG_NR_CPUS=//p' "$cfg")"
[ -n "$ncpus" ] && [ "$ncpus" -ge 64 ] && echo "ok    CONFIG_NR_CPUS=$ncpus" || { echo "FAIL  CONFIG_NR_CPUS is ${ncpus:-missing}"; fail=1; }
grep -q '^CONFIG_CMDLINE=""$\|^# CONFIG_CMDLINE_BOOL is not set' "$cfg" && echo "ok    no built-in command line" \
  || { echo "FAIL  a built-in kernel command line"; fail=1; }

# The processor target in the Makefile of the headers (also used by DKMS).
headers="$(ls "$OUT"/*-headers-*.pkg.tar.zst 2>/dev/null | head -n 1)"
if [ -z "$headers" ]; then
  echo "FAIL  no headers package"; fail=1
else
  flags="$(bsdtar -xOf "$headers" --include='usr/lib/modules/*/build/Makefile' 2>/dev/null | grep -E '^KBUILD_C(PP)?FLAGS \+= -march=' | sort -u)"
  echo "$flags" | sed 's/^/      /'
  if echo "$flags" | grep -q "native"; then echo "FAIL  native target"; fail=1; fi
  others="$(echo "$flags" | grep -v -- "-march=$march\$" || true)"
  if [ -z "$flags" ] || [ -n "$others" ]; then echo "FAIL  the target is not exactly -march=$march"; fail=1
  else echo "ok    -march=$march only"; fi
fi
grep -rq "native" "$OUT/choutes-$BUILD.cfg" && { echo "FAIL  native in the settings"; fail=1; }
[ "$fail" -eq 0 ] && echo "VERIFIED: $BUILD" || echo "NOT VERIFIED: $BUILD"
exit "$fail"

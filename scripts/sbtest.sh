#!/usr/bin/env bash
# Secure Boot test of a ChoutesOS kernel build (runs in an Arch Linux container after the build):
# every kernel image of OUT is signed with a throw-away key and verified, and GRUB is made with every
# module that the ChoutesOS Secure Boot helper (/usr/lib/choutes/secureboot) builds into its signed image,
# with the SBAT section that shim needs, then signed and verified. Nothing here is kept or published.
#   scripts/sbtest.sh OUT
set -uo pipefail
OUT="${1:?usage: scripts/sbtest.sh OUT}"
MODULES="all_video boot btrfs cat chain configfile echo efifwsetup efinet ext2 fat font gettext gfxmenu gfxterm  gfxterm_background gzio halt help iso9660 jpeg keystatus loadenv loopback linux ls lsefi lsefimmap lsefisystab  memdisk minicmd normal ntfs part_apple part_msdos part_gpt password_pbkdf2 png probe reboot regexp search  search_fs_uuid search_fs_file search_label sleep smbios squash4 test true video xfs zstd cpuid play tpm  cryptodisk luks luks2 lvm mdraid09 mdraid1x raid5rec raid6rec"
pacman -Sy --noconfirm --needed sbsigntools grub openssl binutils libarchive >/dev/null || { echo "FAIL  the signing tools could not be installed"; exit 1; }
W="$(mktemp -d)"; cd "${W}" || exit 1
openssl req -newkey rsa:2048 -nodes -keyout test.key -new -x509 -sha256 -days 1 -subj "/CN=ChoutesOS test key/" -out test.crt >/dev/null 2>&1
fail=0; n=0
for p in "${OUT}"/choutesos-modern-[0-9]*.pkg.tar.zst "${OUT}"/choutesos-lts-[0-9]*.pkg.tar.zst; do
  [ -f "${p}" ] || continue
  rm -rf x; mkdir x
  bsdtar -xf "${p}" -C x --include='usr/lib/modules/*/vmlinuz' 2>/dev/null || true
  for k in x/usr/lib/modules/*/vmlinuz; do
    [ -f "${k}" ] || continue
    n=$((n + 1))
    if sbsign --key test.key --cert test.crt --output signed.efi "${k}" >/dev/null 2>&1 && sbverify --cert test.crt signed.efi >/dev/null 2>&1; then
      echo "ok    $(basename "${p}"): kernel signed and verified"
    else
      echo "FAIL  $(basename "${p}"): the kernel could not be signed"; fail=1
    fi
  done
done
[ "${n}" -ge 1 ] || { echo "FAIL  no kernel image found in ${OUT}"; fail=1; }
# shellcheck disable=SC2086
if grub-mkimage -O x86_64-efi -o grubx64.efi -p /boot/grub --sbat /usr/share/grub/sbat.csv ${MODULES} 2>grub.err; then
  if sbsign --key test.key --cert test.crt --output grub-signed.efi grubx64.efi >/dev/null 2>&1 \
     && sbverify --cert test.crt grub-signed.efi >/dev/null 2>&1 && objdump -h grub-signed.efi 2>/dev/null | grep -q '\.sbat'; then
    echo "ok    GRUB for Secure Boot: $(echo ${MODULES} | wc -w) modules built in, SBAT section, signed and verified"
  else
    echo "FAIL  GRUB could not be signed, or has no SBAT section"; fail=1
  fi
else
  echo "FAIL  GRUB image: $(tail -n 2 grub.err)"; fail=1
fi
exit "${fail}"

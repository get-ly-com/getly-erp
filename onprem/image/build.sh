#!/bin/bash
# Build Get-ly's locked confidential-VM image for a customer's own AMD EPYC (SEV-SNP) server running KVM.
# NOT YET RUN ON SNP HARDWARE: first real run happens on the customer's host (see README in this folder).
#
#   sudo ./build.sh <package dir from scripts/onprem/release.mjs --cvm> <out dir>
#
# Needs: Ubuntu 24.04 build host, debootstrap, squashfs-tools, cryptsetup, veritysetup, ovmf (AmdSev build),
#        pipx install sev-snp-measure
# Output: vmlinuz, initrd.img, root.squashfs, root.verity, OVMF.fd, cmdline.txt, measurement.txt, launch.sh
#
# What makes it locked:
#   - root filesystem is read-only squashfs checked block by block by dm-verity; its root hash is on the kernel
#     command line, and kernel + initrd + command line + firmware are all inside the SEV-SNP launch measurement.
#     Change one byte anywhere and the measurement changes, so Get-ly refuses to release the code key.
#   - no SSH server, no login consoles, root account locked, no debug: nobody can log in, including the host owner.
#   - the database lives on a LUKS2 data disk whose key is derived inside the VM from the chip and this exact
#     measurement (snpguest key), so the disk only opens in this image on this server.
set -euo pipefail
PKG=${1:?package dir}; OUT=${2:?out dir}
VCPUS=${VCPUS:-4}; VCPU_TYPE=${VCPU_TYPE:-EPYC-v4}
OVMF=${OVMF:-/usr/share/ovmf/OVMF.amdsev.fd}
ROOT=$(mktemp -d); trap 'umount -R "$ROOT" 2>/dev/null || true; rm -rf "$ROOT"' EXIT
mkdir -p "$OUT"

echo "1/6 base system"
debootstrap --variant=minbase --include=systemd,systemd-sysv,linux-image-generic,initramfs-tools,cryptsetup,nftables,ca-certificates,curl,postgresql \
  noble "$ROOT" http://archive.ubuntu.com/ubuntu
curl -fsSL https://nodejs.org/dist/v22.14.0/node-v22.14.0-linux-x64.tar.xz | tar -xJ -C "$ROOT/opt"
ln -sf /opt/node-v22.14.0-linux-x64/bin/node "$ROOT/usr/local/bin/node"
curl -fsSL -o "$ROOT/usr/local/bin/snpguest" https://github.com/virtee/snpguest/releases/download/v0.8.0/snpguest && chmod 755 "$ROOT/usr/local/bin/snpguest"

echo "2/6 Get-ly package and services"
mkdir -p "$ROOT/opt/getly" && cp -a "$PKG/." "$ROOT/opt/getly/"
cat > "$ROOT/etc/systemd/system/getly-data.service" <<'EOF'
[Unit]
Description=Open the encrypted database disk with a key bound to this chip and image
Before=postgresql.service
[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/local/sbin/getly-data-open
[Install]
WantedBy=multi-user.target
EOF
cat > "$ROOT/usr/local/sbin/getly-data-open" <<'EOF'
#!/bin/sh
set -e
DEV=/dev/vdb
snpguest key /run/getly-data.key vcek --vmpl 0 --guest_field_select 0b000101 >/dev/null   # bound to chip + measurement
if ! cryptsetup isLuks $DEV; then cryptsetup luksFormat --type luks2 -q $DEV /run/getly-data.key; NEW=1; fi
cryptsetup open $DEV getly-data --key-file /run/getly-data.key
shred -u /run/getly-data.key
[ -n "$NEW" ] && mkfs.ext4 -q /dev/mapper/getly-data
mkdir -p /var/lib/postgresql && mount /dev/mapper/getly-data /var/lib/postgresql
[ -n "$NEW" ] && chown postgres:postgres /var/lib/postgresql && su postgres -c "/usr/lib/postgresql/16/bin/initdb -D /var/lib/postgresql/16/main" || true
EOF
chmod 755 "$ROOT/usr/local/sbin/getly-data-open"
cat > "$ROOT/etc/systemd/system/getly.service" <<'EOF'
[Unit]
Description=Get-ly (guarded)
After=network-online.target postgresql.service getly-firewall.service
Wants=network-online.target
[Service]
WorkingDirectory=/opt/getly
ExecStart=/usr/local/bin/node --disable-sigusr1 guard/loader.mjs
Restart=on-failure
RestartPreventExitStatus=3 4 6 7 8
[Install]
WantedBy=multi-user.target
EOF
cat > "$ROOT/etc/systemd/system/getly-firewall.service" <<'EOF'
[Unit]
Description=Get-ly network lockdown
After=network-online.target
[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/opt/getly/firewall.sh
[Install]
WantedBy=multi-user.target
EOF
chroot "$ROOT" systemctl enable getly-data getly-firewall getly postgresql
chroot "$ROOT" systemctl mask getty@.service serial-getty@.service console-getty.service ssh.service sshd.service debug-shell.service emergency.service rescue.service
chroot "$ROOT" passwd -l root

echo "3/6 kernel and initrd (verity root)"
KVER=$(ls "$ROOT/lib/modules" | head -1)
echo dm-verity >> "$ROOT/etc/initramfs-tools/modules"
chroot "$ROOT" update-initramfs -c -k "$KVER"
cp "$ROOT/boot/vmlinuz-$KVER" "$OUT/vmlinuz"; cp "$ROOT/boot/initrd.img-$KVER" "$OUT/initrd.img"
rm -rf "$ROOT/boot"/*

echo "4/6 read-only root with dm-verity"
mksquashfs "$ROOT" "$OUT/root.squashfs" -noappend -comp zstd -quiet
ROOTHASH=$(veritysetup format "$OUT/root.squashfs" "$OUT/root.verity" | awk '/Root hash/ {print $3}')

echo "5/6 kernel command line"
echo "console=none quiet panic=10 ro systemd.verity=1 roothash=$ROOTHASH systemd.verity_root_data=/dev/vda systemd.verity_root_hash=/dev/vdc root=/dev/mapper/root systemd.debug_shell=0" > "$OUT/cmdline.txt"
cp "$OVMF" "$OUT/OVMF.fd"

echo "6/6 expected SEV-SNP launch measurement"
sev-snp-measure --mode snp --vcpus "$VCPUS" --vcpu-type "$VCPU_TYPE" --ovmf "$OUT/OVMF.fd" \
  --kernel "$OUT/vmlinuz" --initrd "$OUT/initrd.img" --append "$(cat "$OUT/cmdline.txt")" > "$OUT/measurement.txt"
cp "$(dirname "$0")/launch.sh" "$OUT/launch.sh"
echo "Done. Measurement: $(cat "$OUT/measurement.txt")"
echo "Approve it in Get-ly: Platform admin > Guard > Approve image (install id + this measurement)."
echo "Until an image is approved, the first boot pins whatever image it runs; after approval only approved images get the code key."

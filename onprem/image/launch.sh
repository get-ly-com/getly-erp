#!/bin/bash
# Start the Get-ly confidential VM on the customer's AMD EPYC host (SEV-SNP enabled in BIOS and kernel, QEMU 9.1+).
#   ./launch.sh <data disk, e.g. /dev/nvme1n1 or data.qcow2>
# Kernel, initrd, command line and firmware are hashed into the launch measurement (kernel-hashes=on), so the CPU's
# signed report proves exactly which image is running. Debug is off in the guest policy (0x30000): the host cannot
# read the VM's memory.
set -euo pipefail
DIR=$(cd "$(dirname "$0")" && pwd); DATA=${1:?data disk}
VCPUS=${VCPUS:-4}; MEM=${MEM:-16G}; PORT=${PORT:-3000}
exec qemu-system-x86_64 \
  -enable-kvm -cpu EPYC-v4 -smp "$VCPUS" -m "$MEM" -nographic -no-reboot \
  -machine q35,confidential-guest-support=sev0,memory-backend=ram1 \
  -object memory-backend-memfd,id=ram1,size="$MEM",share=true,prealloc=false \
  -object sev-snp-guest,id=sev0,policy=0x30000,cbitpos=51,reduced-phys-bits=1,kernel-hashes=on \
  -bios "$DIR/OVMF.fd" -kernel "$DIR/vmlinuz" -initrd "$DIR/initrd.img" -append "$(cat "$DIR/cmdline.txt")" \
  -drive if=virtio,format=raw,readonly=on,file="$DIR/root.squashfs" \
  -drive if=virtio,format=raw,file="$DATA" \
  -drive if=virtio,format=raw,readonly=on,file="$DIR/root.verity" \
  -netdev user,id=n0,hostfwd=tcp::"$PORT"-:3000 -device virtio-net-pci,netdev=n0

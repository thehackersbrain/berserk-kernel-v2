#!/bin/bash
# Boot a kernel in QEMU and fail unless it starts a program (PID 1).
# Usage: boot-test.sh <berserk-kernel-*.pkg.tar.zst | vmlinuz>
# Needs: qemu-system-x86, gcc, cpio, bsdtar
#
# Uses software emulation (TCG) on purpose. With KVM, instructions the guest
# CPU shouldn't have still run on the host's CPU, so a kernel built for the
# wrong CPU could pass.
set -euo pipefail

qemu=${QEMU:-qemu-system-x86_64}
limit=${BOOT_TIMEOUT:-300}
# qemu64: plain x86-64, no AVX. max: everything TCG emulates (AVX2, no AVX-512).
cpus=(qemu64 max)
marker='BERSERK-BOOT-OK'

input=$(realpath "${1:?usage: boot-test.sh <package or vmlinuz>}")
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

if [[ $input = *.pkg.tar.* ]]; then
  bsdtar -xf "$input" -C "$tmp" 'usr/lib/modules/*/vmlinuz'
  kernel=$(echo "$tmp"/usr/lib/modules/*/vmlinuz)
else
  kernel=$input
fi
[[ -f $kernel ]] || { echo "No vmlinuz found in $input"; exit 1; }

cat >"$tmp/init.c" <<C
#include <stdio.h>
#include <unistd.h>
#include <sys/reboot.h>
int main(void) {
  for (int i = 0; i < 3; i++) { printf("\n$marker\n"); fflush(stdout); sleep(1); }
  reboot(RB_POWER_OFF);
  for (;;) pause();
}
C
mkdir "$tmp/root"
gcc -static -O1 -march=x86-64 -o "$tmp/root/init" "$tmp/init.c"
(cd "$tmp/root" && echo init | cpio -o -H newc --quiet) >"$tmp/initrd"

boot() {
  # shellcheck disable=SC2086
  timeout "$limit" "$qemu" ${QEMU_ARGS:-} -accel tcg -machine q35 -cpu "$1" -m 1024 -smp 2 \
    -display none -monitor none -nic none -no-reboot -serial "file:$tmp/$1.log" \
    -kernel "$kernel" -initrd "$tmp/initrd" \
    -append "console=ttyS0 ignore_loglevel panic=-1" 2>"$tmp/$1.err" || true
}

for cpu in "${cpus[@]}"; do boot "$cpu" & done
wait

failed=0
for cpu in "${cpus[@]}"; do
  log=$tmp/$cpu.log
  if grep -aq "$marker" "$log" 2>/dev/null; then
    echo "PASS  $cpu: kernel booted"
  else
    failed=1
    echo "FAIL  $cpu: kernel did not reach PID 1"
    cat "$tmp/$cpu.err"
    grep -aE -m5 'Oops|BUG:|RIP:|Kernel panic' "$log" 2>/dev/null || true
    echo "--- last lines"
    tail -n 25 "$log" 2>/dev/null || true
  fi
done
exit "$failed"

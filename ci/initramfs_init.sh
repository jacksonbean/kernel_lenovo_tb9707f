#!/bin/sh
export PATH=/sbin:/bin:/usr/sbin:/usr/bin

mount -t devtmpfs devtmpfs /dev 2>/dev/null || true
mount -t proc proc /proc
mount -t sysfs sysfs /sys
mkdir -p /newroot /run
mount -t tmpfs tmpfs /run

echo "[initramfs] Y700 Linux boot starting..." > /dev/console
mount -o remount,rw / 2>/dev/null || true

ROOTDEV=""
i=0
while [ $i -lt 30 ]; do
  CAND=$(blkid -L Y700LINUX 2>/dev/null || true)
  if [ -z "$CAND" ] && [ -b /dev/mmcblk0p2 ]; then
    CAND=/dev/mmcblk0p2
  fi
  if [ -n "$CAND" ] && [ -b "$CAND" ]; then
    if mount -t ext4 -o rw "$CAND" /newroot 2>/dev/null; then
      ROOTDEV="$CAND"
      break
    fi
  fi
  sleep 1
  i=$((i + 1))
done

if [ -z "$ROOTDEV" ]; then
  echo "[initramfs] ERROR: SD ext4 root partition not found!" > /dev/console
  setsid sh -c 'exec sh </dev/console >/dev/console 2>&1' &
  sleep 120
  echo b > /proc/sysrq-trigger
fi

mkdir -p /newroot/mnt/shared
mount -t exfat /dev/mmcblk0p1 /newroot/mnt/shared 2>/dev/null || true

mount --move /dev /newroot/dev
mount --move /proc /newroot/proc
mount --move /sys /newroot/sys
mount --move /run /newroot/run

echo "[initramfs] Switching root to SD Linux on $ROOTDEV" > /dev/console
exec switch_root /newroot /sbin/init

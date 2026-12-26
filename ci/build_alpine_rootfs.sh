#!/bin/bash
set -euxo pipefail

ALPINE_VER="3.21"
K3S_VER_ENC="v1.31.4%2Bk3s1"
TARGET=/out/rootfs
mkdir -p "$TARGET"

cd /tmp
MINI_URL=$(python3 /ci/find_alpine.py)
echo "Downloading minirootfs: $MINI_URL"
curl -fL --retry 5 -o minirootfs.tar.gz "$MINI_URL"
tar -xzf minirootfs.tar.gz -C "$TARGET"

cp /etc/resolv.conf "$TARGET/etc/resolv.conf"

mount --bind /dev "$TARGET/dev"
mount -t proc none "$TARGET/proc"
mount -t sysfs none "$TARGET/sys"
cleanup() {
  umount -l "$TARGET/sys" 2>/dev/null || true
  umount -l "$TARGET/proc" 2>/dev/null || true
  umount -l "$TARGET/dev" 2>/dev/null || true
}
trap cleanup EXIT

cat > "$TARGET/etc/apk/repositories" <<EOF
https://dl-cdn.alpinelinux.org/alpine/v$ALPINE_VER/main
https://dl-cdn.alpinelinux.org/alpine/v$ALPINE_VER/community
EOF

chroot "$TARGET" /sbin/apk update
chroot "$TARGET" /sbin/apk add --no-cache \
  alpine-base openrc openssh util-linux kmod e2fsprogs \
  iproute2 iptables conntrack-tools socat dnsmasq \
  bash curl wget ca-certificates openssl coreutils findutils grep sed tar gzip xz
chroot "$TARGET" /sbin/apk add --no-cache \
  ipset bridge-utils htop nano git python3 fuse-exfat exfatprogs || true

mkdir -p "$TARGET/usr/local/bin" "$TARGET/etc/rancher/k3s" "$TARGET/var/lib/rancher/k3s/agent/images"
curl -fL --retry 5 -o "$TARGET/usr/local/bin/k3s" "https://github.com/k3s-io/k3s/releases/download/${K3S_VER_ENC}/k3s-arm64"
chmod 755 "$TARGET/usr/local/bin/k3s"

if curl -fL --retry 5 -o /tmp/airgap.tar.gz "https://github.com/k3s-io/k3s/releases/download/${K3S_VER_ENC}/k3s-airgap-images-arm64.tar.gz"; then
  tar -xzf /tmp/airgap.tar.gz -C "$TARGET/var/lib/rancher/k3s/agent/images/"
elif curl -fL --retry 5 -o /tmp/airgap.tar "https://github.com/k3s-io/k3s/releases/download/${K3S_VER_ENC}/k3s-airgap-images-arm64.tar"; then
  cp /tmp/airgap.tar "$TARGET/var/lib/rancher/k3s/agent/images/k3s-airgap-images-arm64.tar"
fi
if [ -f "$TARGET/var/lib/rancher/k3s/agent/images/k3s-airgap-images-arm64.tar.gz" ]; then
  gunzip "$TARGET/var/lib/rancher/k3s/agent/images/k3s-airgap-images-arm64.tar.gz"
fi
ls -lh "$TARGET/var/lib/rancher/k3s/agent/images/"

for d in /sbin /usr/sbin; do
  if [ -f "$TARGET$d/iptables-legacy" ]; then
    ln -sf iptables-legacy "$TARGET$d/iptables"
    [ -f "$TARGET$d/iptables-legacy-save" ] && ln -sf iptables-legacy-save "$TARGET$d/iptables-save"
    [ -f "$TARGET$d/iptables-legacy-restore" ] && ln -sf iptables-legacy-restore "$TARGET$d/iptables-restore"
  fi
done

HASH=$(openssl passwd -6 'Y700linux')
sed -i "s|^root:[^:]*:|root:${HASH}:|" "$TARGET/etc/shadow"
cat >> "$TARGET/etc/ssh/sshd_config" <<EOF

PermitRootLogin yes
PasswordAuthentication yes
UseDNS no
EOF
chroot "$TARGET" /usr/bin/ssh-keygen -A

cat > "$TARGET/etc/rancher/k3s/config.yaml" <<'EOF'
write-kubeconfig-mode: "0644"
disable:
  - traefik
flannel-backend: vxlan
kubelet-arg:
  - "cgroup-driver=cgroupfs"
EOF

cat > "$TARGET/usr/local/sbin/usb-net-up.sh" <<'EOF'
#!/bin/sh
mountpoint -q /sys/kernel/config || mount -t configfs configfs /sys/kernel/config
G=/sys/kernel/config/usb_gadget/y700linux
if [ ! -d "$G" ]; then
  mkdir -p "$G"
  echo 0x1d6b > "$G/idVendor"
  echo 0x0104 > "$G/idProduct"
  mkdir -p "$G/strings/0x409"
  echo "y700linux001" > "$G/strings/0x409/serialnumber"
  echo "Lenovo" > "$G/strings/0x409/manufacturer"
  echo "Y700 Linux NCM" > "$G/strings/0x409/product"
  mkdir -p "$G/functions/ncm.usb0"
  mkdir -p "$G/configs/c.1/strings/0x409"
  echo "NCM" > "$G/configs/c.1/strings/0x409/configuration"
  ln -s "$G/functions/ncm.usb0" "$G/configs/c.1/ncm.usb0"
  UDC=$(ls /sys/class/udc | head -n 1)
  if [ -n "$UDC" ]; then
    echo "$UDC" > "$G/UDC"
  fi
fi
ip link set usb0 up || true
ip addr replace 192.168.42.1/24 dev usb0
if ! pgrep -x dnsmasq >/dev/null 2>&1; then
  dnsmasq -C /etc/dnsmasq-usb0.conf
fi
EOF
chmod 755 "$TARGET/usr/local/sbin/usb-net-up.sh"

cat > "$TARGET/etc/dnsmasq-usb0.conf" <<'EOF'
interface=usb0
bind-interfaces
port=0
no-resolv
dhcp-range=192.168.42.50,192.168.42.200,255.255.255.0,24h
EOF

cat > "$TARGET/etc/init.d/usbnet" <<'EOF'
#!/sbin/openrc-run
description="USB NCM network gadget for MacBook direct connection"
start() {
  ebegin "Starting USB NCM gadget"
  /usr/local/sbin/usb-net-up.sh
  eend $?
}
stop() {
  pkill dnsmasq 2>/dev/null || true
  eend 0
}
EOF
chmod 755 "$TARGET/etc/init.d/usbnet"

cat > "$TARGET/etc/init.d/k3s" <<'EOF'
#!/sbin/openrc-run
description="Lightweight Kubernetes (k3s server)"

start() {
  ebegin "Starting k3s"
  mkdir -p /var/lib/rancher/k3s
  start-stop-daemon --start --background --make-pidfile \
    --pidfile /run/k3s.pid \
    --output /var/log/k3s.log --error /var/log/k3s.log \
    --exec /usr/local/bin/k3s -- server --config /etc/rancher/k3s/config.yaml
  eend $?
}

stop() {
  ebegin "Stopping k3s"
  start-stop-daemon --stop --pidfile /run/k3s.pid --retry TERM/20/KILL/5
  eend $?
}
EOF
chmod 755 "$TARGET/etc/init.d/k3s"

cat > "$TARGET/etc/motd" <<'EOF'
Welcome to Y700 Gen1 SD-card Linux (Alpine ARM64) + k3s!
SSH from MacBook via USB-C NCM:  ssh root@192.168.42.1   (default password: Y700linux)
Once k3s is running:             export KUBECONFIG=/etc/rancher/k3s/k3s.yaml && kubectl get nodes -o wide
EOF

chroot "$TARGET" /sbin/rc-update add usbnet default
chroot "$TARGET" /sbin/rc-update add sshd default
chroot "$TARGET" /sbin/rc-update add k3s default

cat > "$TARGET/etc/init.d/cgroup2" <<'EOF'
#!/sbin/openrc-run
depend() { before k3s; }
start() {
  mkdir -p /sys/fs/cgroup
  mountpoint -q /sys/fs/cgroup || mount -t cgroup2 none /sys/fs/cgroup 2>/dev/null || true
  return 0
}
EOF
chmod 755 "$TARGET/etc/init.d/cgroup2"
chroot "$TARGET" /sbin/rc-update add cgroup2 boot

cat > "$TARGET/etc/apk/repositories" <<EOF
https://mirrors.ustc.edu.cn/alpine/v$ALPINE_VER/main
https://mirrors.ustc.edu.cn/alpine/v$ALPINE_VER/community
EOF

rm -rf "$TARGET/tmp"/* "$TARGET/var/cache/apk"/*
echo "Rootfs build completed successfully."

import urllib.request, re
base = "https://dl-cdn.alpinelinux.org/alpine/v3.21/releases/aarch64/"
html = urllib.request.urlopen(base, timeout=30).read().decode()
names = set(re.findall(r'alpine-minirootfs-([0-9.]+)-aarch64\.tar\.gz', html))
ver = sorted(names, key=lambda s: [int(x) for x in s.split('.')])[-1]
print(base + f"alpine-minirootfs-{ver}-aarch64.tar.gz")

# Root-only NBFC socket integration patch

NeoSense requires a protected NBFC socket before it can expose manual fan
control. Upstream NBFC 0.5.4 creates `/run/nbfc_service.socket` with mode
`0666`; any local process could then bypass the NeoSense supervisor and write
fan state. `docs/NBFC_ACCESS_CONTROL.md` explains the contract and the larger
reviewed access-control patch. This directory contains the minimal, reproducible
part used for the CachyOS host.

## What the patch does

- sets `umask(0077)` before `bind()`, so the socket is never group/world
  writable even for an instant;
- changes the post-bind `chmod` from `0666` to `0600`;
- restores the process umask on success and on every error path.

It does not change fan registers, NBFC configuration, the systemd unit or the
NBFC protocol. The root supervisor remains able to connect; an ordinary user
gets `connect(): Permission denied`. NeoSense then classifies the socket as
access-controlled and can expose the manual path.

## Build and install (0.5.4)

```bash
git clone --depth 1 --branch 0.5.4 https://github.com/nbfc-linux/nbfc-linux.git
cd nbfc-linux
git apply /path/to/NeoSense/packaging/nbfc/0001-access-controlled-socket.patch
./autogen.sh
./configure --prefix=/usr --sysconfdir=/etc --with-init-system=systemd
make -j"$(nproc)" src/nbfc src/nbfc_service src/ec_probe
sudo install -m755 src/nbfc /usr/bin/nbfc
sudo install -m755 src/nbfc_service /usr/bin/nbfc_service
sudo install -m755 src/ec_probe /usr/bin/ec_probe
sudo systemctl restart nbfc_service
stat -c '%a %U:%G' /run/nbfc_service.socket   # expect 600 root:root
```

Back up the distribution binaries first. The patch is version-specific: reapply
it to the exact upstream tag after an NBFC upgrade, or NeoSense will
(correctly) report the socket as unprotected and refuse manual control.

The NeoSense installer deliberately does not install this patch or modify NBFC.
NBFC configuration and system binaries are outside the NeoSense software
lifecycle.

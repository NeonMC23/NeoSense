# NeoSense — systemd, group and watchdog

## Group and IPC

The installer creates a system group `neosense` if absent. It does not change user memberships.

```bash
sudo usermod -aG neosense "$USER"
# Log out and back in, or: newgrp neosense
```

Socket: `/run/neosense/neosensed.sock`, `root:neosense`, `0660`. Runtime directory: `root:neosense`, `0750`. The supervisor applies permissions explicitly before `READY=1` and fails startup if the group is missing or ownership cannot be applied.

**NBFC access:** unpatched NBFC 0.5.3/0.5.4 hardcode `chmod 0666` in `server.c`. The host runs the reviewed NeoSense patch, which creates `/run/nbfc_service.socket` as `0600 root:root` from `/etc/nbfc/access.json` and authorizes root via `SO_PEERCRED`/`SO_PEERGROUPS`. The `neosense` group protects the NeoSense IPC socket only; it does not grant NBFC access. Because an ordinary CLI process cannot connect to NBFC, `neosense` obtains all backend state from the root supervisor over IPC rather than spawning `nbfc status`.

## Unit

`packaging/neosensed.service` installed as `/etc/systemd/system/neosensed.service`.
`packaging/neosensed-failsafe.service` is installed alongside it.

- `Type=notify`, `NotifyAccess=main`, `WatchdogSec=10s`.
- `TimeoutStartSec=30s`, `TimeoutStopSec=30s` so orderly shutdown recovery can finish its NBFC calls.
- `Restart=on-failure`, `RestartSec=2s`, start limits.
- `RuntimeDirectory=neosense`, mode `0750`, no preserve.
- `StateDirectory=neosense`, mode `0750`: persistent custom curves at
  `/var/lib/neosense/profiles.json` (the supervisor is the only writer).
- `User=root`, `Group=neosense`, `UMask=0007`.
- `NEOSENSE_SOCKET_GROUP=neosense`, explicit socket path.
- `OnFailure=neosensed-failsafe.service`. There is deliberately **no**
  `ExecStopPost` fail-safe: a clean stop or restart must not write to the EC.
- Hardening: `NoNewPrivileges`, `ProtectSystem=strict`, `ProtectHome`, `ProtectKernelTunables`, `ProtectKernelModules`, `ProtectControlGroups`, `RestrictAddressFamilies=AF_UNIX AF_NETLINK`, `LockPersonality`, `SystemCallArchitectures=native`.

No `PrivateDevices`, capability-narrowing or syscall filter is enabled without hardware validation.

## Watchdog

- `READY=1` only after socket bind/permissions and an initial consistent snapshot.
- `WATCHDOG=1` only while health is healthy: fresh sensor sample, consistent state, coherent manual lease and NBFC available during manual control.
- NBFC outage in automatic mode is degraded but does not force writes or heartbeat failure; restarting would not repair NBFC.
- `STOPPING=1` on orderly shutdown.

The watchdog does not guarantee physical fan motion, EC correctness or sensor accuracy.

## Recovery

| Event | Behaviour |
|---|---|
| SIGTERM/stop or `systemctl restart` | STOPPING, automatic recovery, socket removal. No fail-safe unit, no extra hardware write. |
| Init failure | no READY; startup fails; `OnFailure` starts the fail-safe helper |
| SIGKILL/OOM | no Rust handler; the failed unit starts `neosensed-failsafe.service` |
| Watchdog expiry | systemd kills the unit; the failed unit starts `neosensed-failsafe.service` |
| Repeated restart | bounded by start limits |
| Recovery action fails | explicit `fail-safe` state with the failure reason; automatic mode is retried twice with a bounded backoff (2 s, 4 s), health reports unhealthy immediately with `recovery.attempts`/`recovery.exhausted`, so the watchdog stops. The supervisor then restarts and re-runs startup recovery |

`neosensed-failsafe.service` runs `neosensed --fail-safe`, which calls
`nbfc set -a`, re-reads status, verifies all fans report automatic mode, and
exits non-zero otherwise. It is idempotent, does not call `reset-ec`, and does
not modify NBFC config. Because it is reached through `OnFailure`, a clean
stop/restart never triggers an additional EC write.

## Validation performed

With a fake `nbfc` in `PATH` (no hardware writes) and a temporary socket:

- user `systemd-run` unit with `Type=notify`/`WatchdogSec=10s`: active after 11 s, READY recognised;
- clean stop;
- SIGKILL of `MainPID` followed by systemd restart with a new PID;
- (historical design) `ExecStopPost` wrapper invoked; fake `set -a` and verified automatic state;
- `neosense fan auto` without sudo through the temporary socket.

The `ExecStopPost` observations above predate the `OnFailure` lifecycle. The
current unit's clean-stop/`OnFailure` split still needs a real-host or
container re-test; the source test asserts the unit shape but cannot prove
systemd's failed-state transition.

A disposable rootless Podman container (Fedora 44, systemd 259, privileged
container namespace) was also used to validate the installed unit and archive:

- archive installed with `install.sh` as container root, no Cargo required;
- `systemctl enable --now neosensed` reached `active (running)` with `READY`;
- socket `/run/neosense/neosensed.sock` was `root:neosense`, mode `0660`;
  runtime directory was `root:neosense`, mode `0750`;
- `WatchdogUSec=10s` remained active past the watchdog interval;
- a non-root user in `neosense` could call `neosense service status` and
  `fan auto` over IPC; an outsider received exit 4;
- clean stop removed the runtime directory (historical run also invoked the then-current `ExecStopPost`);
- `SIGKILL` of `MainPID` caused a restart (`NRestarts=1`) and a new PID;
- `neosense diagnose --json` was consulted as a read-only check;
- a second archive install performed an in-place upgrade with a backup and
  restarted the unit on the new binary;
- `uninstall.sh` stopped the unit, removed only NeoSense-owned binaries, unit,
  runtime and state, and preserved the unrelated fake NBFC and group membership.

The container used a fake `nbfc` backend and did not write real hardware. Not
performed: root unit installation on the real host and real NBFC `set -a` on
hardware.

## Exact final archive lifecycle (2026-11-09)

The exact release archive built from the current release code was checked
against `dist/SHA256SUMS` before the run. Its exact checksum and source commit
are recorded in the external release artifact/BUILD-INFO and in the validation
report; they are not embedded in the archive itself to avoid a self-referential
checksum.

It was installed in a disposable privileged rootless Podman container
(Fedora 44, systemd 259) with a fake `nbfc` backend and a fake
`nbfc_service.service`. The following were executed:

- fresh archive install as container root;
- `systemctl enable --now neosensed` with READY/active state;
- socket `root:neosense`, mode `0660`; runtime directory `0750`;
- group member `neosense service status` succeeded; outsider exited 4;
- `fan auto` as a group member succeeded through the supervisor;
- `fan set` exited 8 and the fake backend log contained no `set -f` write;
- watchdog stayed active beyond `WatchdogUSec=10s`;
- clean stop removed the runtime directory (historical run also invoked the then-current `ExecStopPost`);
- SIGKILL of `MainPID` produced a new PID and `NRestarts=1`;
- reinstall of the same archive created a second backup and preserved the
  installed hashes;
- an injected `systemctl daemon-reload` failure rolled binaries and unit back
  to their pre-install hashes while the service stayed active;
- uninstall stopped the unit and removed only NeoSense-owned binaries, unit,
  runtime and state; the fake NBFC binary, `/etc/nbfc/unrelated.conf` and
  `/usr/share/nbfc/configs/unrelated.json` remained; the group remained
  because a member existed.

The upgrade case was an in-place reinstall of the same 2.3.0 archive, not a
cross-version upgrade. It validates backup creation and replacement, but a
future versioned upgrade still needs its own real-host/isolated test.

## Cross-version upgrade fixture (2.2.0 -> 2.3.0)

A historical source commit, `2e17d9d` (version 2.2.0), was exported to a
temporary directory and built with the locked toolchain. Its old installer
always invoked Cargo, so the disposable test fixture supplied the built
`target/release` binaries plus a cargo shim; this is a test fixture, not a
published 2.2.0 release archive. The fixture SHA-256 was
`a67f3f225d279a829b63ee2929ffb3c0b87ac8d40733fd4cfc3b1b7490443edd`.

In the same Fedora 44/systemd 259 container with the fake NBFC backend:

- the old installer installed `neosense 2.2.0` and `neosensed 2.2.0`;
- the old supervisor started and the socket was available;
- a legacy `/var/lib/neosense/legacy-state` marker and unrelated
  `/etc/nbfc/upgrade-unrelated.conf` plus
  `/usr/share/nbfc/configs/upgrade-unrelated.json` were created;
- the current installer detected `2.2.0`, logged
  `Upgrading neosense 2.2.0 -> neosense 2.3.0`, created a backup, replaced
  both binaries/unit, preserved the legacy marker, and the restarted service
  reported healthy;
- backup binaries/unit hashes matched the old installed artifacts exactly;
- a second old install followed by an injected current
  `systemctl daemon-reload` failure exited 1, restored the 2.2.0 binaries and
  unit hashes, and left the old service active;
- current uninstall removed only NeoSense-owned binaries, unit, runtime and
  state; unrelated NBFC files and the fake NBFC binary remained.

The fixture is not a claim that an official 2.2.0 GitHub release existed. The
test validates the actual older source format, binaries, unit and installer
path in a disposable environment.

Upgrade behavior now also detects an active supervisor before installation.
After a successful file/unit replacement it restarts the service, waits for
`active`, the socket and IPC status, and rolls back plus restarts the previous
supervisor if verification fails. `--no-restart` is available when a controlled
manual restart is preferred. This was tested for 2.2.0 -> 2.3.0 and with an
injected first-restart failure.

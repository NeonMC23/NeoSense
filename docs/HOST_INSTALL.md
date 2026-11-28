# Real-host installation checklist

This checklist is for a Linux host where NeoSense should become a system
service. A genuine Fedora 44 KVM VM software-only validation was completed on
2026-11-18; see [`INSTALL.md`](INSTALL.md#real-fedora-44-vm-validation-2026-11-18).
That software-only VM test is not a substitute for this real-host checklist.
Nothing here performs a manual fan-speed test.

The current real machine is an Acer Nitro AN515-57 running CachyOS. Its
2026-11-28 setup, root-only NBFC patch, live actuator observations and
remaining limits are recorded in
[`CACHYOS_FINALIZATION.md`](CACHYOS_FINALIZATION.md). The older Nobara
deployment history below is retained as historical evidence.

For a new installation use the unified entry point in
[`INSTALL.md`](INSTALL.md):

```bash
sudo ./neosense.sh
```

It performs host/dependency/backend detection, delegates file installation and
rollback to `install.sh`, and finishes with a read-only verification. The rest
of this checklist documents the low-level installer and the recorded host
deployment history.

## Preflight

```bash
./neosense.sh detect
./neosense.sh deps
command -v nbfc && nbfc --version
systemctl is-active nbfc_service
neosense diagnose --json
sudo -n true
```

- `diagnose` must be read-only and must not report an unknown critical issue.
- If `sudo -n` fails, stop here and obtain an interactive authorization; do not
  use password workarounds.
- Do not continue if NBFC is in manual mode or its service is unhealthy.

## Install a release archive

```bash
sha256sum -c SHA256SUMS
tar -xzf neosense-<version>-<target>.tar.gz
cd neosense-<version>-<target>
sudo ./neosense.sh
```

The low-level file installer (`install.sh`, also invoked by `neosense.sh`):

- refuses to run without root unless `--dry-run` is used;
- creates the `neosense` group if absent;
- backs up existing binaries/unit under
  `/var/lib/neosense/backups/<timestamp>-<pid>/`;
- creates the supervisor-owned state directory
  `/var/lib/neosense` for persistent custom curves;
- installs binaries and the systemd unit;
- verifies both binary versions;
- runs `systemctl daemon-reload` and rolls back if it fails;
- does not start `neosensed` and does not write fan state.

`uninstall.sh` preserves `/var/lib/neosense/profiles.json` (user curves) and
only removes the generated state directory when no profile store exists. Use
`sudo ./neosense.sh uninstall` for the verified workflow.

A source checkout uses `sudo ./neosense.sh` as well; it checks the Rust
toolchain and builds the release binaries first. A release archive uses its
bundled `bin/` binaries and does not require Rust.

## Apply group membership to the session

```bash
sudo usermod -aG neosense "$USER"
# log out and back in, or in the current shell:
newgrp neosense
```

Verify without starting the service:

```bash
id
ls -ld /run/neosense
neosense service status --json
```

If the current session lacks the supplementary group, the expected state is
`permission_denied` with a group-session hint. `newgrp` only changes the current
shell; a fresh login is the durable fix.

## Start and validate

Only start the supervisor when the operator has authorized a service that can
return NBFC to automatic mode:

```bash
sudo systemctl enable --now neosensed
systemctl is-active neosensed
neosense service status --json
neosense diagnose --json
```

Expected socket state: `/run/neosense/neosensed.sock`, `root:neosense`, mode
`0660`; runtime directory `root:neosense`, mode `0750`; supervisor health
`true`.

Watchdog check: leave the service running longer than `WatchdogSec=10s` and
verify it remains active. Do not use a manual fan-speed test.

Stop and recovery tests can invoke the designed fail-safe path (`nbfc set -a`):

```bash
sudo systemctl stop neosensed
systemctl is-active neosensed || true
sudo systemctl start neosensed
```

A SIGKILL recovery test is deliberately destructive to the service process but
not to hardware; only perform it with authorization:

```bash
sudo systemctl kill -s KILL neosensed
sleep 3
systemctl is-active neosensed
systemctl show neosensed -p NRestarts -p MainPID
```

Inspect the journal for `READY`, `WATCHDOG`, `STOPPING` and
`ExecStopPost` evidence.

## Upgrade

```bash
sudo ./neosense.sh upgrade
neosense version
neosense service status --json
```

If the supervisor was already active, the installer restarts it, waits for
`READY`/socket/IPC, and rolls back and restarts the previous supervisor if the
restart fails. Use `sudo ./neosense.sh upgrade --no-restart` (or `install.sh --no-restart`) to defer the restart
manually. The shutdown fail-safe may return NBFC to automatic mode during a
restart. The installer creates a new backup before replacing files.

## Rollback an interrupted or bad upgrade

Backups are intentionally left readable by root:

```bash
sudo find /var/lib/neosense/backups -maxdepth 2 -type f
```

Restore the chosen backup manually:

```bash
backup=/var/lib/neosense/backups/<timestamp>-<pid>
sudo install -Dm755 "$backup/bin/neosense" /usr/local/bin/neosense
sudo install -Dm755 "$backup/bin/neosensed" /usr/local/bin/neosensed
sudo install -Dm644 "$backup/systemd/neosensed.service" /etc/systemd/system/neosensed.service
sudo systemctl daemon-reload
sudo systemctl restart neosensed
```

A SIGKILL during installation cannot be trapped by the installer. The backup
directory is the recovery source; verify its files before restoring.

## Uninstall

```bash
sudo ./uninstall.sh
```

The uninstaller stops the supervisor, removes only NeoSense-owned binaries,
unit and runtime state, preserves `profiles.json` (user curves), preserves NBFC
configuration, and keeps the `neosense` group when it still has members. Copy
any backup you want to keep before uninstalling. It does not alter fan settings
outside the supervisor's normal shutdown path.

## Current host status

The development host is an Acer Nitro AN515-57 running Nobara 44, kernel
`7.3.4-200.nobara.fc44.x86_64`.

### NBFC 0.5.4 with root-only access

On 2026-11-11 the patched NBFC 0.5.4 client/service pair was installed from the
reviewed package (SHA-256
`8c25705f5bd5ccc4aa635f998f3915e9b694fc0c9e3edff7f8b49754bfcb7c44`).

- `/etc/nbfc/access.json` is `0644 root:root` with
  `SocketMode 0600`, `SocketOwnerUid 0`, `SocketGroup root`,
  `AllowedClientUids [0]`, `AllowedClientGids []`;
- `/run/nbfc_service.socket` is a Unix socket, `0600 root:root`, no extended
  ACL; an ordinary user connection is denied by the kernel;
- the existing `nbfc_service` unit was preserved; the upstream 0.5.4 unit with
  `ExecStopPost=nbfc reset-ec` was not installed;
- the client/service pair both report `0.5.4`;
- root backup: `/var/backups/nbfc-neosense-20261111-144726`. A temporary
  user-space copy of 0.5.3 was used during the transition and has been removed.

Both NBFC channels remain in automatic mode throughout the integration.

### Why the CLI reported `connect(): Permission denied`

The root supervisor can and does connect to the `0600 root:root` socket: its
reported fan temperature changes on every poll. The misleading
`ERROR: nbfc: connect(): Permission denied` came from `neosense status`,
`neosense diagnose` and `neosense fan status`, which ran `nbfc status` **inside
the ordinary-user CLI process**. Under the old world-writable socket that
worked; under the root-only policy it is an expected denial, not a supervisor
failure.

Two source defects were repaired:

1. `src/runtime.rs` no longer spawns `nbfc`. The CLI/TUI build their
   `RuntimeView` from the supervisor's `status.get` IPC document. Backend
   state, capabilities, sensor sources and the socket inspection are the
   supervisor's; only unprivileged sysfs sensors are collected locally.
   `src/diagnostics.rs` consumes the same view, so diagnostics can no longer
   mistake a user-level denial for a backend outage.
2. The supervisor cached the NBFC client version for its entire lifetime. An
   in-place NBFC upgrade therefore left `protected_manual = false` until the
   supervisor restarted. `Daemon::refresh` now re-probes the version when the
   `nbfc_service` MainPID changes, when the cache ages out (60 s), or when no
   version is known; protected write gates always re-probe the live version
   and fail closed if it is unavailable.

### Acer read-only RPM telemetry (historical kernel 7.3.1-202)

The audited read-only `acer_wmi` candidate is active after the controlled
reboot:

- `srcversion 99563E2DB1E30D449538A29`
- decompressed module SHA-256
  `41b30ad16c1c8b126c430c0cd2a1c689edfb2dfea8ca8222af38a2fdd6084fa4`
- `hwmon6`, `name=acer`, `fan1_input`/`fan2_input` at `0444`
- no `pwm*`, no `platform_profile`
- observed read-only values: `Acer Fan 1` ~3488–4918 rpm,
  `Acer Fan 2` ~4918–6382 rpm

That hwmon path is no longer present after the 7.3.4 update. On 7.3.4 the
current EC candidates at `0x13/0x14` and `0x15/0x16` are provisional, unmapped
and never feedback. CPU/GPU physical identity and calibration remain
unverified.

### Earlier production build — `897e757` (deployed 2026-11-17 19:29)

The everyday-workflow build was deployed from the canonical source checkout
with the supported `install.sh` upgrade path:

- installed binaries match the verified release build:
  - `neosense` `323b1b756e933f850c13a32c80503a284c42e549dbf7dbde4861894643137f2a`
  - `neosensed` `16f17e35258150cc47634d1b9bbae710e89232d9ab06f6d4c21c8db62284cf84`
- installed unit `4cad6545…`, identical to `packaging/neosensed.service`;
- `neosensed` active/ready, `NRestarts=0`, watchdog advancing, socket
  `0660 root:neosense`;
- `nbfc_service` was not restarted or reconfigured (same PID, same start time,
  unchanged config hash);
- profiles, backup profiles and all validation JSONL files are hash-identical
  to the pre-deploy snapshot;
- no fan command was issued during deployment; both fans remained in their
  established automatic state;
- pre-deploy backup: `/var/backups/neosense-deploy-20261117-192902` with
  binaries, unit, state archive, snapshot and `rollback.sh`;
- installer backup: `/var/lib/neosense/backups/20261117-192948-1564552`.

The source branch has since received the final masthead-only identity,
release packaging work and release-audit fixes. On 2026-11-18 the development
host was updated to an earlier 2.4.0 candidate (commit `8e11a03`). On
2026-11-19 19:45–19:46 the host was updated again, outside this release mission,
to the published 2.4.0 release:

- `neosense` `021a55148aa0c36040b876468cbb20c91aafb873b34d1ae04ab8eab23e363b56`
- `neosensed` `908a8dcb10ee36b7058be280f16d00f8e776da4e9e1924a6130834cf274fade5`
- unit `dff15d3e36535f8c9b7a0fbc21c3c7c1c067163ffc9cfe39ade32c67558ba5b7`
  (`TimeoutStopSec=30s`)
- installer backup `/var/lib/neosense/backups/20261119-194602-2286770`

The installed binaries match the workspace release build. A read-only check
reported supervisor `healthy`, safety `safe_auto`, both fans automatic, zero
critical diagnostics and no recovery failure. NBFC remained untouched: same
configuration hash, PID and start time since 2026-11-14. Documentation and
packaging commits after that build do not change the binaries.

### Prepared controlled deployment (not executed by this mission)

Use this checklist for any further deployment or for another host. An active
supervisor is restarted by the installer through its orderly shutdown path,
which returns NBFC to automatic mode; the separate `OnFailure` fail-safe unit
is not started by a clean restart.

1. Verify the archive before use:
   `sha256sum -c SHA256SUMS`, inspect `BUILD-INFO` (commit, version, target),
   and run `./packaging/test-release-archive.sh <archive>`.
2. Record the pre-deployment state read-only: `neosense status --json`,
   `neosense diagnose --json`, `neosense service status --json`, current binary
   and unit hashes, and the NBFC configuration hash.
3. Create a root-only backup outside the installer's own directory, for
   example `/var/backups/neosense-deploy-<timestamp>/` containing both binaries,
   the unit, `profiles.json` and the validation evidence. Confirm it is
   readable before proceeding.
4. Install with `sudo ./neosense.sh install --yes --no-restart`, then restart
   `neosensed` explicitly and wait for `StatusText=NeoSense supervisor ready`.
5. Verify read-only: `neosense version`, `neosense service status`, socket
   ownership/mode, `neosense status --json`, `neosense diagnose --json`.
   Issue no fan, preset, profile or manual command.
6. Roll back by restoring both binaries and the unit from the backup,
   `systemctl daemon-reload`, restart `neosensed`, and repeat the read-only
   checks. The installer's own backup under `/var/lib/neosense/backups/` can be
   used if the external copy is unavailable.

Deployment remains a separate, explicitly authorized action.

### Historical production build — `2afe3ed` (deployed 2026-11-11 21:31)

The audited `2afe3ed` build was deployed from the reproducible archive
SHA-256 `20ba208d113c6b83061109caff39346e5f0fb2247aab80ad12ca8d233a49159a`:

- installed binaries are byte-identical to the archive:
  - `neosense` `3222d661b4c7fc34f3b1df53413683257efe0418692124ade288561f42ad58b5`
  - `neosensed` `b07187a15db502b55af9f930522229a315f0341deb2dc6c50a7d6e19d0d3ef4e`
- installed unit `4cad6545…`, matching the source and archive;
- supervisor PID 101395, active/ready, `NRestarts=0`, watchdog advancing;
- root-protected pre-deploy backup:
  `/var/lib/neosense/backups/deploy-2afe3ed-20261111-213114`
  with `ROLLBACK.sh` (`70a39949…`), old binaries (`9247a615…`/`8749364a…`),
  the old unit, profiles, NBFC selection/config and pre-deploy reports;
- installer backup: `/var/lib/neosense/backups/20261111-213114-101190`;
- NBFC PID 3815, `NRestarts=0`, socket `0600 root:root`; both fans automatic;
- persistent profiles and NBFC configuration hashes unchanged;
- the installed `neosense control readiness` reports `hardware_detected`,
  `automatic`, CPU fan eligible, GPU fan blocked by `@CPU`, physical identity/
  calibration/control unverified;
- `status.control`, `diagnose.control` and TUI Diagnostics expose the same
  readiness data;
- `sensors list/show/watch`, status, diagnostics, fan status, hardware identity
  and control readiness are supervisor-authoritative; `strace` shows no direct
  NBFC socket, no `nbfc` child process and no `nvidia-smi` child process;
- `hardware validate` reaches the supervisor IPC method, but the optional
  NBFC `rate-config` backend requires `acpiexec` (`acpica-tools`), which is not
  installed. It returns an actionable `analysis_unavailable` error; no fan
  write occurs and automatic control is unaffected.

The first deployment attempt passed installation and all readiness checks but
the post-check treated the missing optional `acpiexec` analysis tool as a hard
deployment failure, so the verified rollback restored the previous build. The
post-check was corrected to classify the missing optional tool as a limitation,
not a deployment failure; the retry deployed and passed every check.

The `2afe3ed` section above is retained as deployment history. Later builds
added per-fan readiness reasons, profile eligible/blocked fan reporting, the
offline `neosense calibration analyze` P1 analysis tool, the restored v1.0.1
control surface (`auto`, `manual`, `set cpu|gpu|both`, fixed presets) and the
current everyday TUI. The installed build is listed in the current-production
section above.

**2026-11-15 environment change (outside this task):** the host rebooted into
kernel `7.3.4-200.nobara.fc44.x86_64` and now runs stock `acer_wmi`
(srcversion `3B2CBCF7ACAF98B534919E6`) with no Acer hwmon fan inputs. The
previously audited read-only candidate (`99563E2D…`, kernel `7.3.1-202`) is no
longer loaded. NeoSense now reports `physical_feedback_available=false` and no
`rpm_feedback`; control readiness remains `hardware_detected` with the GPU
`@CPU` blocker. No kernel module, module parameter or firmware change was made
by this task. Restoring the audited candidate is a separate, authorized kernel
operation.

### Historical accuracy build (`724b615`)

The accuracy build was deployed on 2026-11-11 at 16:45 from the reproducible
artifact (commit `724b615`, SHA-256
`3dcc39f24b5d08e071658b78e177202157a7cb8d0c0276bc47522d2e10b5ccfe`):

- installed binaries are byte-identical to the artifact:
  - `neosense` `f2c837f76b04104c09af6042d9c440000fe94952883750fedcec022357e0d5a4`
  - `neosensed` `52e7029b6ce495ccbeffe8cc959e9dcc806366ece62fdba0db7ca20122594a74`
- the installed unit matches the artifact unit (`4cad6545…`);
- wrapper backup: `/var/backups/neosense-2.4.0-20261111-164519` (`0700
  root:root`), with `ROLLBACK.sh`;
- installer backup: `/var/lib/neosense/backups/20261111-164520-206924`;
- service active/running, `StatusText=NeoSense supervisor ready`,
  `NRestarts=0`, `Result=success`, `WatchdogUSec=10s`, watchdog advancing;
- the supervisor reports `NBFC 0.5.4`, `protected_manual=true`,
  `access_controlled=true`, `last_error=null`;
- IPC `/run/neosense/neosensed.sock`, `660 root:neosense`; StateDirectory
  `750 root:neosense`; profile store `600 root:neosense` and unchanged;
- ordinary-user `neosense status`, `diagnose`, `fan status` and
  `hardware identity` work over IPC; ordinary-user `nbfc status` is denied by
  the kernel (`0600 root:root`);
- that build detected the Acer RPM channels and reported
  `physical_feedback_available=true`; it predated the explicit
  fresh/trusted/identity fields and the feedback/regulation split;
- `hardware identity` reports `readback_range_source=write_range` with the
  effective `0..100` range for both fans, and `physical_identity_verified=false`.

The first deployment attempt installed correctly but the wrapper's 2-second
watchdog sample was too short and triggered an unnecessary automatic rollback;
the previous binaries were restored and verified. The check now samples for up
to 15 seconds. The retry completed and passed every validation above.

No manual fan target, EC write, NBFC configuration change, BIOS/firmware
change, thermal stress test or unrelated thermal-service change was performed.

Independent hardware instrumentation remains unavailable. Both logical channels
declare `@CPU`; the GPU logical channel may use an independent trusted NVIDIA
GPU temperature as a guard in current source. The AN515-57 configuration
disables the independent read scale that thirteen sibling Acer
Nitro/Predator configurations declare for the same `19/55` and `21/58`
registers; raw values are consistent with that scale, but the unit is not
proven. Current EC tach candidates are provisional and unmapped. Operator-
attested CPU→LEFT and GPU→RIGHT actuator response is recorded in
[`VALIDATION_RESULTS.md`](VALIDATION_RESULTS.md); independent RPM/airflow
calibration remains unavailable. See
[`HARDWARE.md`](HARDWARE.md) and
[`PHYSICAL_VALIDATION_PROTOCOL.md`](PHYSICAL_VALIDATION_PROTOCOL.md).

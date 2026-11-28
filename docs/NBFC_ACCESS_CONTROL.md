# NBFC access-control proposal

Status: implemented and installed on the development host (patched 0.5.4);
not submitted upstream. The patch and package are reproducible and the host
validation is recorded below.

The minimal root-only-socket portion used by the current CachyOS host is kept
in [`packaging/nbfc/`](../packaging/nbfc/README.md). The larger reviewed
configuration/peer-credential design below remains the suggested upstream
contract.

## Problem

NBFC-Linux creates its control socket in `src/server.c` with:

```c
bind(...);
chmod(NBFC_SOCKET_PATH, 0666);
```

The shipped systemd unit does not set socket ownership, mode or socket
activation. The upstream README states **Fan Control Rights: Any user**, so any
local process can send `set-fan-speed` and bypass a supervisor such as NeoSense.
This is present in 0.5.3, 0.5.4 and the inspected master commit `880087d`.

Setting the socket to `0660 root:neosense` is not sufficient when the
`neosense` group contains ordinary CLI users: those users can connect directly
to NBFC and bypass supervisor policy. NeoSense therefore rejects `0660
root:neosense` unless the group is verified to contain only the supervisor.

## Proposed minimal upstream change

Two independently useful controls:

### 1. Configurable socket ownership and mode

Add service configuration fields, for example:

```json
{
  "SocketMode": "0600",
  "SocketGroup": "root"
}
```

or equivalent command-line options. During `Server_Init`:

1. create and bind the socket;
2. resolve the configured group;
3. `chown(NBFC_SOCKET_PATH, 0, configured_gid)`;
4. `chmod(NBFC_SOCKET_PATH, configured_mode)`.

The operation must be applied after every bind, so restart and reboot are
covered. Package upgrades must preserve the configuration file. Invalid mode
or unresolvable group must abort startup rather than silently falling back to
`0666`.

Recommended secure default for supervisor deployments: `0600 root:root`.
For package compatibility, a transitional default may remain `0666`, but
NeoSense must then continue to refuse manual hardware control.

### 2. Peer-credential authorization on control commands

In `Server_Command_Set_Fan` and any future reset/EC command, obtain the peer
credentials with `SO_PEERCRED`:

```c
struct ucred cred;
socklen_t len = sizeof(cred);
getsockopt(socket, SOL_SOCKET, SO_PEERCRED, &cred, &len);
```

Allow only configured UIDs or members of a configured dedicated group.
Suggested policy:

- `status` may remain readable to all local users;
- `set-fan-speed`, `reset-ec` and other control commands require root or an
  explicitly configured authorized UID/group;
- reject by default if the peer identity cannot be obtained;
- do not infer authorization from socket mode alone.

Current master uses `SO_PEERCRED` only for suspend/resume, not for fan commands.

## Why not implement a NeoSense proxy now?

A privileged proxy would be a second root/near-root service with its own
protocol, lifecycle, restart and authentication surface. It cannot make an
unrestricted NBFC socket safe for other clients; those clients can still connect
to NBFC directly. It is justified only if NBFC cannot be changed **and** the
proxy can stop other clients from reaching NBFC, which requires the same access
control change. It is not a substitute for upstream enforcement.

## Validation required for the upstream change

- Fresh install, upgrade, restart and reboot preserve the configured mode and
  ownership.
- `0666` is impossible under a secure configuration.
- `0660` with a dedicated group containing only the supervisor permits the
  supervisor and rejects an ordinary user.
- `0600 root:root` rejects an ordinary user and permits root.
- Missing peer credentials fail closed.
- `status` remains available read-only if intended.
- Existing NBFC clients and package service lifecycle are tested.
- NeoSense's capability gate can then be re-evaluated against the real backend.

## Isolated patch prepared for review

Bases verified independently:

- upstream tag `0.5.4`, commit `9da010d6a2e8351bdf6900d6c3643f1e742af936`;
- current upstream master `880087d` (which adds suspend/resume).

The review patches and source trees were temporary local artifacts outside this
repository. They are not retained, shipped or required to build NeoSense; the
installed host service described in `HOST_INSTALL.md` remains the deployed
artifact. Both patched trees built with `make src/nbfc_service` and passed the
isolated access-control test at review time.

Changes:

- `src/access_control.c`, `src/access_control.h`: strict JSON loader, octal
  mode parser, group resolution, owner/mode application and verification,
  peer-credential authorization with UID/GID allowlists. Supplementary groups
  are obtained from the peer process with Linux `SO_PEERGROUPS` (not from the
  daemon's own groups and not reconstructed from account policy). If
  `SO_PEERGROUPS` is unavailable while a GID allowlist is configured,
  authorization fails closed.
- The trusted configuration loader uses `O_NOFOLLOW`, requires a regular
  root-owned file with no group/world write bits, and requires a root-owned,
  non-group/world-writable parent directory. Duplicate fields and oversized
  files are rejected. A test-only unchecked loader is compiled only under
  `NBFC_TEST`.
- `src/server.c`: loads the access configuration before socket creation;
  creates the socket under `umask(0077)`; applies and verifies the configured
  ownership/mode before `listen()`; authorizes `set-fan-speed` before dispatch.
  The master port also authorizes suspend/resume before dispatch. Socket state
  tracks whether this instance successfully bound, so a failed second instance
  cannot unlink the running instance's socket.
- `tests/access_control_test.c`, `tests/run-access-control.sh`: secure defaults,
  malformed/duplicate/oversized configuration, untrusted config path rejection,
  owner/mode verification, root/ordinary/allowlisted identities, actual
  supplementary groups, concurrent endpoints and denial before command
  execution. Separate UIDs/GIDs and real NSS users cannot be created in the
  unprivileged test environment; those cases are exercised with explicit
  credential inputs rather than claimed as process-level tests.
- `src/nbfc.h`: default `/etc/nbfc/access.json` path, overridable with
  `NBFC_ACCESS_CONFIG`.
- `src/build.c`, `Makefile.in`: build integration.
- `tests/access_control_test.c`, `tests/run-access-control.sh`: isolated
  parser, ownership, peer-credential and denial tests.

Build result: `make src/nbfc_service` succeeds. Isolated test result:
`access-control tests: OK`.

Missing access configuration uses the secure defaults
`0600 root:root`, root-only control. Malformed configuration aborts startup.
Root remains inside the administrative trust boundary.

## NeoSense integration contract

For the current root supervisor and the ordinary CLI user in `neosense`, the
recommended NBFC configuration is:

```json
{
  "SocketMode": "0600",
  "SocketOwnerUid": 0,
  "SocketGroup": "root",
  "AllowedClientUids": [0],
  "AllowedClientGids": []
}
```

Expected result:

- NeoSense supervisor (UID 0) can connect and control;
- ordinary CLI/TUI users cannot connect to NBFC directly;
- `nbfc status` as an ordinary user fails at connect time;
- root/admin processes remain inside the trust boundary;
- no `neosense` group access is granted;
- NeoSense classifies `0600 root:root` with a root supervisor as
  access-controlled, while `0660 root:neosense` remains rejected.

The configuration is read on every NBFC service start, so it survives restart
and reboot. Packaging must preserve `/etc/nbfc/access.json` across upgrades.
Malformed configuration must fail startup rather than fall back to `0666`.

Verification after deployment:

```bash
stat -c '%a %U:%G' /run/nbfc_service.socket
# expect 600 root:root

nbfc status              # as ordinary user: connection denied
sudo nbfc status         # as root: works
```

No privileged proxy is required or recommended. The patch keeps NBFC as the
device-control backend and NeoSense as the policy authority.

## Supervisor-only client model

The secure socket changes who may be a client. With `0600 root:root`, only the
root supervisor may connect; the CLI and TUI must not attempt a direct NBFC
connection.

`neosense status`, `neosense diagnose` and `neosense fan status` previously
spawned `nbfc status` in the ordinary-user CLI process. That worked only while
the socket was world-writable. Under the root-only policy it produces an
expected kernel denial:

```text
ERROR: nbfc: connect(): Permission denied: /var/run/nbfc_service.socket
```

Reporting that as "the supervisor cannot reach NBFC" is wrong. The repaired
CLI builds its runtime view from the supervisor's `status.get` IPC document,
including backend version, capabilities, fan status, sensor sources and the
supervisor's own socket inspection. Diagnostics consume the same view, so a
user-level denial can no longer be attributed to the supervisor.

The offline administrative helpers `nbfc config -l`, `nbfc sensors show` and
`nbfc rate-config` do not need the service socket and remain usable by an
ordinary user. `nbfc set` and direct `nbfc status` do require it and are
expected to fail for non-root users.

A second defect mattered after an in-place upgrade: the supervisor cached the
client version for its whole lifetime, so `protected_manual` stayed `false`
until a supervisor restart. The supervisor now re-probes the version when the
`nbfc_service` MainPID changes (the upgrade restarts the service), when the
cache ages out, or when no version is known. Write gates always re-probe the
live version and fail closed.

**Post-deployment validation (2026-11-11 21:31):** the production build
(commit `2afe3ed`) is installed and the supervisor reports `NBFC 0.5.4`,
`protected_manual=true`, `access_controlled=true`, socket `600 root:root`.
`neosense status`, `sensors list`, `diagnose`, `control readiness`, `hardware
identity` and `fan status` succeed over IPC as an ordinary user with no `nbfc`
or `nvidia-smi` executable on `PATH` (strace: supervisor socket only). An
ordinary-user `nbfc status` still fails at connect time. The pre-deploy backup
is `/var/lib/neosense/backups/deploy-2afe3ed-20261111-213114` with
`ROLLBACK.sh`. The older accuracy-build backup
`/var/backups/neosense-2.4.0-20261111-164519` remains preserved.

## Reproducible integration package

A self-contained review package was assembled outside the repository at review
time (SHA-256 `8c25705f5bd5ccc4aa635f998f3915e9b694fc0c9e3edff7f8b49754bfcb7c44`).
It is not retained or shipped with NeoSense. It contained:

- exact upstream `0.5.4` source archive;
- the reviewed patch;
- apply/build/test/verify/install/rollback scripts;
- `0600 root:root` access configuration example;
- generated systemd unit;
- installation manifest and provenance;
- built `nbfc`, `nbfc_service`, `ec_probe`;
- per-file `SHA256SUMS`.

Two clean builds produced identical binary hashes; two package archives
produced the same SHA-256. The package was installed on the host on
2026-11-11 (`/var/backups/nbfc-neosense-20261111-144726` is the rollback
source). The installer verifies the package and both fans' automatic state,
refuses a differing existing access configuration, backs up binaries/unit/
config/status metadata, stops the old service with the old client, installs the
matched 0.5.4 pair, preserves the existing systemd unit by default, verifies
mode `0600 root:root`, performs a real unprivileged denial check when `setpriv`
is available, and rolls back on failure. The upstream 0.5.4 unit's
`ExecStopPost=nbfc reset-ec` is not installed by default because it is an EC
operation requiring separate authorization.

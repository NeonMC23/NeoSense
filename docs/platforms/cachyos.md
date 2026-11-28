# CachyOS finalization record (2026-11-28)

This record covers the real-host finalization of NeoSense 2.4.0 on the Acer
Nitro AN515-57 running CachyOS, kernel `7.3.6-1-cachyos`, systemd 262. It
separates software tests, system tests and physical hardware observations.

## Initial state

- `/usr/local/bin/neosense` and `/usr/local/bin/neosensed` matched the
  repository release build byte-for-byte.
- `neosensed.service` existed but was disabled and inactive.
- `nbfc-linux-git 0.5.4-1` was installed, but:
  - `/etc/nbfc/nbfc.json` did not exist;
  - `nbfc_service` was inactive;
  - `/run/nbfc_service.socket` did not exist;
  - `/etc/nbfc` was empty.
- The `neosense` group existed and contained `neon`, but the already-running
  login session did not inherit the supplementary group.
- The NeoSense diagnostics therefore reported NBFC unavailable, logical-only fan
  identity and a blocked manual path.

## NBFC configuration

`nbfc config -s "Acer Nitro AN515-57"` selected the shipped profile. The GPU
logical fan was then mapped to the real NVIDIA sensor group:

```bash
sudo nbfc sensors set -f 1 -s @GPU
```

Resulting `/etc/nbfc/nbfc.json`:

```json
{
  "SelectedConfigId": "Acer Nitro AN515-57",
  "FanTemperatureSources": [
    {
      "FanIndex": 1,
      "Sensors": [
        "@GPU"
      ]
    }
  ]
}
```

`nbfc sensors show` confirmed `#0 CPU fan -> @CPU` and `#1 GPU fan -> @GPU
(service config)`. NBFC reads the NVIDIA temperature through `nvidia-ml`.

The selected profile uses the AN515 family register convention:

| Logical fan | Read word | Write word | Manual EC mode register/value | Reset mode |
|---|---:|---:|---|---|
| CPU fan | 19 (`0x13`) | 55 (`0x37`) | `0x22 = 0x0c` | `0x22 = 0x04` |
| GPU fan | 21 (`0x15`) | 58 (`0x3a`) | `0x21 = 0x30` | `0x21 = 0x10` |

It also writes `0x03 = 0x11` at initialization and `0x03 = 0x00` on reset. The
profile's `ReadWriteWords: true` means the target is written as a 16-bit word;
the upper byte (`0x38`/`0x3b`) was already zero on this EC and is written as
zero.

The profile keeps `IndependentReadMinMaxValues=false` and
`MinSpeedValueRead=MaxSpeedValueRead=0`. NBFC therefore compares the raw 16-bit
tach word against the `0..100` write range and clamps. The resulting
`CurrentSpeed=100%` is a clamp artifact, not a measurement. This is reported by
`neosense hardware identity` and `neosense diagnose`; it is **not** hidden.

## NBFC socket access control

Upstream NBFC 0.5.4 creates `/run/nbfc_service.socket` with mode `0666`.
NeoSense correctly refuses manual control in that state. The minimal patch in
`packaging/nbfc/0001-access-controlled-socket.patch` was built against upstream
tag `0.5.4` (commit `9da010d`) and installed over the distribution binaries.

Verified result:

```text
/run/nbfc_service.socket  socket 600 root:root
ordinary-user nbfc status -> connect(): Permission denied
root supervisor            -> status and control available
```

Backups of the distribution binaries from before this replacement are under
`/var/backups/neosense-cachyos-nbfc-*` and
`/var/backups/neosense-cachyos-*`.

The patch is version-specific. After an NBFC package upgrade, reapply it to the
new exact upstream version; otherwise NeoSense will correctly classify the
socket as unprotected and block manual control again.

## EC backend

`ec_sys` is used with write support:

```text
/sys/module/ec_sys/parameters/write_support = Y
NBFC: Using "ec_sys" as EmbeddedControllerType
NeoSense: EC backend ec_sys (verified) from NBFC pid descriptor
```

The supervisor reads the same `/sys/kernel/debug/ec/ec0/io` image for its
provisional tach channels. No `acpi_call` module or ACPI write path is used.

## Systemd lifecycle

Installed units:

- `nbfc_service.service`: enabled, `Wants`/`After` target for NeoSense.
- `neosensed.service`: enabled, `Type=notify`, watchdog, root supervisor,
  `Wants=nbfc_service.service`, `After=nbfc_service.service`,
  `OnFailure=neosensed-failsafe.service`.
- `neosensed-failsafe.service`: `Type=oneshot`, runs
  `neosensed --fail-safe` only when the supervisor unit fails.

There is no `ExecStopPost` on `neosensed.service`. A clean stop or restart
therefore does not add a hardware write. This is a change from the 2.4.0
release unit and is covered by the repository tests.

Verified on the real host:

| Test | Result |
|---|---|
| `systemctl start neosensed` with NBFC stopped | `Wants` started `nbfc_service`; both became active |
| clean `systemctl stop neosensed` | supervisor inactive; fail-safe unit did not run |
| clean `systemctl restart neosensed` | supervisor active; fail-safe unit did not run |
| set CPU 30%, then `SIGKILL` supervisor | `OnFailure` ran fail-safe, NBFC returned to automatic, supervisor restarted |
| socket after NBFC restart | `600 root:root` |
| boot enablement | `nbfc_service` and `neosensed` both enabled |
| real-host uninstall | removed NeoSense binaries/units, stopped the supervisor, preserved `/etc/nbfc/nbfc.json`, NBFC service and user state backups |
| real-host reinstall | fresh install, both units installed, supervisor enabled/started, manual path eligible again |

The existing NBFC unit still has `ExecStopPost=/usr/bin/nbfc reset-ec`. A
deliberate `systemctl stop nbfc_service` resets the EC (`0x03=0x00`,
`0x22=0x04`, `0x21=0x10`, fan targets 50%). NBFC's own clean shutdown already
performs this reset; the unit executes it a second time. It did **not** run
during a NeoSense clean stop. It remains in place as an explicit NBFC
administrative reset; it is not part of the NeoSense stop path.

## Physical actuator observations

All tests were performed with the supervisor's policy gate and explicit `--yes`.
Temperatures were sampled throughout; no test exceeded the manual ceiling.
The EC words below are read from `0x13/0x14` (channel 0) and `0x15/0x16`
(channel 1), assembled as `(high << 8) | low`. They are provisional hardware
words, **not independently calibrated RPM**.

### CPU logical fan

| Requested target | EC `0x37` | Channel 0 word | Channel 1 word |
|---:|---:|---:|---:|
| automatic (about 35%) | 35 | 3370 | 3529 |
| 30% | 30 | 3370 | 3529 |
| 50% | 50 | 4109 | 3529 |
| 75% | 75 | 4838 | 3529 |
| 100% | 100 | 5882 | 3529 |
| back to automatic | 35 -> 20 | 5882 -> 2941 after settling | 3529 |

### GPU logical fan

| Requested target | EC `0x3a` | Channel 0 word | Channel 1 word |
|---:|---:|---:|---:|
| automatic (about 28%) | 28 | 2941 | 3529 |
| 30% | 30 | 2941 | 4054-4109 |
| 50% | 50 | 2941 | 5000-5084 |
| 75% | 75 | 2970 | 5882-6000 |
| 100% | 100 | 2941 | 7317 |
| back to automatic | 28 | 2941 | 3529 |

Interpretation:

- Writing one target register changes only its own EC tach channel. The other
  channel remains stable.
- The response is monotonic with the requested target and returns after
  automatic recovery.
- This establishes independent **logical** actuator channels and a real
  physical response. It does not establish which chassis side each channel
  drives, and it does not calibrate the EC word to RPM.
- No `fan validate` operator attestation was recorded in this session. The
  status therefore remains `hardware unvalidated` / `physical control not
  validated`, even though manual control is operational.

## Presets and profiles

- `preset apply balanced` wrote CPU/GPU 60%; both targets were confirmed and
  channel words moved to 4477/5454. `fan auto` restored the software curve.
- `profile apply balanced` activated closed-loop regulation; targets settled
  around 34%/33% and channel words around 3333/4054. `profile clear` stopped
  regulation and confirmed automatic mode.

## Permissions and normal user access

- `/run/neosense` is `root:neosense 0750`; the supervisor socket is
  `root:neosense 0660`.
- `neon` is a member of `neosense` in `/etc/group`.
- A fresh login (`runuser -l neon`) can run `neosense status`, `sensors list`,
  `diagnose`, presets and manual commands without `sudo` or `nbfc` access.
- The already-running graphical session predates the group membership and must
  log out/in (or reboot) once for its processes to inherit the group.
- `neosense.sh verify` as root reports `READY_WITH_LIMITATIONS` (exit 6), not
  `READY`, because independent RPM calibration and chassis-side identity are
  still unverified. Manual control is nevertheless eligible and physically
  responds.

## Remaining limits (not presented as resolved)

1. **EC read scale.** The upstream AN515-57 profile has no independent read
   range. NBFC clamps raw words and reports `CurrentSpeed=100%`. This is shown as
   a warning. No invented scale was substituted.
2. **Independent RPM.** The EC tach words are plausible and respond correctly,
   but no independent tachometer or calibrated unit was used. They remain
   `Trust::Provisional`, `usable_for_feedback=false`,
   `usable_for_regulation=false`.
3. **Physical identity.** CPU→channel 0 and GPU→channel 1 are established by
   register, sensor and actuator response. The chassis-side airflow mapping
   (LEFT/RIGHT) was not independently observed in this session.
4. **NBFC patch maintenance.** The root-only socket patch must be reapplied after
   an NBFC upgrade.
5. **NBFC reset-on-stop.** An explicit NBFC stop still performs the upstream
   reset. It is not triggered by a NeoSense clean stop.

## Useful verification commands

```bash
neosense status
neosense diagnose
neosense hardware identity
neosense control readiness
neosense preset apply balanced --yes
neosense fan set cpu 50 --yes
neosense fan auto
systemctl status neosensed nbfc_service
stat -c '%a %U:%G' /run/nbfc_service.socket /run/neosense/neosensed.sock
journalctl -u neosensed -u nbfc_service -b --no-pager
```

## Rollback

The original NBFC binaries and the pre-NeoSense unit are in the timestamped
`/var/backups/neosense-cachyos-*` directories. To revert the NBFC binary patch:

```bash
sudo install -m755 /var/backups/neosense-cachyos-nbfc-<stamp>/nbfc /usr/bin/nbfc
sudo install -m755 /var/backups/neosense-cachyos-nbfc-<stamp>/nbfc_service /usr/bin/nbfc_service
sudo install -m755 /var/backups/neosense-cachyos-nbfc-<stamp>/ec_probe /usr/bin/ec_probe
sudo systemctl restart nbfc_service
```

`/etc/nbfc/nbfc.json` is preserved by the NeoSense uninstaller; remove it
manually only if a full NBFC reset is intended.

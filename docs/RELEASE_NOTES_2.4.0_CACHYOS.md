# NeoSense 2.4.0 — CachyOS Support

Tag: `v2.4.0+cachyos.1`

This is a platform-support release on top of NeoSense 2.4.0. It records and
ships the changes needed to use NeoSense with a root-only NBFC 0.5.4 backend on
CachyOS. It does **not** replace the `v2.4.0` tag or claim universal CachyOS
hardware validation.

## Validated host

- Acer Nitro AN515-57, BIOS V1.17
- Intel Core i5-11400H, NVIDIA GeForce RTX 3050 Laptop
- CachyOS, kernel `7.3.6-1-cachyos`, systemd 262
- NBFC 0.5.4 with the embedded-controller `ec_sys` backend

The result is specific to this machine and this NBFC/EC profile. A different
CachyOS laptop still needs its own NBFC profile, sensor mapping and physical
checks.

## What is included

- **CachyOS/NBFC integration.** The selected `Acer Nitro AN515-57` profile uses
  CPU registers `read=19/write=55` and GPU registers `read=21/write=58`. The
  GPU logical fan is mapped to the real NVIDIA sensor group with
  `nbfc sensors set -f 1 -s @GPU`.
- **Root-only NBFC socket.** A minimal 0.5.4 patch creates
  `/run/nbfc_service.socket` as `0600 root:root` under `umask 0077`, so an
  ordinary local process cannot bypass the NeoSense supervisor.
- **EC backend evidence.** `ec_sys` is loaded with write support and the
  NeoSense supervisor verifies the open-process descriptor.
- **CPU and GPU manual control.** Individual logical channels were exercised at
  low, intermediate and high targets; each target changed only its own EC
  tachometer channel and the response was monotonic.
- **Presets and thermal profiles.** Fixed presets and the `balanced`
  closed-loop profile were applied and cleared back to automatic.
- **systemd lifecycle.** The supervisor is enabled at boot, `Wants`/`After`
  starts NBFC, and the watchdog is active. Clean stop/restart does not perform
  an extra stop-time EC write. A separate `neosensed-failsafe.service` runs
  `neosensed --fail-safe` only when the supervisor unit fails; a real `SIGKILL`
  was recovered to automatic mode.
- **Install/update/uninstall.** A real-host uninstall preserved NBFC and its
  configuration; a fresh reinstall restored the supervisor and manual path.
- **Documentation.** See
  [`docs/platforms/cachyos.md`](platforms/cachyos.md) and
  [`packaging/nbfc/README.md`](../packaging/nbfc/README.md).

## Evidence summary

The EC words are provisional hardware words, not an independent RPM
calibration. Observed response:

| Requested | CPU channel 0 | GPU channel 1 |
|---:|---:|---:|
| CPU 50% | 4109 | 3529 (unchanged) |
| CPU 75% | 4838 | 3529 (unchanged) |
| CPU 100% | 5882 | 3529 (unchanged) |
| GPU 50% | 2941 (unchanged) | 5000–5084 |
| GPU 75% | 2970 (unchanged) | 5882–6000 |
| GPU 100% | 2941 (unchanged) | 7317 |

Automatic recovery returned both channels to their idle range. CPU/GPU
temperatures stayed around 47–55 °C during these bounded tests.

## Installation and upgrade notes

1. Install the release archive or the repository version.
2. Ensure the `neosense` group exists and your user is a member; log out and
   back in once so the session inherits the group.
3. Install/select the NBFC profile and the GPU sensor mapping described in
   [`docs/platforms/cachyos.md`](platforms/cachyos.md).
4. Apply the root-only NBFC patch. Upstream NBFC 0.5.4 still creates a `0666`
   socket; without the patch NeoSense correctly refuses manual control.
5. Enable/start `nbfc_service` and `neosensed`.

After an NBFC package upgrade, reapply the patch to the exact new NBFC version.
The patch is version-specific and is not installed by the NeoSense installer.

## Honest limitations

- EC percentage/readback is **not** independent RPM calibration. The AN515-57
  profile omits an independent read scale, so NBFC clamps raw words and may
  report `CurrentSpeed=100%`.
- The left/right chassis-side identity of CPU/GPU fan channels was not
  independently established. Register, sensor and actuator evidence identifies
  the logical channels, not the physical airflow path.
- Independent airflow/RPM instrumentation was not used. The NeoSense status
  therefore remains `hardware unvalidated` / `physical control not validated`
  even though manual control is operational.
- A deliberate `systemctl stop nbfc_service` still performs the upstream EC
  reset (`ExecStopPost=nbfc reset-ec`). This is not triggered by a clean
  NeoSense stop.
- This release is not a blanket compatibility claim for all CachyOS systems.

## Assets

- `neosense-2.4.0-x86_64-unknown-linux-gnu.tar.gz`
- `SHA256SUMS`

The archive is built from the release commit and includes the CachyOS
platform documentation and the NBFC patch.

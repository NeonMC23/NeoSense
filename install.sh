#!/usr/bin/env bash
# NeoSense installer — install prebuilt release binaries or build from source,
# create the service group and install the systemd unit. It never starts an
# inactive supervisor; an already-running supervisor is restarted and verified
# after a successful upgrade unless --no-restart is supplied.
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
cd "${SCRIPT_DIR}"

PREFIX="${NEOSENSE_PREFIX:-/usr/local}"
SYSTEMD_DIR="${NEOSENSE_SYSTEMD_DIR:-/etc/systemd/system}"
GROUP="${NEOSENSE_GROUP:-neosense}"
RUNTIME_DIR="${NEOSENSE_RUNTIME_DIR:-/run/neosense}"
STATE_DIR="${NEOSENSE_STATE_DIR:-/var/lib/neosense}"
DRY_RUN=0
NO_RESTART=0

for arg in "$@"; do
    case "${arg}" in
        -h|--help)
            printf 'Usage: %s [options]\n\n' "$0"
            printf 'Installs NeoSense from a release archive or source checkout.\n'
            printf 'This is the low-level file installer. For host/dependency detection\n'
            printf 'use ./neosense.sh.\n\n'
            printf 'Options:\n'
            printf '  --dry-run          Print the plan without changing the system\n'
            printf '  --no-restart       Do not restart an already-running supervisor\n'
            printf '  --prefix=PATH      Install prefix (default: /usr/local)\n'
            printf '  --systemd-dir=PATH systemd unit directory (default: /etc/systemd/system)\n'
            printf '  --group=NAME       Service group (default: neosense)\n'
            printf '\nThe --runtime-dir/--state-dir overrides are reserved for isolated tests\n'
            printf 'and require NEOSENSE_SKIP_SYSTEMCTL=1 because the systemd unit owns\n'
            printf '/run/neosense and /var/lib/neosense.\n'
            exit 0
            ;;
        --dry-run) DRY_RUN=1 ;;
        --no-restart) NO_RESTART=1 ;;
        --prefix=*) PREFIX="${arg#*=}" ;;
        --systemd-dir=*) SYSTEMD_DIR="${arg#*=}" ;;
        --group=*) GROUP="${arg#*=}" ;;
        --runtime-dir=*) RUNTIME_DIR="${arg#*=}" ;;
        --state-dir=*) STATE_DIR="${arg#*=}" ;;
        *)
            printf 'Unknown option: %s\n' "${arg}" >&2
            exit 2
            ;;
    esac
done

COLOR_RESET='\033[0m'
COLOR_BOLD='\033[1m'
COLOR_GREEN='\033[32m'
COLOR_RED='\033[31m'
COLOR_CYAN='\033[36m'

log_info() { printf '%b[INFO]%b %s\n' "${COLOR_CYAN}" "${COLOR_RESET}" "$1"; }
log_success() { printf '%b[OK]%b %s\n' "${COLOR_GREEN}" "${COLOR_RESET}" "$1"; }
log_error() { printf '%b[ERROR]%b %s\n' "${COLOR_RED}" "${COLOR_RESET}" "$1" >&2; }

# Boolean test switches are consumed with `[ ... -eq 1 ]`; a non-numeric value
# would silently skip safety gates. Reject it before doing anything.
validate_boolean() {
    case "$2" in
        0|1) ;;
        *)
            log_error "Invalid ${1} value '$2': expected 0 or 1."
            exit 2
            ;;
    esac
}

validate_boolean NEOSENSE_SKIP_SYSTEMCTL "${NEOSENSE_SKIP_SYSTEMCTL:-0}"
validate_boolean NEOSENSE_ALLOW_CUSTOM_DIRS "${NEOSENSE_ALLOW_CUSTOM_DIRS:-0}"

run() {
    if [ "${DRY_RUN}" -eq 1 ]; then
        printf '+'
        printf ' %q' "$@"
        printf '\n'
        return 0
    fi
    "$@"
}

safe_absolute_path() {
    local path="$1"
    [ -n "${path}" ] && [ "${path}" != "/" ] || return 1
    case "${path}" in
        /*) ;;
        *) return 1 ;;
    esac
    case "${path}/" in
        *"/../"*|*"/./"*|*"//"*) return 1 ;;
    esac
    return 0
}

# Runtime and state directories are created with install(1) and removed with
# rm(1). Refuse standard system directories so a mistyped override cannot
# chmod, chown or delete a host directory.
safe_dedicated_path() {
    local path="$1"
    safe_absolute_path "${path}" || return 1
    case "${path}" in
        /bin|/boot|/dev|/etc|/home|/lib|/lib32|/lib64|/media|/mnt|/opt|/proc|/root|/run|/sbin|/srv|/sys|/tmp|/usr|/usr/bin|/usr/lib|/usr/lib32|/usr/lib64|/usr/local|/usr/local/bin|/usr/local/sbin|/usr/local/share|/usr/sbin|/usr/share|/var|/var/cache|/var/lib|/var/log|/var/run|/var/spool|/var/tmp|/etc/systemd|/etc/systemd/system)
            return 1 ;;
    esac
    return 0
}

if ! [[ "${GROUP}" =~ ^[a-z_][a-z0-9_-]*$ ]]; then
    log_error "Invalid group name: ${GROUP}"
    exit 2
fi
if ! safe_absolute_path "${PREFIX}" || ! safe_absolute_path "${SYSTEMD_DIR}" || ! safe_absolute_path "${RUNTIME_DIR}" || ! safe_absolute_path "${STATE_DIR}"; then
    log_error "PREFIX, SYSTEMD_DIR, RUNTIME_DIR and STATE_DIR must be safe absolute paths (not /, ., .. or empty)."
    exit 2
fi
if ! safe_dedicated_path "${RUNTIME_DIR}" || ! safe_dedicated_path "${STATE_DIR}"; then
    log_error "Refusing to use a system directory as RUNTIME_DIR or STATE_DIR: ${RUNTIME_DIR} / ${STATE_DIR}"
    log_error "Use a dedicated NeoSense directory such as /run/neosense and /var/lib/neosense."
    exit 2
fi
case "${PREFIX}${SYSTEMD_DIR}${RUNTIME_DIR}${STATE_DIR}" in
    *'#'*|*'&'*) log_error "Paths must not contain # or &."; exit 2 ;;
esac

if [ "${DRY_RUN}" -ne 1 ] && [ "$(id -u)" -ne 0 ]; then
    log_error "Run this script with sudo: sudo ./install.sh"
    exit 1
fi
if [ "${DRY_RUN}" -ne 1 ] && [ "${NEOSENSE_SKIP_SYSTEMCTL:-0}" -ne 1 ] \
    && [ "${NEOSENSE_ALLOW_CUSTOM_DIRS:-0}" -ne 1 ] \
    && { [ "${RUNTIME_DIR}" != "/run/neosense" ] || [ "${STATE_DIR}" != "/var/lib/neosense" ]; }; then
    log_error "Custom runtime/state directories are only supported for isolated tests."
    log_error "The systemd unit owns /run/neosense and /var/lib/neosense; set NEOSENSE_SKIP_SYSTEMCTL=1 for test installs."
    exit 2
fi

SERVICE_WAS_ACTIVE=0
if [ "${DRY_RUN}" -ne 1 ] && [ "${NEOSENSE_SKIP_SYSTEMCTL:-0}" -eq 0 ] && command -v systemctl >/dev/null 2>&1; then
    if systemctl is-active --quiet neosensed 2>/dev/null; then
        SERVICE_WAS_ACTIVE=1
    fi
fi

if [ "${DRY_RUN}" -eq 1 ]; then
    log_info "Dry-run: no system changes."
else
    if getent group "${GROUP}" >/dev/null 2>&1; then
        log_info "System group already exists: ${GROUP}"
    else
        log_info "Creating system group: ${GROUP}"
        run groupadd --system "${GROUP}"
    fi
fi

PREBUILT_DIR="${SCRIPT_DIR}/bin"
if [ -x "${PREBUILT_DIR}/neosense" ] && [ -x "${PREBUILT_DIR}/neosensed" ]; then
    BINARY_DIR="${PREBUILT_DIR}"
    if [ "${DRY_RUN}" -ne 1 ]; then
        log_info "Using prebuilt release binaries."
    fi
elif [ -f "${SCRIPT_DIR}/Cargo.toml" ]; then
    BINARY_DIR="${SCRIPT_DIR}/target/release"
    CARGO_BIN="$(command -v cargo || true)"
    if [ -z "${CARGO_BIN}" ] && [ -n "${SUDO_USER:-}" ] && [ "${SUDO_USER}" != "root" ]; then
        CARGO_BIN="$(sudo -u "${SUDO_USER}" -H bash -lc 'command -v cargo' 2>/dev/null || true)"
    fi

    if [ "${DRY_RUN}" -ne 1 ]; then
        if [ -z "${CARGO_BIN}" ]; then
            log_error "Rust/Cargo is required for a source install."
            log_error "Install rustup or use the release archive with prebuilt binaries."
            exit 1
        fi

        log_info "Building NeoSense (release)…"
        if [ -n "${SUDO_USER:-}" ] && [ "${SUDO_USER}" != "root" ]; then
            sudo -u "${SUDO_USER}" -H bash -lc "cd '${SCRIPT_DIR}' && '${CARGO_BIN}' build --release --locked"
        else
            "${CARGO_BIN}" build --release --locked
        fi
    fi
else
    log_error "No prebuilt binaries and no Cargo.toml found."
    log_error "Use a complete release archive or a source checkout."
    exit 1
fi

BACKUP_DIR=""
OLD_VERSION=""
NEW_VERSION=""
RUNTIME_CREATED=0
UNIT_NAMES="neosensed.service neosensed-failsafe.service"

if [ "${DRY_RUN}" -ne 1 ]; then
    for binary in neosense neosensed; do
        if [ ! -x "${BINARY_DIR}/${binary}" ]; then
            log_error "Missing binary: ${BINARY_DIR}/${binary}"
            exit 1
        fi
    done
    for unit in ${UNIT_NAMES}; do
        if [ ! -f "${SCRIPT_DIR}/packaging/${unit}" ]; then
            log_error "Missing systemd unit: ${SCRIPT_DIR}/packaging/${unit}"
            log_error "Use a complete release archive or source checkout."
            exit 1
        fi
    done
    NEW_VERSION="$("${BINARY_DIR}/neosense" --version 2>/dev/null | awk '{print $2}' | head -n 1 || true)"
    NEW_DAEMON_VERSION="$("${BINARY_DIR}/neosensed" --version 2>/dev/null | awk '{print $2}' | head -n 1 || true)"
    if [ -z "${NEW_VERSION}" ] || [ -z "${NEW_DAEMON_VERSION}" ]; then
        log_error "The NeoSense binaries do not report a version."
        exit 1
    fi
    if [ "${NEW_VERSION}" != "${NEW_DAEMON_VERSION}" ]; then
        log_error "Binary version mismatch: neosense ${NEW_VERSION}, neosensed ${NEW_DAEMON_VERSION}."
        exit 1
    fi
    if [ -x "${PREFIX}/bin/neosense" ]; then
        OLD_VERSION="$("${PREFIX}/bin/neosense" --version 2>/dev/null | head -n 1 || true)"
    fi

    BACKUP_DIR="${STATE_DIR}/backups/$(date +%Y%m%d-%H%M%S)-$$"
    mkdir -p "${BACKUP_DIR}/bin" "${BACKUP_DIR}/systemd"
    for binary in neosense neosensed; do
        if [ -f "${PREFIX}/bin/${binary}" ]; then
            cp -a "${PREFIX}/bin/${binary}" "${BACKUP_DIR}/bin/${binary}"
        fi
    done
    for unit in ${UNIT_NAMES}; do
        if [ -f "${SYSTEMD_DIR}/${unit}" ]; then
            cp -a "${SYSTEMD_DIR}/${unit}" "${BACKUP_DIR}/systemd/${unit}"
        fi
    done
    log_info "Backup created: ${BACKUP_DIR}"
    if [ -n "${OLD_VERSION}" ]; then
        log_info "Upgrading ${OLD_VERSION} -> neosense ${NEW_VERSION}"
    else
        log_info "Fresh install: neosense ${NEW_VERSION}"
    fi
fi

restore_file() {
    local target="$1"
    local backup="$2"
    if [ -f "${backup}" ]; then
        cp -a "${backup}" "${target}"
    else
        rm -f "${target}"
    fi
}

rollback() {
    [ "${DRY_RUN}" -eq 1 ] && return 0
    [ -n "${BACKUP_DIR}" ] || return 0
    log_error "Installation failed; restoring the previous files."
    restore_file "${PREFIX}/bin/neosense" "${BACKUP_DIR}/bin/neosense"
    restore_file "${PREFIX}/bin/neosensed" "${BACKUP_DIR}/bin/neosensed"
    for unit in ${UNIT_NAMES}; do
        restore_file "${SYSTEMD_DIR}/${unit}" "${BACKUP_DIR}/systemd/${unit}"
    done
    if [ "${RUNTIME_CREATED}" -eq 1 ]; then
        rmdir "${RUNTIME_DIR}" 2>/dev/null || true
    fi
}

rollback_on_signal() {
    trap - INT TERM
    rollback
    exit 130
}
trap rollback_on_signal INT TERM

supervisor_ready() {
    local attempt=0
    while [ "${attempt}" -lt 20 ]; do
        if systemctl is-active --quiet neosensed 2>/dev/null \
            && [ -S "${RUNTIME_DIR}/neosensed.sock" ]; then
            "${PREFIX}/bin/neosense" service status --json \
                --socket "${RUNTIME_DIR}/neosensed.sock" >/dev/null 2>&1
            case "$?" in
                0|6) return 0 ;;
            esac
        fi
        sleep 0.25
        attempt=$((attempt + 1))
    done
    return 1
}

restart_running_supervisor() {
    log_info "Restarting the running NeoSense supervisor…"
    if ! systemctl restart neosensed; then
        log_error "Supervisor restart failed."
        rollback
        systemctl daemon-reload 2>/dev/null || true
        if systemctl restart neosensed && supervisor_ready; then
            log_success "Previous supervisor restored."
        else
            log_error "Previous supervisor could not be restarted; inspect systemctl status neosensed."
        fi
        exit 1
    fi
    if ! supervisor_ready; then
        log_error "Supervisor did not become ready with the new binaries."
        rollback
        systemctl daemon-reload 2>/dev/null || true
        if systemctl restart neosensed && supervisor_ready; then
            log_success "Previous supervisor restored."
        else
            log_error "Previous supervisor could not be restarted; inspect systemctl status neosensed."
        fi
        exit 1
    fi
    log_success "Supervisor restarted and IPC verified."
}

for binary in neosense neosensed; do
    if ! run install -Dm755 "${BINARY_DIR}/${binary}" "${PREFIX}/bin/${binary}"; then
        rollback
        exit 1
    fi
    log_success "${PREFIX}/bin/${binary}"
done

for unit in ${UNIT_NAMES}; do
    UNIT_TMP="$(mktemp)"
    sed \
        -e "s#/usr/local/bin#${PREFIX}/bin#g" \
        -e "s#/run/neosense#${RUNTIME_DIR}#g" \
        -e "s#Group=neosense#Group=${GROUP}#g" \
        -e "s#NEOSENSE_SOCKET_GROUP=neosense#NEOSENSE_SOCKET_GROUP=${GROUP}#g" \
        "${SCRIPT_DIR}/packaging/${unit}" > "${UNIT_TMP}"
    if ! run install -Dm644 "${UNIT_TMP}" "${SYSTEMD_DIR}/${unit}"; then
        rm -f "${UNIT_TMP}"
        rollback
        exit 1
    fi
    rm -f "${UNIT_TMP}"
    log_success "${SYSTEMD_DIR}/${unit}"
done

if [ ! -d "${RUNTIME_DIR}" ]; then
    RUNTIME_CREATED=1
fi
if ! run install -d -m 0750 -o root -g "${GROUP}" "${RUNTIME_DIR}"; then
    rollback
    exit 1
fi

# Persistent custom curves. The supervisor owns this directory; the client
# store under ~/.config is only a fallback when no supervisor is reachable.
if ! run install -d -m 0750 -o root -g "${GROUP}" "${STATE_DIR}"; then
    rollback
    exit 1
fi

if [ "${DRY_RUN}" -ne 1 ]; then
    INSTALLED_VERSION="$("${PREFIX}/bin/neosense" --version 2>/dev/null | awk '{print $2}' | head -n 1 || true)"
    INSTALLED_DAEMON_VERSION="$("${PREFIX}/bin/neosensed" --version 2>/dev/null | awk '{print $2}' | head -n 1 || true)"
    if [ "${INSTALLED_VERSION}" != "${NEW_VERSION}" ] || [ "${INSTALLED_DAEMON_VERSION}" != "${NEW_VERSION}" ]; then
        log_error "Installed version verification failed (expected ${NEW_VERSION}, got neosense ${INSTALLED_VERSION:-none}, neosensed ${INSTALLED_DAEMON_VERSION:-none})."
        rollback
        exit 1
    fi
fi

if [ "${DRY_RUN}" -ne 1 ] && [ "${NEOSENSE_SKIP_SYSTEMCTL:-0}" -eq 0 ] && command -v systemctl >/dev/null 2>&1; then
    if ! systemctl daemon-reload; then
        log_error "systemctl daemon-reload failed."
        rollback
        systemctl daemon-reload 2>/dev/null || true
        exit 1
    fi
    if [ "${SERVICE_WAS_ACTIVE}" -eq 1 ]; then
        if [ "${NO_RESTART}" -eq 1 ]; then
            log_info "Running supervisor left unchanged (--no-restart); restart neosensed to load the new binaries."
        else
            restart_running_supervisor
        fi
    fi
fi

if [ "${DRY_RUN}" -ne 1 ]; then
    VERSION="$("${PREFIX}/bin/neosense" --version 2>/dev/null | head -n 1 || true)"
    log_success "NeoSense installed: ${VERSION:-unknown version}"
fi

printf '\n'
printf '%bNext steps:%b\n' "${COLOR_BOLD}" "${COLOR_RESET}"
printf '  neosense status\n'
printf '  neosense tui\n'
printf '  neosense diagnose\n'
if [ -n "${SUDO_USER:-}" ] && [ "${SUDO_USER}" != "root" ]; then
    if ! id -nG "${SUDO_USER}" 2>/dev/null | tr ' ' '\n' | grep -qx "${GROUP}"; then
        printf '  sudo usermod -aG %s %s\n' "${GROUP}" "${SUDO_USER}"
        printf '  # then start a new login session to apply the group\n'
    fi
fi
if [ "${DRY_RUN}" -ne 1 ] && [ "${NEOSENSE_SKIP_SYSTEMCTL:-0}" -eq 0 ] && command -v systemctl >/dev/null 2>&1; then
    if ! systemctl is-active --quiet neosensed 2>/dev/null; then
        printf '  sudo systemctl enable --now neosensed   # supervisor (optional, recommended)\n'
    elif ! systemctl is-enabled --quiet neosensed 2>/dev/null; then
        printf '  sudo systemctl enable neosensed\n'
    fi
fi
printf '\n'
if [ "${SERVICE_WAS_ACTIVE}" -eq 1 ]; then
    if [ "${NO_RESTART}" -eq 1 ]; then
        printf "The running supervisor was left unchanged. Restart neosensed before relying on the new binaries.\n"
    else
        printf "The running supervisor was restarted and verified. Its orderly shutdown returned NBFC to automatic mode; no stop-time fail-safe unit was run.\n"
    fi
else
    printf "An inactive supervisor is not started automatically. No fan setting was changed.\n"
fi

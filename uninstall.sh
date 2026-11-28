#!/usr/bin/env bash
# NeoSense uninstaller — stop the supervisor, remove NeoSense-owned files and
# remove the empty service group only when it is safe to do so.
set -euo pipefail

PREFIX="${NEOSENSE_PREFIX:-/usr/local}"
SYSTEMD_DIR="${NEOSENSE_SYSTEMD_DIR:-/etc/systemd/system}"
GROUP="${NEOSENSE_GROUP:-neosense}"
RUNTIME_DIR="${NEOSENSE_RUNTIME_DIR:-/run/neosense}"
STATE_DIR="${NEOSENSE_STATE_DIR:-/var/lib/neosense}"
DRY_RUN=0

for arg in "$@"; do
    case "${arg}" in
        -h|--help)
            printf 'Usage: %s [options]\n\n' "$0"
            printf 'Removes NeoSense-owned binaries, service and runtime files.\n'
            printf 'Use ./neosense.sh uninstall for the unified workflow.\n'
            printf 'Custom profiles and validation evidence under the state directory are preserved.\n\n'
            printf 'Options:\n'
            printf '  --dry-run          Print the plan without changing the system\n'
            printf '  --prefix=PATH      Install prefix (default: /usr/local)\n'
            printf '  --systemd-dir=PATH systemd unit directory (default: /etc/systemd/system)\n'
            printf '  --group=NAME       Service group (default: neosense)\n'
            printf '\nThe --runtime-dir/--state-dir overrides are reserved for isolated tests.\n'
            exit 0
            ;;
        --dry-run) DRY_RUN=1 ;;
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

# Runtime and state directories are removed with rm(1). Refuse standard system
# directories so a mistyped override cannot delete a host directory.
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
    log_error "Invalid paths: PREFIX, SYSTEMD_DIR, RUNTIME_DIR and STATE_DIR must be safe absolute paths (not /, ., .. or empty)."
    exit 2
fi
if ! safe_dedicated_path "${RUNTIME_DIR}" || ! safe_dedicated_path "${STATE_DIR}"; then
    log_error "Refusing to use a system directory as RUNTIME_DIR or STATE_DIR: ${RUNTIME_DIR} / ${STATE_DIR}"
    log_error "Use a dedicated NeoSense directory such as /run/neosense and /var/lib/neosense."
    exit 2
fi
if [ "${DRY_RUN}" -ne 1 ] && [ "${NEOSENSE_SKIP_SYSTEMCTL:-0}" -ne 1 ] \
    && [ "${NEOSENSE_ALLOW_CUSTOM_DIRS:-0}" -ne 1 ] \
    && { [ "${RUNTIME_DIR}" != "/run/neosense" ] || [ "${STATE_DIR}" != "/var/lib/neosense" ]; }; then
    log_error "Custom runtime/state directories are only supported for isolated tests."
    log_error "Set NEOSENSE_SKIP_SYSTEMCTL=1 for a test uninstall."
    exit 2
fi
case "${PREFIX}${SYSTEMD_DIR}${RUNTIME_DIR}${STATE_DIR}" in
    *'#'*|*'&'*) log_error "Paths must not contain # or &."; exit 2 ;;
esac

if [ "${DRY_RUN}" -ne 1 ] && [ "$(id -u)" -ne 0 ]; then
    log_error "Run this script with sudo: sudo ./uninstall.sh"
    exit 1
fi

if [ "${DRY_RUN}" -eq 1 ]; then
    log_info "Dry-run: no system changes."
fi

if [ "${DRY_RUN}" -ne 1 ] && [ "${NEOSENSE_SKIP_SYSTEMCTL:-0}" -eq 0 ] && command -v systemctl >/dev/null 2>&1 && [ -f "${SYSTEMD_DIR}/neosensed.service" ]; then
    log_info "Stopping the NeoSense supervisor (its orderly shutdown returns fans to automatic)…"
    if ! systemctl disable --now neosensed; then
        log_error "Could not stop/disable neosensed; refusing to remove its files."
        exit 1
    fi
    systemctl stop neosensed-failsafe 2>/dev/null || true
fi

run rm -f "${SYSTEMD_DIR}/neosensed.service" "${SYSTEMD_DIR}/neosensed-failsafe.service"
run rm -f "${PREFIX}/bin/neosense" "${PREFIX}/bin/neosensed"
# Remove the legacy Bash installation (v1.x); NBFC is untouched.
run rm -rf "${PREFIX}/share/neosense"
run rm -rf "${RUNTIME_DIR}"
# Preserve user-defined curves and physical-validation evidence on uninstall.
# Both are user/audit data, not generated caches, and deleting them silently
# would be destructive.
if [ -f "${STATE_DIR}/profiles.json" ] || [ -d "${STATE_DIR}/validation" ]; then
    log_info "Preserving custom profiles and validation evidence in ${STATE_DIR}; remove that directory manually if desired."
elif [ -d "${STATE_DIR}" ]; then
    # Only remove an empty directory. Unexpected content is preserved rather
    # than deleted recursively.
    if ! run rmdir "${STATE_DIR}" 2>/dev/null; then
        log_info "State directory ${STATE_DIR} contains unexpected files; left in place."
    fi
fi

if [ "${DRY_RUN}" -ne 1 ] && [ "${NEOSENSE_SKIP_SYSTEMCTL:-0}" -eq 0 ] && command -v systemctl >/dev/null 2>&1; then
    if ! systemctl daemon-reload; then
        log_error "systemctl daemon-reload failed; inspect the unit state before restarting NeoSense."
        exit 1
    fi
fi

if getent group "${GROUP}" >/dev/null 2>&1; then
    gid="$(getent group "${GROUP}" | cut -d: -f3)"
    members="$(getent group "${GROUP}" | cut -d: -f4)"
    primary_users="$(getent passwd | awk -F: -v gid="${gid}" '$4 == gid {print $1}')"
    if [ -z "${members}" ] && [ -z "${primary_users}" ]; then
        log_info "Removing empty system group: ${GROUP}"
        if ! run groupdel "${GROUP}"; then
            log_error "Group ${GROUP} could not be removed; it was kept."
        fi
    else
        log_info "Group ${GROUP} kept (members or primary use detected)."
    fi
fi

log_success "NeoSense has been uninstalled."
printf "%bNote:%b nbfc_service and its configuration were not modified.\n" "${COLOR_BOLD}" "${COLOR_RESET}"

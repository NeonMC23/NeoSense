use std::process::Command;
use tempfile::tempdir;

fn run(
    script: &str,
    args: &[&str],
    prefix: &std::path::Path,
    systemd: &std::path::Path,
    runtime: &std::path::Path,
    state: &std::path::Path,
) -> std::process::Output {
    Command::new("bash")
        .arg(format!("{}/{}", env!("CARGO_MANIFEST_DIR"), script))
        .args(args)
        .env("NEOSENSE_PREFIX", prefix)
        .env("NEOSENSE_SYSTEMD_DIR", systemd)
        .env("NEOSENSE_RUNTIME_DIR", runtime)
        .env("NEOSENSE_STATE_DIR", state)
        .output()
        .unwrap()
}

#[test]
fn install_and_uninstall_dry_runs_are_safe_and_idempotent() {
    let tmp = tempdir().unwrap();
    let prefix = tmp.path().join("prefix");
    let systemd = tmp.path().join("systemd");
    let runtime = tmp.path().join("run");
    let state = tmp.path().join("state");

    let install = run(
        "install.sh",
        &["--dry-run"],
        &prefix,
        &systemd,
        &runtime,
        &state,
    );
    assert!(install.status.success(), "{install:?}");
    let text = String::from_utf8_lossy(&install.stdout);
    assert!(text.contains("target/release/neosense"));
    assert!(text.contains("target/release/neosensed"));
    assert!(!prefix.exists());
    assert!(!systemd.exists());
    assert!(!runtime.exists());
    assert!(!state.exists());

    for _ in 0..2 {
        let uninstall = run(
            "uninstall.sh",
            &["--dry-run"],
            &prefix,
            &systemd,
            &runtime,
            &state,
        );
        assert!(uninstall.status.success(), "{uninstall:?}");
        assert!(
            String::from_utf8_lossy(&uninstall.stdout).contains("NeoSense has been uninstalled")
        );
    }
}

#[test]
fn unsafe_paths_are_rejected_by_both_scripts() {
    let tmp = tempdir().unwrap();
    let prefix = tmp.path().join("prefix");
    let systemd = tmp.path().join("systemd");
    let runtime = tmp.path().join("run");
    let state = tmp.path().join("state");

    for script in ["install.sh", "uninstall.sh"] {
        for arg in ["--prefix=/", "--runtime-dir=/", "--state-dir=/tmp/../etc"] {
            let output = run(
                script,
                &["--dry-run", arg],
                &prefix,
                &systemd,
                &runtime,
                &state,
            );
            assert_eq!(output.status.code(), Some(2), "{script} {arg}: {output:?}");
        }
    }
}

#[test]
fn no_restart_option_is_accepted_in_dry_run() {
    let tmp = tempdir().unwrap();
    let output = run(
        "install.sh",
        &["--dry-run", "--no-restart"],
        &tmp.path().join("prefix"),
        &tmp.path().join("systemd"),
        &tmp.path().join("run"),
        &tmp.path().join("state"),
    );
    assert!(output.status.success(), "{output:?}");
}
#[test]
fn invalid_group_is_rejected_before_any_action() {
    let tmp = tempdir().unwrap();
    let output = run(
        "install.sh",
        &["--dry-run", "--group=bad;name"],
        &tmp.path().join("prefix"),
        &tmp.path().join("systemd"),
        &tmp.path().join("run"),
        &tmp.path().join("state"),
    );
    assert_eq!(output.status.code(), Some(2));
}

#[test]
fn packaged_unit_keeps_the_authorized_fail_safe_lifecycle() {
    let unit = std::fs::read_to_string(format!(
        "{}/packaging/neosensed.service",
        env!("CARGO_MANIFEST_DIR")
    ))
    .unwrap();
    let failsafe = std::fs::read_to_string(format!(
        "{}/packaging/neosensed-failsafe.service",
        env!("CARGO_MANIFEST_DIR")
    ))
    .unwrap();
    // A clean stop/restart must not write to the EC. Recovery is an explicit
    // OnFailure unit, and it must never use the upstream reset-ec lifecycle.
    assert!(
        unit.contains("OnFailure=neosensed-failsafe.service"),
        "missing fail-safe OnFailure dependency"
    );
    assert!(
        !unit.contains("ExecStopPost="),
        "a clean stop must not invoke a hardware fail-safe"
    );
    assert!(
        failsafe.contains("ExecStart=/usr/local/bin/neosensed --fail-safe"),
        "missing fail-safe helper"
    );
    assert!(!unit.contains("reset-ec"), "reset-ec must not be installed");
    assert!(
        !failsafe.contains("reset-ec"),
        "reset-ec must not be installed"
    );
    assert!(
        !unit.contains("/usr/bin/nbfc"),
        "the unit must not invoke the NBFC CLI directly"
    );
    assert!(
        !failsafe.contains("/usr/bin/nbfc"),
        "the fail-safe unit must not invoke the NBFC CLI directly"
    );
    assert!(
        failsafe.contains("RestrictAddressFamilies=AF_UNIX"),
        "the fail-safe helper must retain the Unix-socket sandbox"
    );
    // Readiness, watchdog and sandbox properties that the installer validation
    // and deployment rely on.
    assert!(unit.contains("Type=notify"));
    assert!(unit.contains("NotifyAccess=main"));
    assert!(unit.contains("WatchdogSec=10s"));
    assert!(unit.contains("User=root"));
    assert!(unit.contains("Group=neosense"));
    assert!(unit.contains("NoNewPrivileges=yes"));
    assert!(unit.contains("ProtectSystem=strict"));
    assert!(unit.contains("ReadWritePaths=/run/neosense"));
    assert!(unit.contains("RestrictAddressFamilies=AF_UNIX AF_NETLINK"));
}

#[test]
fn uninstaller_preserves_validation_evidence() {
    let src =
        std::fs::read_to_string(format!("{}/uninstall.sh", env!("CARGO_MANIFEST_DIR"))).unwrap();
    assert!(src.contains("${STATE_DIR}/validation"));
}

#[test]
fn uninstaller_preserves_the_nbfc_configuration() {
    let src =
        std::fs::read_to_string(format!("{}/uninstall.sh", env!("CARGO_MANIFEST_DIR"))).unwrap();
    assert!(!src.contains("/etc/nbfc"));
    assert!(!src.contains("/usr/share/nbfc"));
}

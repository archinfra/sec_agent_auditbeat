"""Exercise the packaged modules without claiming the runner's audit socket."""
import json
import os
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory

import yaml


def check(ok, message):
    if not ok:
        raise SystemExit(f"[smoke] {message}")


def profile(payload, mode, distribution, work):
    cfg = yaml.safe_load((payload / f"config/auditbeat-{mode}.yml").read_text())
    modules = cfg["auditbeat.modules"]
    by_name = {m["module"]: m for m in modules}
    expected = {"auditd", "file_integrity"}
    if distribution == "default":
        expected.add("system")
    check(set(by_name) == expected and len(modules) == len(expected),
          f"{distribution}/{mode}: unexpected modules {list(by_name)}")
    check(all(m.get("enabled", True) is True for m in modules), "disabled module")
    audit = by_name["auditd"]
    check(audit["socket_type"] == mode, "wrong audit socket type")
    rules = ["/etc/auditbeat/audit.rules.d/*.conf"] if mode == "unicast" else []
    check(audit.get("audit_rule_files", []) == rules and not audit.get("audit_rules"),
          "wrong audit rule ownership")

    # CI is unprivileged. Keep the other shipped modules and their datasets.
    modules.remove(audit)
    by_name["file_integrity"]["paths"] = [str(work / "watch")]
    if "system" in by_name:
        system = by_name["system"]
        check(system["datasets"] == ["host", "login", "package", "user"], "wrong datasets")
        system["user.detect_password_changes"] = False
        for name in ("wtmp", "btmp"):
            (work / name).touch()
            system[f"login.{name}_file_pattern"] = str(work / name)
    del cfg["output.elasticsearch"]
    cfg["output.console"] = {"pretty": False}
    # 9.5.7 staggers module startup by up to 10s and can batch small outputs.
    # Disable both delays for this probe only.
    cfg["auditbeat.max_start_delay"] = "0s"
    cfg["queue.mem"] = {"flush.timeout": "0s"}
    (work / "probe.yml").write_text(yaml.safe_dump(cfg))


def run(payload, mode, distribution, work):
    profile(payload, mode, distribution, work)
    marker = work / "watch" / "archinfra-smoke"
    marker.parent.mkdir()
    cmd = [payload / "bin/auditbeat", "run", "-e", "-c", "probe.yml",
           "--path.home", payload, "--path.config", work,
           "--path.data", work / "data", "--path.logs", work / "logs"]
    env = os.environ.copy()
    if distribution == "default" and "AUDITBEAT_TEST_HOME" in env:
        env["HOME"] = env["AUDITBEAT_TEST_HOME"]
    # Keep host/user/package events out of the public Actions log.
    with (work / "events").open("w") as events, subprocess.Popen(cmd, stdout=events, env=env) as proc:
        try:
            # Trigger a live change after launch, independent of the initial scan.
            for tick in range(1, 13):
                try:
                    rc = proc.wait(timeout=1)
                except subprocess.TimeoutExpired:
                    if tick in (2, 5, 9):
                        marker.write_text(f"change {tick}\n")
                else:
                    raise SystemExit(f"[smoke] {mode} exited early ({rc})")
        finally:
            if proc.poll() is None:
                proc.terminate()
                try:
                    proc.wait(timeout=10)
                except subprocess.TimeoutExpired:
                    proc.kill()
                    raise SystemExit("[smoke] shutdown timed out")
        check(proc.returncode == 0, f"shutdown failed ({proc.returncode})")

    saw_file = False
    datasets = set()
    errors = 0
    with (work / "events").open() as events:
        for line in events:
            event = json.loads(line)
            module = event.get("event", {}).get("module")
            if "error" in event:
                errors += 1
                continue
            if module == "file_integrity" and event.get("file", {}).get("path") == str(marker):
                saw_file = True
            if module == "system":
                datasets.add(event["event"].get("dataset", "").split(".")[-1])
    check(saw_file, f"{mode}: no FIM marker event ({(work / 'events').stat().st_size} output bytes)")
    if distribution == "default":
        # Empty wtmp/btmp fixtures exercise login startup without inventing logins.
        missing = {"host", "user", "package"} - datasets
        check(not missing, f"{mode}: no events for {sorted(missing)}, received {sorted(datasets)}")
    check(errors == 0, f"{mode}: received {errors} error events")
    print(f"[smoke] {distribution}/{mode} runtime passed")


if __name__ == "__main__":
    directory, arch, version, dist = sys.argv[1:]
    payload = Path(directory).resolve()
    revision = (Path(__file__).resolve().parents[1] / "PACKAGE_REVISION").read_text().strip()
    manifest = json.loads((payload / "manifest.json").read_text())
    expected = {"architecture": arch, "distribution": dist, "auditbeat_version": version,
                "package_version": f"{version}-r{revision}"}
    for key, value in expected.items():
        check(manifest[key] == value, f"expected {key}={value}, got {manifest[key]}")
    for mode in ("multicast", "unicast"):
        with TemporaryDirectory() as tmp:
            run(payload, mode, dist, Path(tmp).resolve())

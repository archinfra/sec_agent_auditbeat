# Archinfra Security Agent - Auditbeat

> Status: initial implementation. This repository packages the official Elastic Auditbeat binary with Archinfra configuration, systemd integration, and an offline self-extracting installer.

## Scope

- Keep the collection engine upstream: `elastic/beats` → `auditbeat/`.
- Do not fork or patch Auditbeat source in this repository.
- Pin an upstream release in `VERSION`; production builds must not follow `main`.
- Build offline installers for Linux `amd64` and `arm64`.
- Ship the binary, configuration profiles, audit rules, systemd unit, upstream license notices, and installer in one `.run` file.
- Publish `.run` and `.sha256` files as GitHub Actions artifacts; publish them to GitHub Releases for `v*` tags.

This is a host package, not a container image. It intentionally does not use `images/image.json` or `image-index.tsv`.

## Upstream baseline

- Upstream: [elastic/beats](https://github.com/elastic/beats)
- Component: [auditbeat/](https://github.com/elastic/beats/tree/main/auditbeat)
- Default version: `9.5.7` (see `VERSION`)
- Default distribution: `oss` (Apache-2.0-only distribution)
- Official downloads: [Auditbeat](https://www.elastic.co/downloads/beats/auditbeat) · [Auditbeat OSS](https://www.elastic.co/downloads/beats/auditbeat-oss)

The OSS-only distribution is selected by default because this package is intended for private deployment and customer delivery. The build can also select the default Elastic distribution; check and retain the upstream license notices for the selected distribution.

## Collection profiles

### Audit framework

Two mutually exclusive modes are provided:

- `multicast` (default): Auditbeat receives kernel audit events while the existing `auditd` daemon owns and loads audit rules. The installer does not stop or replace `auditd`.
- `unicast`: Auditbeat owns the kernel audit connection and loads rules from `/etc/auditbeat/audit.rules.d/*.conf`. The host `auditd` daemon must be stopped and disabled before starting Auditbeat in this mode.

Do not run two unicast listeners at the same time. Linux multicast support requires kernel 3.16 or newer. See the [official Auditd module documentation](https://www.elastic.co/docs/reference/beats/auditbeat/auditbeat-module-auditd).

The baseline rules are also provided under `share/auditd/` for administrators who use multicast and want to load the same rules through their existing auditd/augenrules setup. The installer does not overwrite the host's auditd rules.

### File integrity

The default profile monitors key system paths with the Linux `fsnotify` backend and SHA-256 hashes. The initial scan is throttled. Network filesystems are intentionally excluded from the default watch list.

### System inventory

The system module collects host, login, package, user, and process information. Elastic documents the system module as beta. The optional socket dataset is not enabled in the initial profile; Elastic currently documents it as unavailable on ARM.

## Build

Requirements: Bash, curl, tar, sha512sum, sha256sum, and standard GNU utilities.

```bash
# Build both architectures from the pinned VERSION
./build.sh --arch all

# Build one architecture
./build.sh --arch amd64
./build.sh --arch arm64

# Override upstream version or distribution
./build.sh --arch amd64 --version 9.5.7 --distribution oss
./build.sh --arch amd64 --version 9.5.7 --distribution default
```

Artifacts:

```text
dist/
  sec-agent-auditbeat-9.5.7-amd64.run
  sec-agent-auditbeat-9.5.7-amd64.run.sha256
  sec-agent-auditbeat-9.5.7-arm64.run
  sec-agent-auditbeat-9.5.7-arm64.run.sha256
```

The installer is self-extracting. Its payload contains the official upstream binary and notices plus Archinfra-managed configuration and service files. No network access is required on the target host.

## Install

```bash
chmod +x sec-agent-auditbeat-9.5.7-amd64.run
sha256sum -c sec-agent-auditbeat-9.5.7-amd64.run.sha256

# Default: keep the existing auditd daemon and use multicast
sudo ./sec-agent-auditbeat-9.5.7-amd64.run install --auditd-mode multicast

# Inspect service
sudo ./sec-agent-auditbeat-9.5.7-amd64.run status
```

Configuration:

- `/etc/auditbeat/auditbeat.yml`
- `/etc/auditbeat/auditbeat.env` (Elasticsearch endpoint and optional credentials)
- `/etc/auditbeat/audit.rules.d/` (used only in unicast mode)
- `/var/lib/auditbeat/` (persistent state)
- `/var/log/auditbeat/` (agent logs)

Edit `/etc/auditbeat/auditbeat.env` to set `AUDITBEAT_ES_HOSTS`, `AUDITBEAT_ES_USERNAME`, and `AUDITBEAT_ES_PASSWORD`, then restart the service. The default endpoint is `http://127.0.0.1:9200`.

Existing configuration is preserved during upgrades. Use `--force-config` only when intentionally replacing it; the installer creates a timestamped backup first.

## Installer commands

```bash
./sec-agent-auditbeat-<version>-<arch>.run help
./sec-agent-auditbeat-<version>-<arch>.run install [--auditd-mode multicast|unicast] [--force-config] [--no-start]
./sec-agent-auditbeat-<version>-<arch>.run status
./sec-agent-auditbeat-<version>-<arch>.run version
./sec-agent-auditbeat-<version>-<arch>.run verify
./sec-agent-auditbeat-<version>-<arch>.run uninstall [--purge]
```

Uninstall preserves configuration and data by default. `--purge` explicitly removes `/etc/auditbeat`, `/var/lib/auditbeat`, and `/var/log/auditbeat`.

## CI/CD

`.github/workflows/offline-package.yml` builds an `amd64` and `arm64` package matrix. A normal push uploads build artifacts. A `v*` tag publishes the two installers and checksums as a GitHub Release. A manual workflow run can override the Auditbeat version and distribution.

## Target compatibility

Initial target matrix:

| OS family | amd64 | arm64 | Status |
|---|---:|---:|---|
| Ubuntu with systemd | Yes | Yes | Build target; verify on target hosts |
| Kylin V10 with systemd | To verify | Yes | Field validation required |
| Other Linux with systemd | Best effort | Best effort | Validate kernel, systemd, and Auditbeat support |

The official Elastic support matrix does not by itself certify Kylin. Validate the actual Kylin kernel, audit subsystem, and package behavior before production rollout.

## References

- [Auditbeat quick start](https://www.elastic.co/docs/reference/beats/auditbeat/auditbeat-installation-configuration)
- [Auditd module](https://www.elastic.co/docs/reference/beats/auditbeat/auditbeat-module-auditd)
- [File Integrity module](https://www.elastic.co/docs/reference/beats/auditbeat/auditbeat-module-file_integrity)
- [System module](https://www.elastic.co/docs/reference/beats/auditbeat/auditbeat-module-system)
- [Elastic support matrix](https://www.elastic.co/support/matrix/)

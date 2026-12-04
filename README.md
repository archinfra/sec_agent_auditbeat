# Archinfra Security Agent - Auditbeat

This repository packages the official Elastic Auditbeat binary with Archinfra configuration, systemd integration, audit rules, and a self-extracting offline installer.

## Principles

- Upstream engine: elastic/beats, component auditbeat/.
- Do not fork or patch Auditbeat source here.
- Pin the upstream release in VERSION; production builds never follow main.
- Default to the Auditbeat OSS-only distribution.
- Build native Linux amd64 and arm64 offline packages.
- Keep the upstream binary separate from Archinfra configuration and lifecycle management.
- The target host needs no Internet access or package manager to install the .run package.

## Baseline

| Item | Value |
|---|---|
| Upstream version | VERSION (initially 9.5.7) |
| Distribution | oss |
| Architectures | amd64, arm64 |
| Package | Self-extracting .run |
| Service | auditbeat.service |
| FIM backend | fsnotify |
| Hash | SHA-256 |

The initial profile enables auditd, file_integrity, and system datasets host, login, package, and user. The system module is beta; process and socket datasets are not enabled.

## Audit framework modes

- auto (default): multicast if host auditd.service is active/enabled; otherwise unicast.
- multicast: host auditd owns and loads rules; Auditbeat subscribes to kernel multicast events.
- unicast: Auditbeat owns the kernel audit connection and loads rules from /etc/auditbeat/audit.rules.d/*.conf.

The installer never stops, disables, or replaces host auditd automatically. Multicast mode does not load rules; a sample ruleset is provided for the host auditd/augenrules workflow.

See docs/INSTALL.md for installation, Elasticsearch credentials, TLS, rules, and troubleshooting.

## Build

Build on Linux with Bash, curl, GNU tar, gzip, file, sha512sum, sha256sum, and standard GNU utilities:

    bash build.sh --arch amd64
    bash build.sh --arch arm64
    bash build.sh --arch all

Override version or distribution:

    bash build.sh --arch amd64 --version 9.5.7 --distribution oss
    bash build.sh --arch amd64 --version 9.5.7 --distribution default

The builder downloads the official Elastic archive and SHA-512 sidecar, verifies the archive, checks binary architecture, runs native version/config validation, and creates .run plus .sha256 files under dist/.

## Install

    sha256sum -c sec-agent-auditbeat-<version>-amd64.run.sha256
    sudo ./sec-agent-auditbeat-<version>-amd64.run install
    sudo ./sec-agent-auditbeat-<version>-amd64.run status

The installer preserves existing configuration and credentials. Use --force-config only to replace managed configuration.

## CI/CD

.github/workflows/offline-package.yml:

- Pull requests: build and smoke-test amd64 and arm64.
- Push to main: build and upload Actions artifacts.
- v* tag: build both architectures and publish .run and .sha256 files to GitHub Releases.
- Manual dispatch: optionally override upstream version and distribution.

Release tags must match VERSION, for example v9.5.7.

## Compatibility

- Ubuntu with systemd is the primary validation target.
- Kylin V10 and other systemd distributions require field validation.
- Linux kernel Audit support is required for the auditd module.
- FIM fsnotify requires inotify and read access; it does not identify the modifying process.
- Do not use FIM to monitor NFS/network filesystems.
- The Auditbeat system module is beta. Elastic documents full Linux implementation on x86; socket is unavailable on ARM. The baseline avoids socket and still requires ARM/Kylin validation.
- This package does not install Elasticsearch, Kibana, auditd, or Kubernetes components.

## Upstream references

- https://github.com/elastic/beats/tree/main/auditbeat
- https://www.elastic.co/downloads/beats/auditbeat-oss
- https://www.elastic.co/docs/reference/beats/auditbeat/auditbeat-module-auditd
- https://www.elastic.co/docs/reference/beats/auditbeat/auditbeat-module-file_integrity
- https://www.elastic.co/docs/reference/beats/auditbeat/auditbeat-module-system

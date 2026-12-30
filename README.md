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
| Upstream version | VERSION (9.5.7) |
| Packaging revision | PACKAGE_REVISION (1) |
| Distribution | oss |
| Architectures | amd64, arm64 |
| Package | Self-extracting .run |
| Service | auditbeat.service |
| FIM backend | fsnotify |
| Hash | SHA-256 |

Both profiles enable `auditd` and `file_integrity`. The OSS binary does not include `system`. Only an explicit `--distribution default` build adds the beta `system` datasets `host`, `login`, `package` and `user`. Review the bundled Elastic license before distributing that build.

**Upgrading from v9.5.7?** The original OSS installer shipped incompatible templates. See [upgrade instructions](docs/INSTALL.md#upgrading-from-v957) before reinstalling. Changing `datasets` to `metricsets` cannot add a missing module.

## Audit framework modes

- In auto mode (the default), the installer selects multicast when auditd.service is active or enabled. Otherwise it selects unicast.
- multicast: host auditd owns and loads rules; Auditbeat subscribes to kernel multicast events.
- unicast: Auditbeat owns the kernel audit connection and loads rules from /etc/auditbeat/audit.rules.d/*.conf.

The installer never stops, disables, or replaces host auditd automatically. Multicast mode does not load rules; a sample ruleset is provided for the host auditd/augenrules workflow.

See docs/INSTALL.md for installation, Elasticsearch credentials, TLS, rules, and troubleshooting.

## Build

The Linux build needs Bash, curl, GNU tar, gzip, file, sha512sum, sha256sum and standard GNU utilities.

    bash build.sh --arch amd64
    bash build.sh --arch arm64
    bash build.sh --arch all

Use the following options to select the upstream version or distribution.

    bash build.sh --arch amd64 --version 9.5.7 --distribution oss
    bash build.sh --arch amd64 --version 9.5.7 --distribution default

The builder downloads the official Elastic archive and SHA-512 sidecar, verifies the archive, checks binary architecture, runs native version/config validation, and creates .run plus .sha256 files under dist/.

The two builds have distinct filenames. For example, the OSS package is `sec-agent-auditbeat-9.5.7-r1-amd64.run` and the optional build is `sec-agent-auditbeat-9.5.7-r1-default-amd64.run`.

## Install

    sha256sum -c sec-agent-auditbeat-9.5.7-r1-amd64.run.sha256
    chmod +x sec-agent-auditbeat-9.5.7-r1-amd64.run
    sudo ./sec-agent-auditbeat-9.5.7-r1-amd64.run install
    sudo ./sec-agent-auditbeat-9.5.7-r1-amd64.run status

The installer preserves existing configuration and credentials. Use --force-config only to replace managed configuration.

## CI/CD

.github/workflows/offline-package.yml:

- Pull requests build and smoke-test OSS and default on amd64 and arm64. Only the OSS builds are uploaded on pull requests.
- Push to main: build and upload Actions artifacts. A commit message starting with `release:` also triggers publication.
- v* tag: build both architectures and publish .run and .sha256 files to GitHub Releases.
- Manual dispatch: optionally override upstream version and distribution.

Release tags must match `v<VERSION>-r<PACKAGE_REVISION>`, for example `v9.5.7-r1`. Increment PACKAGE_REVISION for changes to the package alone. VERSION always identifies the upstream download. Automatic releases contain only OSS packages.

To run the smoke tests locally, install Python 3 and PyYAML on the build host and use the native architecture.

    bash tests/smoke.sh dist/sec-agent-auditbeat-9.5.7-r1-amd64.run amd64 9.5.7 oss
    bash tests/smoke.sh dist/sec-agent-auditbeat-9.5.7-r1-default-amd64.run amd64 9.5.7 default

The tests check the exact packaged profiles, then run isolated copies with console output and a temporary FIM watch. They require a file event and, for the default build, host, user and package events. On Ubuntu runners with both package managers, CI initializes a private RPM database for the probe and reads the real dpkg inventory. The probe omits the kernel audit module, uses empty login files and disables password-change detection. Verify audit delivery and privileged datasets separately on disposable VMs with the production profiles.

## Compatibility

- Ubuntu with systemd is the primary validation target.
- Kylin V10 and other systemd distributions require field validation.
- Linux kernel Audit support is required for the auditd module.
- FIM fsnotify requires inotify and read access; it does not identify the modifying process.
- Do not use FIM to monitor NFS/network filesystems.
- In 9.5.7, the optional system/socket dataset is limited to Linux x86. Neither profile enables it.
- This package does not install Elasticsearch, Kibana, auditd, or Kubernetes components.

## Upstream references

- https://github.com/elastic/beats/blob/v9.5.7/auditbeat/include/list.go
- https://github.com/elastic/beats/blob/v9.5.7/x-pack/auditbeat/include/list.go
- https://www.elastic.co/downloads/beats/auditbeat-oss
- https://www.elastic.co/docs/reference/beats/auditbeat/auditbeat-module-auditd
- https://www.elastic.co/docs/reference/beats/auditbeat/auditbeat-module-file_integrity
- https://www.elastic.co/docs/reference/beats/auditbeat/auditbeat-module-system

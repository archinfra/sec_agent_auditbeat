# Auditbeat offline installation

## Requirements

- Linux amd64 or arm64 matching the installer.
- systemd and root privileges.
- Linux kernel Audit support for the auditd module.
- Host connectivity to the configured Elasticsearch endpoint.
- The installer itself requires no Internet access, package manager, jq, yq, Python, Node.js, or Go.

By default the package installs the official Elastic Auditbeat OSS binary and Archinfra integration files. It does not install or upgrade the host auditd package.

## Verify and install

    sha256sum -c sec-agent-auditbeat-9.5.7-r1-amd64.run.sha256
    chmod +x sec-agent-auditbeat-9.5.7-r1-amd64.run
    ./sec-agent-auditbeat-9.5.7-r1-amd64.run verify
    sudo ./sec-agent-auditbeat-9.5.7-r1-amd64.run install

Modes:
- auto: multicast if host auditd.service is active/enabled; otherwise unicast.
- multicast: host auditd owns rules; Auditbeat subscribes to multicast events.
- unicast: Auditbeat owns the kernel audit connection and loads /etc/auditbeat/audit.rules.d/*.conf.

The installer never stops or disables host auditd automatically. It refuses unicast if auditd.service is active or enabled.

## Upgrading from v9.5.7

The original v9.5.7 OSS installer enabled an unavailable `system` module. A configuration check can pass while startup fails with `no metricsets configured for module 'system'` or `metricset 'system/host' not found`.

1. Check `/usr/share/auditbeat/manifest.json` and the active YAML. Back up `/etc/auditbeat` in a root-only location. Keep the same audit mode.
2. For OSS, remove the entire `- module: system` entry and its nested options. Keep the other modules, processors, output and TLS settings. Skip this edit if the host already has a working OSS profile. The installer rejects a retained inline system declaration before replacing the binary, even if disabled. Review externally loaded files separately.
3. Run the matching installer. Existing YAML and `auditbeat.env` are preserved by default. Only use `--force-config` to restore stock settings after reviewing local changes. It replaces the YAML and, in unicast mode, the managed baseline rule file. Switching to the default binary alone will not add datasets to retained YAML.
4. Check `systemctl show auditbeat -p ActiveState -p MainPID -p NRestarts` twice, at least 30 seconds apart. Check the journal for errors and verify rules with `sudo auditctl -l` if auditctl is installed. Verify event delivery separately at the configured destination.

For a new host without an Elasticsearch endpoint, use `install --no-start` to stage files. The unit is still enabled for the next boot. A running service alone does not confirm delivery.

## Elasticsearch

Edit /etc/auditbeat/auditbeat.env:

    AUDITBEAT_ES_HOST=https://elasticsearch.example:9200
    AUDITBEAT_ES_USERNAME=auditbeat_writer
    AUDITBEAT_ES_PASSWORD=replace-me
    AUDITBEAT_ENVIRONMENT=production

Protect the file with mode 0600 and restart:

    sudo chmod 0600 /etc/auditbeat/auditbeat.env
    sudo systemctl restart auditbeat
    sudo journalctl -u auditbeat -f

For private TLS CAs, add output.elasticsearch.ssl.certificate_authorities to auditbeat.yml. Do not disable certificate verification in production.

## Audit rules

Multicast mode uses the host auditd ruleset. The package does not overwrite /etc/audit/rules.d. Review /usr/share/auditbeat/share/auditd/10-archinfra.rules and load it using the distribution's augenrules workflow if appropriate.

Unicast mode loads /etc/auditbeat/audit.rules.d/10-archinfra-base.conf. Optional network syscall rules are provided at /usr/share/auditbeat/examples/90-network-connect.conf.example and can generate high event volume.

## FIM

The initial profile uses fsnotify and SHA-256. It recursively monitors /etc, /bin, /sbin, /usr/bin, and /usr/sbin. The first scan establishes local state under /var/lib/auditbeat; later starts compare the current filesystem with persisted state.

Do not monitor NFS or other network filesystems. Add Kubernetes-specific paths only on hosts where they exist.

## Operations

    sudo ./sec-agent-auditbeat-9.5.7-r1-amd64.run status
    sudo systemctl restart auditbeat
    sudo journalctl -u auditbeat --since "1 hour ago"

- /usr/bin/auditbeat: executable.
- /etc/auditbeat/auditbeat.yml: active configuration.
- /etc/auditbeat/auditbeat.env: endpoint and credentials.
- /etc/auditbeat/audit.rules.d/: unicast rules.
- /var/lib/auditbeat/: persistent FIM and Beat state.
- /var/log/auditbeat/: reserved log directory; service logs go to journald.
- /usr/share/auditbeat/: upstream fields and package manifest.

Existing configuration is preserved on upgrade. Use --force-config only when intentionally replacing managed YAML and baseline rules; timestamped backups are created. The environment file is always preserved.

## Uninstall

    sudo ./sec-agent-auditbeat-9.5.7-r1-amd64.run uninstall

Configuration and state are preserved by default. Use uninstall --purge to remove /etc/auditbeat, /var/lib/auditbeat, and /var/log/auditbeat. The uninstaller does not modify or re-enable host auditd.

## Notes

- OSS profiles enable auditd and file_integrity. Only `bash build.sh --arch amd64 --distribution default` (or arm64) adds the beta system module with the host, login, package and user datasets. Its configuration key is `datasets`.
- On systems with both `/var/lib/rpm` and `/var/lib/dpkg`, the optional system/package dataset queries RPM first. An RPM database error can also prevent dpkg events. Verify the inventory and RPM database access under the service account if the journal shows `error listing RPM packages`. Do not delete the host package database.
- The FIM fsnotify backend does not identify the modifying process.
- Validate Ubuntu amd64/arm64 and Kylin V10 behavior before production rollout.
- Upstream LICENSE.txt and NOTICE.txt (when provided) are included in the package.

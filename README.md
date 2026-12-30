# Archinfra Auditbeat 主机审计与文件完整性监控

在需要审计的 Linux 主机上安装一个 `auditbeat.service`，就能追查外部程序的执行记录，发现关键文件的新增、修改和删除。事件可以发往 Elasticsearch（ES），也可以在验收时暂存为本机 JSON 文件。

**当前发布版 [v9.5.7-r1](https://github.com/archinfra/sec_agent_auditbeat/releases/tag/v9.5.7-r1)** 使用官方 Auditbeat OSS 9.5.7。`r1` 是 Archinfra 安装包修订号。原版 `v9.5.7` 的配置包含 OSS 缺少的 `system` 模块，已安装旧包的主机请先看[旧版升级](#旧版升级)。

| 你现在的情况 | 操作顺序 |
|---|---|
| 新机器，还没有 ES | [安装](#安装) → [确认规则](#确认规则) → [本地文件输出](#本地文件输出) → [启动检查](#启动检查) → [触发并查找事件](#触发并查找事件) |
| 新机器，已有 ES | [安装](#安装) → [确认规则](#确认规则) → [接入 Elasticsearch](#接入-elasticsearch) → [启动检查](#启动检查) → [触发并查找事件](#触发并查找事件) |
| 已装好，想确认有没有数据 | 先看[运行状态](#运行状态)，再做[两项实测](#触发并查找事件)。已正常上报的主机直接查 Kibana |
| 服务反复重启、规则为空、查不到数据 | [按现象排查](#按现象排查) |
| 维护安装包 | [构建与发布](#构建与发布) |

## 能查到什么

| 运维问题 | 事件来源 | 优先查看的字段 |
|---|---|---|
| 哪台主机、哪个账号启动了什么程序？ | `auditd` 模块收集内核执行事件 | `host.name`、`user.audit.id`、`user.name`、`process.executable`、`process.args`、`event.outcome` |
| 哪个进程改动了受审计的文件？ | 内核文件监视规则，按规则标记过滤 | `tags`、`file.path`、`auditd.paths`、`process.executable`、`user.id` |
| 文件何时变化，内容摘要是否改变？ | `file_integrity` 文件完整性监控（FIM） | `event.action`、`file.path`、`file.hash.sha256` |
| 多套环境的数据如何区分？ | [模板](config/auditbeat-multicast.yml)附加的字段 | `archinfra.environment`、`archinfra.component: security-agent`、`archinfra.agent: auditbeat` |

例如，排查 SSH 配置变化时，先按 `file.path` 找到变化时间，再在同一主机、相近时间查 `tags: "ssh_config"`，核对进程和账号。`user.audit.id` 在有登录会话时可帮助追溯原始登录用户，系统进程可能没有这个值。仅凭时间接近不能确认责任人。

- **执行审计**覆盖基线中的 64 位 `execve/execveat`。Shell 内建的 `cd`、`export` 等通常不会产生独立执行事件。执行成功只表示程序成功启动，不代表业务操作成功。
- **文件完整性**默认用 `fsnotify` 递归监控 `/etc`、`/bin`、`/sbin`、`/usr/bin`、`/usr/sbin`。首次启动扫描并建立基线，摘要算法为 SHA-256，超过 100 MiB 的文件不计算摘要。删除事件可能没有摘要。`fsnotify` 自身不能识别修改者，也不保存文件内容或逐行差异。
- **能力范围**包括采集、整理和输出。告警、检索、长期留存及处置由下游系统负责。包内不安装宿主机 `auditd`、ES、Kibana 或 Kubernetes 组件。默认不启用网络系统调用审计。
- **版本差异**见 [OSS 模块清单](https://github.com/elastic/beats/blob/v9.5.7/auditbeat/include/list.go)和[完整版模块清单](https://github.com/elastic/beats/blob/v9.5.7/x-pack/auditbeat/include/list.go)。只有按需构建的 `default` 包附加 `system` 的 `host/login/package/user` 四个数据集。OSS 模板里的 `add_host_metadata` 仍然能补充主机信息。

> [!IMPORTANT]
> 程序参数可能含口令或令牌。不要把秘密写入命令行参数。限制审计文件、ES 索引和排查日志的访问权限。测试只使用无敏感含义的随机标记。

## 安装

以下命令使用 Bash 和 `sudo`，适用于运行 systemd 的 Linux 主机。需要内核支持 Linux Audit、审计系统调用和 inotify。建议先在一台测试机验收。示例以 Ubuntu 和 systemd 为主，麒麟 V10 及其他发行版需核对服务、工具和路径。目标机可离线安装，需要 Bash、GNU tar、gzip、sha256sum 等常用系统工具，无需 Python、jq 或联网安装依赖。

### 下载并校验

在联网环境下载匹配架构的两个文件，传入目标机同一目录。进入这个目录后，在同一终端按顺序执行。

| `uname -m` | 安装包 | 校验文件 |
|---|---|---|
| `x86_64` | [amd64.run](https://github.com/archinfra/sec_agent_auditbeat/releases/download/v9.5.7-r1/sec-agent-auditbeat-9.5.7-r1-amd64.run) | [amd64.run.sha256](https://github.com/archinfra/sec_agent_auditbeat/releases/download/v9.5.7-r1/sec-agent-auditbeat-9.5.7-r1-amd64.run.sha256) |
| `aarch64` | [arm64.run](https://github.com/archinfra/sec_agent_auditbeat/releases/download/v9.5.7-r1/sec-agent-auditbeat-9.5.7-r1-arm64.run) | [arm64.run.sha256](https://github.com/archinfra/sec_agent_auditbeat/releases/download/v9.5.7-r1/sec-agent-auditbeat-9.5.7-r1-arm64.run.sha256) |

```bash
case "$(uname -m)" in
  x86_64)  arch=amd64 ;;
  aarch64) arch=arm64 ;;
  *)       arch=unsupported ;;
esac
pkg="sec-agent-auditbeat-9.5.7-r1-$arch.run"
sha256sum -c "$pkg.sha256" &&
  chmod +x "$pkg" &&
  "./$pkg" verify &&
  "./$pkg" version
```

看到 `OK` 后核对清单中的 `package_version=9.5.7-r1`、`auditbeat_version=9.5.7`、`distribution=oss` 和本机架构。校验失败或架构不支持时停止安装。`verify` 会解包并执行内置二进制检查版本，所以应先验证下载的 SHA-256。

### 选择审计模式

`auditd.service` 是宿主机的审计守护进程。`auditbeat.modules` 中的 `auditd` 是 Auditbeat 读取 Linux 内核审计事件的模块。两者可以通过多播共存。

```bash
systemctl is-active auditd.service
systemctl is-enabled auditd.service
command -v auditctl && sudo auditctl -s && sudo auditctl -l
```

| 模式 | 适用情况 | 谁管理内核规则 |
|---|---|---|
| `auto`（默认） | 安装时检测 `auditd.service`。运行中或已启用时选多播，否则选单播 | 只在安装时判断，服务启动后不会自动切换 |
| `multicast` 多播 | 已有 auditd 或已有统一规则管理，内核支持多播 | 宿主机管理。Auditbeat 订阅事件，安装器只提供规则样例 |
| `unicast` 单播 | 无其他审计接收者，确认由 Auditbeat 独占管理 | Auditbeat 启动时从 `/etc/auditbeat/audit.rules.d/*.conf` 加载 |

> [!WARNING]
> 自动检测只检查 `auditd.service`。即使没有这个 unit，也可能有其他代理持有内核审计连接。单播加载非空规则时会先清除已有内核规则，接管前先确认现有策略和管理方。已有 auditd 的机器优先保留它，安装器不会自动停用它，也会拒绝在它运行中或已启用时强行选择单播。

### 先安装再配置

新机器建议先只安装文件，选好输出后再启动服务。

```bash
sudo "./$pkg" install --auditd-mode auto --no-start &&
  sudo cat /etc/auditbeat/auditbeat.mode &&
  sudo grep -E 'module:|socket_type:|^output\.' /etc/auditbeat/auditbeat.yml
```

要明确指定模式，把命令中的 `auto` 换成 `multicast` 或 `unicast`，三种选项只选一种。检查 `auditbeat.mode` 和 YAML 的 `socket_type` 是否一致，实际行为由 YAML 决定。

`--no-start` 跳过本次启动或重启，但仍设置开机自启，已有进程也不会被停止。省略该参数会立即启动或重启，安装器在最初约 12 秒检查服务和 PID。默认 ES 地址是 `http://127.0.0.1:9200`，没有本机 ES 时请先选下文的本地文件输出或配置远端 ES。

## 确认规则

[多播规则样例](share/auditd/10-archinfra.rules)和[单播基线](config/audit.rules.d/10-archinfra-base.conf)各有 11 条。前 10 条关注写入和属性变更，最后一条关注程序执行。

| 规则标记 | 监控对象 |
|---|---|
| `identity` | `/etc/passwd`、`/etc/group`、`/etc/shadow`、`/etc/gshadow` |
| `privilege` | `/etc/sudoers`、`/etc/sudoers.d/` |
| `ssh_config` | `/etc/ssh/sshd_config` |
| `network_config` | `/etc/hosts`、`/etc/hostname` |
| `systemd_config` | `/etc/systemd/system/` |
| `command_exec` | 64 位 `execve`、`execveat` |

**单播**只检查包内配置文件。服务启动后再查内核规则，无需执行 `augenrules`。

```bash
sudo cat /etc/auditbeat/audit.rules.d/10-archinfra-base.conf
```

**多播**先确认宿主机 auditd 正在运行，并检查实际生效的规则。若系统只启用了开机自启，当前还未运行，先按宿主机运维流程启动 auditd。

```bash
systemctl is-active auditd.service
sudo auditctl -s
sudo auditctl -l
sudo cat /usr/share/auditbeat/share/auditd/10-archinfra.rules
```

已有等效规则的机器跳过下面的加载步骤，查询时使用现场实际的规则标记。多播不会因为安装了 Auditbeat 就自动增加这 11 条规则。

<details>
<summary>多播主机缺少规则时，如何用 augenrules 加载样例</summary>

仅用于由 `augenrules` 管理的主机。先核对所有监控路径是否存在、是否有重复规则和排除规则。`auditctl -s` 若显示 `enabled 2`，内核策略已锁定，按变更流程安排下次启动加载。`augenrules --load` 会处理整个规则目录，可能影响其他规则。

```bash
src=/usr/share/auditbeat/share/auditd/10-archinfra.rules
dst=/etc/audit/rules.d/10-archinfra.rules
if sudo test -e "$dst"; then
  sudo diff -u "$dst" "$src"
else
  sudo install -o root -g root -m 0600 "$src" "$dst"
fi
sudo augenrules --check
```

已有同名文件时上面只显示差异，不覆盖。`--check` 检查合并结果是否变化，不能代替语法和加载验证。确认全部变更后执行一次加载，再核对结果。

```bash
sudo augenrules --load
sudo auditctl -l
```

</details>

下一步在本地文件和 ES 中选择一个输出。

## 本地文件输出

**没有 ES 时用这条路径。** 让已安装的服务直接把事件写到本机，方便检验内核审计和文件监控。已在正常上报 ES 的生产主机请保留原输出，直接去[触发并查找事件](#触发并查找事件)。

先备份当前配置。新建的目录仅 root 可访问，记下打印的备份位置。

```bash
backup=$(sudo mktemp -d /root/auditbeat-backup.XXXXXXXX) &&
  sudo cp -a /etc/auditbeat "$backup/" &&
  printf '备份目录 %s\n' "$backup" &&
  sudo install -d -o root -g root -m 0700 /var/log/auditbeat/verify &&
  sudoedit /etc/auditbeat/auditbeat.yml
```

将原来的整个 `output.elasticsearch:` 段及其缩进子项替换为下面这段。保留 `auditbeat.modules`、`fields`、`processors` 和 `logging`。同一时间只启用一个输出。

```yaml
output.file:
  path: /var/log/auditbeat/verify
  filename: events
  rotate_every_kb: 10240
  number_of_files: 5
  permissions: 0600
```

文件名带日期或序号，内容为每行一个 JSON 对象。这个目录可能同时包含其他用户的真实审计数据。文件会轮转，切回 ES 后也不会自动补传，验收结束后按现场留存策略处理。若切换正在运行的服务，重启前还要考虑内存队列中未发送的事件。

接着去[启动检查](#启动检查)。以后接入 ES 时，先恢复原来的 ES 输出段，移除 `output.file`，再按下一节设置凭据。

## 接入 Elasticsearch

使用远端 ES 时，先确认网络、DNS、证书信任和目标索引写入权限。首次接入由管理员按集群策略准备模板、生命周期策略和写入账号。日常采集使用专用账号。

```bash
sudoedit /etc/auditbeat/auditbeat.env
sudo chown root:root /etc/auditbeat/auditbeat.env
sudo chmod 0600 /etc/auditbeat/auditbeat.env
```

以下为占位示例，换成现场值。该文件由 systemd 的 `EnvironmentFile` 读取，每行写一个变量，不加 `export`。

```ini
AUDITBEAT_ES_HOST=https://es.example.com:9200
AUDITBEAT_ES_USERNAME=auditbeat_writer
AUDITBEAT_ES_PASSWORD="REPLACE_WITH_SECRET"
AUDITBEAT_ENVIRONMENT=production
```

使用系统已信任的证书时，包内默认 ES 段可以直接使用。使用私有 CA 时，先从可信渠道取得 CA 文件，在其所在目录执行下列命令。

```bash
sudo install -d -m 0755 /etc/auditbeat/certs
sudo install -o root -g root -m 0644 es-ca.crt /etc/auditbeat/certs/es-ca.crt
sudoedit /etc/auditbeat/auditbeat.yml
```

下面是带私有 CA 的完整输出段。使用已信任的 CA 时省略最后一行。连接地址要匹配证书中的主机名，保留证书校验。

```yaml
output.elasticsearch:
  hosts: ["${AUDITBEAT_ES_HOST:http://127.0.0.1:9200}"]
  username: "${AUDITBEAT_ES_USERNAME:}"
  password: "${AUDITBEAT_ES_PASSWORD:}"
  ssl.certificate_authorities: ["/etc/auditbeat/certs/es-ca.crt"]
```

## 启动检查

### 先测试本次配置

直接在终端运行 `auditbeat test output` 不会自动读取本包的 `auditbeat.env`，可能误测 `127.0.0.1:9200`。下面的 Bash 函数用临时 systemd 单元读取同一份环境文件和路径，只运行测试子命令。适用于支持 `systemd-run --wait --pipe` 和 `EnvironmentFile` 属性的主机。

```bash
archinfra_auditbeat_test() {
  sudo systemd-run --quiet --wait --pipe \
    --property=EnvironmentFile=/etc/auditbeat/auditbeat.env \
    --property=WorkingDirectory=/usr/share/auditbeat \
    /usr/bin/auditbeat test "$1" -e \
    -c /etc/auditbeat/auditbeat.yml \
    --path.home /usr/share/auditbeat \
    --path.config /etc/auditbeat \
    --path.data /var/lib/auditbeat \
    --path.logs /var/log/auditbeat
}
archinfra_auditbeat_test config
```

看到 `Config OK` 后，**仅 ES 输出**再运行下面一条。确认显示的是实际 ES 地址，连接、TLS 和服务器响应通过后再继续。不要用 `source` 执行环境文件，也不要把密码填入命令行。

```bash
archinfra_auditbeat_test output
```

配置检查通过仍可能发生模块初始化失败。连通性检查通过也不能证明有实际写入权限，最后要查到刚触发的事件。

### 启动或应用改动

新装或修改 YAML、环境文件后执行。已运行且未改动的主机跳过重启。不要在同一台主机上再启动第二个单播实例。

```bash
sudo systemctl restart auditbeat.service
```

## 运行状态

```bash
sudo systemctl is-enabled auditbeat.service
sudo systemctl show auditbeat.service -p ActiveState -p SubState -p MainPID -p NRestarts
sleep 30
sudo systemctl show auditbeat.service -p ActiveState -p SubState -p MainPID -p NRestarts
sudo journalctl -u auditbeat.service --since "5 minutes ago" -n 80 --no-pager
sudo /usr/bin/auditbeat show auditd-status
sudo /usr/bin/auditbeat show auditd-rules
```

| 检查项 | 通过标准 |
|---|---|
| 服务 | `enabled`、`active`、`running`。两次 `MainPID` 相同且非零，`NRestarts` 不增长 |
| 运行日志 | 无持续退出、审计连接冲突、规则加载失败或输出重试。首次 FIM 扫描耗时取决于文件量 |
| 内核 | 审计已启用，`lost` 计数不持续增加，`backlog` 没有持续堆积 |
| 规则 | 找到执行规则及所需的路径规则。现场可能另有规则或自动生成的排除规则，不能只数行数 |
| 数据 | 下面的命令和文件测试都能在当前输出中查到新事件 |

没有 `auditctl` 也可以用上面的两个 `auditbeat show` 命令。`journalctl` 主要记录服务运行情况，默认不逐条打印采集到的命令和文件事件。

## 触发并查找事件

### 生成同一批测试事件

等模块启动、初始扫描趋于稳定后，在同一个 Bash 终端执行。这里用 `mktemp` 在默认监控范围内创建唯一的空文件，写入两次后删除。只操作新建的测试文件，不修改账号、SSH 或 sudo 配置。若现场禁止在 `/etc` 下建临时文件，请在测试机上进行。

```bash
probe=$(sudo mktemp /etc/archinfra-audit.XXXXXXXXXX) && {
  token=${probe##*/}
  printf '主机 %s  标记 %s  文件 %s\n' "$(hostname)" "$token" "$probe"
  /usr/bin/printf '%s\n' "$token"
  printf 'first\n' | sudo tee "$probe" >/dev/null
  sleep 2
  printf 'second\n' | sudo tee -a "$probe" >/dev/null
  sudo sha256sum "$probe"
  sleep 2
  sudo rm -- "$probe"
}
```

记下终端输出的标记和文件路径，例如 `archinfra-audit.A1b2C3d4E5` 和 `/etc/archinfra-audit.A1b2C3d4E5`。命令测试刻意使用外部程序 `/usr/bin/printf`。文件测试使用 `/etc` 下的临时文件，它由 FIM 监控，无需命中某条内核文件规则。

- **执行事件**应看到 `event.module=auditd`、`process.name=printf`，参数包含本次标记。按本包基线还应有 `tags` 中的 `command_exec`。
- **文件事件**应看到 `event.module=file_integrity` 和本次完整路径。查看 `event.action` 及文件仍存在时的 `file.hash.sha256`。相邻变更可能合并，不要求固定条数。可将最后一次写入的摘要与终端输出比对。

下面是示意结果，只列出判断是否通过所需的字段。两行里的文件名和参数末尾应能对上。

| 事件 | 标记所在的字段 | 示例值 |
|---|---|---|
| `auditd` | `process.args` 中的一个参数 | `archinfra-audit.A1b2C3d4E5` |
| `file_integrity` | `file.path` | `/etc/archinfra-audit.A1b2C3d4E5` |

### 在本地文件中查

仅适用于配置过 `output.file` 的主机。等待约 15 秒，在刚才的终端中运行。如果换了终端，请重新生成测试事件，确保 `$token` 和 `$probe` 都有值。下面只筛选同一标记、同一程序或路径，避免把查询命令自身误判为测试结果。

```bash
sleep 15
sudo ls -lh /var/log/auditbeat/verify
test -n "${token:-}" && test "$probe" = "/etc/$token" &&
  sudo find /var/log/auditbeat/verify -maxdepth 1 -type f -name 'events*' \
    -exec grep -hF -- "$token" {} + |
  grep -E '"module":"auditd"|"module":"file_integrity"' |
  grep -F -e '"name":"printf"' -e "\"path\":\"$probe\""
```

若已安装 `jq`，推荐用下面这条代替原始日志查看，只显示验收需要的字段。它不依赖 JSON 中的空格和字段顺序。

```bash
test -n "${token:-}" && test "$probe" = "/etc/$token" &&
  sudo find /var/log/auditbeat/verify -maxdepth 1 -type f -name 'events*' \
    -exec grep -hF -- "$token" {} + |
  jq -c --arg token "$token" --arg path "$probe" '
    select(
      (.event.module == "auditd" and .process.name == "printf"
        and ((.process.args // []) | index($token) != null))
      or
      (.event.module == "file_integrity" and .file.path == $path)
    ) |
    {time: ."@timestamp", module: .event.module, action: .event.action,
     user: .user.name, program: .process.executable, tags,
     path: .file.path, sha256: .file.hash.sha256}'
```

### 在 ES 或 Kibana 中查

在 Kibana Discover 选择 `auditbeat-*` 数据视图，以 `@timestamp` 为时间字段，范围设为最近 15 分钟。自定义索引或数据流时使用实际名称。替换下列示例标记，再分别运行两条 KQL。

```kql
event.module: "auditd" and process.name: "printf" and process.args: "archinfra-audit.A1b2C3d4E5"
```

```kql
event.module: "file_integrity" and file.path: "/etc/archinfra-audit.A1b2C3d4E5"
```

也可以在 Kibana Dev Tools 的 Console 一次查两类事件。把两个示例值一起换成本次的标记和文件路径。核对返回的主机、环境、时间和 `event.module`。

```http
GET auditbeat-*/_search
{
  "size": 20,
  "sort": [{"@timestamp": "desc"}],
  "_source": ["@timestamp", "host.name", "archinfra.environment", "event.module", "event.action", "tags", "user.name", "user.audit.id", "process.executable", "process.args", "file.path", "file.hash.sha256"],
  "query": {
    "bool": {
      "filter": [{"range": {"@timestamp": {"gte": "now-15m"}}}],
      "should": [
        {"bool": {"filter": [
          {"term": {"event.module": "auditd"}},
          {"term": {"process.name": "printf"}},
          {"term": {"process.args": "archinfra-audit.A1b2C3d4E5"}}
        ]}},
        {"bool": {"filter": [
          {"term": {"event.module": "file_integrity"}},
          {"term": {"file.path": "/etc/archinfra-audit.A1b2C3d4E5"}}
        ]}}
      ],
      "minimum_should_match": 1
    }
  }
}
```

### 多播主机还可交叉核对

若宿主机 auditd 启用了本地审计日志，可用 `ausearch` 查看最近的执行记录。查到记录说明内核和宿主机 auditd 收到了事件，还要在 Auditbeat 当前输出中核对同一标记。

```bash
sudo ausearch -k command_exec -c printf -ts recent -i | grep -F -- "${token:?请先生成测试标记}"
```

从本地文件切回 ES 后，重新生成一批标记再查 ES。**两种事件都能在目标端找到，才算完成这次采集验收。**

## 按现象排查

| 现象 | 先检查什么 | 处理建议 |
|---|---|---|
| `Config OK` 后仍反复重启 | `journalctl -u auditbeat -n 100`、`NRestarts`、`manifest.json` | 若出现 `no metricsets configured for module 'system'` 或 `system/host not found`，按[旧版升级](#旧版升级)处理 |
| 只有文件事件，没有命令事件 | `auditbeat show auditd-status`、`auditbeat show auditd-rules` | 看执行规则、排除规则、接收者和权限。多播检查宿主机 auditd 及其规则，单播检查 `*.conf`。使用外部命令复测 |
| 审计连接占用、`operation not permitted` | 当前模式、内核支持、其他审计代理、容器权限 | 在宿主机检查。多播需要 `CAP_AUDIT_READ`，单播需要 `CAP_AUDIT_CONTROL` 和初始 PID 命名空间。避免停止原有安全服务来抢占连接 |
| 只有命令事件，没有文件事件 | 当前 YAML 的 `paths`、`exclude_files`、文件系统类型、扫描日志 | 确认实际路径在监控范围，测试本地文件系统，避免 NFS。检查 inotify 容量和文件描述符限制 |
| 服务正常但持续重试 `127.0.0.1:9200` | `auditbeat.env` 的地址和当前输出段 | 无 ES 时使用[本地文件输出](#本地文件输出)。有远端 ES 时修改环境文件、测试再重启 |
| `x509`、401、403 | CA 链、证书主机名、认证、索引和模板权限 | 先修复受信任证书或账号权限，不关闭 TLS 校验。连接测试成功后仍需检查写入错误 |
| ES 查不到事件 | 地址、时间同步、数据视图、读权限和写入错误 | 先去掉多余过滤条件，检查 `auditbeat-*` 的新文档，再按最新标记查询 |
| `lost` 增长，或磁盘写入过快 | 内核积压、ES 写入速度、`command_exec` 事件量和首次扫描 | 先定位瓶颈。全量执行审计在繁忙节点可能产生大量事件，先验证容量再扩大范围 |
| 完整版有主机事件却没有软件包事件 | 日志中是否有 `error listing RPM packages` | 同时存在 `/var/lib/rpm` 和 `/var/lib/dpkg` 时，该版本先读 RPM。检查服务账号的数据库访问和 RPM 配置，不删除宿主机软件包数据库 |

## 日常维护

| 位置 | 用途 |
|---|---|
| `/usr/bin/auditbeat` | 官方可执行文件 |
| `/etc/systemd/system/auditbeat.service` | [服务定义](systemd/auditbeat.service)，失败后 5 秒重启，`LimitNOFILE=65536` |
| `/etc/auditbeat/auditbeat.yml`、`auditbeat.env`、`auditbeat.mode` | 采集和输出配置、连接凭据、安装时选择的模式 |
| `/etc/auditbeat/audit.rules.d/*.conf` | 单播使用的规则 |
| `/usr/share/auditbeat/share/auditd/10-archinfra.rules` | 多播样例，由宿主机规则管理方决定是否加载 |
| `/var/lib/auditbeat/` | 运行状态、文件基线等。不要当作可随手清空的日志目录或可靠的离线事件仓库 |
| `/var/log/auditbeat/` | 预留日志路径。本包的运行日志由 journald 接收，只有显式配置了文件输出才会在指定位置保存事件 |
| `/usr/share/auditbeat/manifest.json` | 包版本、上游版本、架构、发行版、上游地址及校验值 |
| `/usr/share/doc/sec-agent-auditbeat/` | 随包安装说明和上游许可文件 |

```bash
sudo systemctl status auditbeat.service --no-pager
sudo journalctl -fu auditbeat.service
```

按 `Ctrl+C` 退出日志跟踪，不会停止服务。修改 YAML 或环境文件后重新做配置检查并重启服务。只有变更 systemd 单元文件才需要额外执行 `sudo systemctl daemon-reload`。

**增加监控范围。** 例如要监控某个应用的配置目录，可在 `file_integrity.paths` 的现有列表中追加一个已存在的本地目录，保留原有路径，再重启并创建测试文件验证。若需要追查操作进程，应分别评估对应的 Linux Audit 规则。可选的 [connect/bind 样例](examples/90-network-connect.conf.example)安装到 `/usr/share/auditbeat/examples/`，只在评估日志量后按当前模式引入。

## 旧版升级

从 `v9.5.7` 升级时，先按[下载并校验](#下载并校验)准备新包及 `pkg` 变量。保留原审计模式和自定义配置，尤其是 ES 地址、CA、过滤器和额外规则。

```bash
sudo cat /usr/share/auditbeat/manifest.json
sudo grep -E 'module:|socket_type:|^output\.' /etc/auditbeat/auditbeat.yml
mode=$(sudo cat /etc/auditbeat/auditbeat.mode)
printf '当前模式 %s\n' "$mode"
backup=$(sudo mktemp -d /root/auditbeat-upgrade.XXXXXXXX) &&
  sudo cp -a /etc/auditbeat "$backup/" &&
  printf '备份目录 %s\n' "$backup"
```

1. 确认备份成功，`mode` 为 `multicast` 或 `unicast` 且与实际 YAML 一致。模式文件缺失或不一致时，先确认谁管理规则。
2. 若目标为 OSS，检查 YAML。仍含 `- module: system` 时用 `sudoedit /etc/auditbeat/auditbeat.yml` 删除该项及其缩进子项，保留后面的顶层 `fields`、`processors` 和输出配置。已移除的主机无需再改。把 `datasets` 改成 `metricsets` 无法补上缺失的模块。
3. 执行下面的升级命令。安装器保留现有配置，检测到旧 YAML 中声明的 `system` 时会在替换程序前拒绝继续。外部引用的配置文件还需单独检查。已有服务会重启，请在合适的变更窗口操作。

```bash
case "$mode" in
  multicast|unicast) sudo "./$pkg" install --auditd-mode "$mode" ;;
  *) printf '请先核实原审计模式，未执行升级\n' >&2 ;;
esac
```

升级后复查 `manifest.json`、[运行状态](#运行状态)和[两项测试](#触发并查找事件)。失败时先检查日志和备份差异，保留可运行的配置。不要直接恢复含 `system` 的旧 OSS 模板。

**谨慎使用 `--force-config`。** 它会备份并替换主 YAML，单播时还会替换 `10-archinfra-base.conf`，但保留 `auditbeat.env`。仅在明确要恢复模板时使用。切换到完整版也会保留已有 YAML，想新增 `system` 采集需审阅并合并[配置片段](config/system.yml.inc)。

## 卸载

用已校验且匹配本机架构的安装包操作。普通卸载会停止并禁用服务，移除程序、单元和随包文件，保留配置和运行状态。

```bash
sudo "./$pkg" uninstall
```

追加 `--purge` 会同时删除 `/etc/auditbeat`、`/var/lib/auditbeat` 和 `/var/log/auditbeat`，包括凭据、文件基线和本文的本地测试事件。先确认备份和留存要求。卸载不清理宿主机 `/etc/audit/rules.d`，不自动切换审计接收者。卸载前安排好后续审计接管，卸载后重新核对内核规则和接收进程。

## 构建与发布

本仓库打包上游官方二进制，不修改 Beats 源码。构建主机需能访问 `artifacts.elastic.co`，准备 Bash、curl、file、GNU tar、gzip、sha512sum、sha256sum、sed 等 GNU 工具。冒烟测试另外需要 Python 3 和 PyYAML。目标机只需离线安装包。

```bash
bash build.sh --arch all
bash build.sh --arch amd64 --version 9.5.7 --distribution default
```

- `--arch` 支持 `amd64`、`arm64`、`all`。默认 `--distribution oss`，输出至 `dist/`，可用 `--out-dir` 指定其他位置。构建器下载并核验上游 SHA-512，检查架构，生成 `.run` 及 `.sha256`。交叉打包会跳过异架构二进制执行。
- `VERSION` 固定上游版本，`PACKAGE_REVISION` 记录打包修订号。发布标签遵循 `v<VERSION>-r<PACKAGE_REVISION>`。完整版使用独立的 `-default-` 文件名，分发前请核对随包许可。
- `"./$pkg" help` 显示子命令，`"./$pkg" unpack --dest ./auditbeat-unpacked` 可在本机匹配架构的空目录解包检查，不安装服务。

在原生 amd64 构建机上运行下面两条测试。arm64 需构建对应的完整版，并将文件名和架构参数一同替换。

```bash
bash tests/smoke.sh dist/sec-agent-auditbeat-9.5.7-r1-amd64.run amd64 9.5.7 oss
bash tests/smoke.sh dist/sec-agent-auditbeat-9.5.7-r1-default-amd64.run amd64 9.5.7 default
```

[GitHub Actions](.github/workflows/offline-package.yml) 在 PR 上对两种架构、两种发行版、两种审计模式检查实际包内配置，PR 只上传 OSS 产物。主分支推送会构建并上传产物。匹配的版本标签或以 `release:` 开头的主分支提交触发公开发布。手动构建可以选择上游版本和发行版。

[运行时测试](tests/runtime.py) 使用临时目录和控制台输出，要求收到真实文件事件。完整版还要求出现主机、用户和软件包事件。测试不接管运行器的内核审计接口，使用空登录记录文件，关闭密码变化检测。在同时带有 RPM 和 dpkg 的 Ubuntu 运行器上，CI 单独初始化临时 RPM 数据库。内核规则、真实登录、特权采集及 ES 入库需要在目标环境单独验收。

### 参考资料

[随包安装指南](docs/INSTALL.md) · [Linux 审计模块](https://www.elastic.co/docs/reference/beats/auditbeat/auditbeat-module-auditd) · [文件完整性](https://www.elastic.co/docs/reference/beats/auditbeat/auditbeat-module-file_integrity) · [系统模块](https://www.elastic.co/docs/reference/beats/auditbeat/auditbeat-module-system) · [本地文件输出](https://www.elastic.co/docs/reference/beats/auditbeat/file-output) · [ES 输出](https://www.elastic.co/docs/reference/beats/auditbeat/elasticsearch-output) · [命令参考](https://www.elastic.co/docs/reference/beats/auditbeat/command-line-options) · [augenrules](https://man7.org/linux/man-pages/man8/augenrules.8.html)

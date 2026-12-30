#!/usr/bin/env bash
set -Eeuo pipefail
ROOT="$(cd -- "$(dirname -- "$0")" && pwd)"
cd "$ROOT"
PKG="sec-agent-auditbeat"
REVISION="$(tr -d '[:space:]' < PACKAGE_REVISION)"
VERSION="$(tr -d '[:space:]' < "$ROOT/VERSION")"
ARCH=""
DIST="oss"
OUT="$ROOT/dist"
die(){ echo "[build][ERROR] $*" >&2; exit 1; }
log(){ echo "[build] $*"; }

while (($#)); do
  case "$1" in
    --arch) [[ $# -ge 2 ]] || die "missing --arch"; ARCH="$2"; shift 2 ;;
    --version) [[ $# -ge 2 ]] || die "missing --version"; VERSION="$2"; shift 2 ;;
    --distribution) [[ $# -ge 2 ]] || die "missing --distribution"; DIST="$2"; shift 2 ;;
    --out-dir) [[ $# -ge 2 ]] || die "missing --out-dir"; OUT="$2"; shift 2 ;;
    -h|--help) echo "./build.sh --arch amd64|arm64|all [--version VERSION] [--distribution oss|default]"; exit 0 ;;
    *) die "unknown argument: $1" ;;
  esac
done
[[ "$ARCH" == amd64 || "$ARCH" == arm64 || "$ARCH" == all ]] || die "--arch amd64|arm64|all is required"
[[ "$DIST" == oss || "$DIST" == default ]] || die "--distribution must be oss or default"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+([.-][A-Za-z0-9.-]+)?$ ]] || die "invalid version"
[[ "$REVISION" =~ ^[1-9][0-9]*$ ]] || die "invalid PACKAGE_REVISION"
PACKAGE_VERSION="$VERSION-r$REVISION"
SUFFIX=""
if [[ "$DIST" == default ]]; then
  [[ -s config/system.yml.inc ]] || die "missing system module fragment"
  SUFFIX="-default"
fi
for cmd in sed curl tar gzip file sha512sum sha256sum awk find install grep; do command -v "$cmd" >/dev/null || die "missing command: $cmd"; done
for path in install.sh config/auditbeat-multicast.yml config/auditbeat-unicast.yml config/audit.rules.d/10-archinfra-base.conf share/auditd/10-archinfra.rules systemd/auditbeat.service examples/90-network-connect.conf.example docs/INSTALL.md; do
  [[ -f "$ROOT/$path" ]] || die "missing file: $path"
done
bash -n "$ROOT/install.sh"
[[ "$(grep -c '^__PAYLOAD_BELOW__$' "$ROOT/install.sh")" == 1 ]] || die "installer payload marker must appear once"
HOST_ARCH="$(uname -m)"
case "$HOST_ARCH" in x86_64) HOST_ARCH=amd64 ;; aarch64) HOST_ARCH=arm64 ;; *) HOST_ARCH=unknown ;; esac

build_one() {
  local arch="$1" mode profile upstream_arch archive url checksum tmp bin bin_dir desc name
  case "$arch" in amd64) upstream_arch=x86_64 ;; arm64) upstream_arch=arm64 ;; esac
  if [[ "$DIST" == oss ]]; then archive="auditbeat-oss-$VERSION-linux-$upstream_arch.tar.gz"; else archive="auditbeat-$VERSION-linux-$upstream_arch.tar.gz"; fi
  url="https://artifacts.elastic.co/downloads/beats/auditbeat/$archive"
  tmp="$(mktemp -d "/tmp/$PKG-$arch.XXXXXX")"
  trap 'rm -rf -- "$tmp"' RETURN
  curl --fail --location --retry 3 --connect-timeout 20 -o "$tmp/$archive" "$url"
  curl --fail --location --retry 3 --connect-timeout 20 -o "$tmp/$archive.sha512" "$url.sha512"
  checksum="$(awk 'NF {print $1; exit}' "$tmp/$archive.sha512")"
  [[ "$checksum" =~ ^[A-Fa-f0-9]{128}$ ]] || die "invalid upstream SHA-512"
  echo "$checksum  $tmp/$archive" | sha512sum -c -
  mkdir "$tmp/upstream" "$tmp/payload"
  tar -xzf "$tmp/$archive" -C "$tmp/upstream"
  bin="$(find "$tmp/upstream" -type f -name auditbeat -perm -u+x -print -quit)"
  [[ -n "$bin" ]] || die "Auditbeat binary missing in upstream archive"
  bin_dir="$(dirname "$bin")"
  desc="$(file -b "$bin")"
  if [[ "$arch" == amd64 ]]; then [[ "$desc" == *x86-64* || "$desc" == *x86_64* ]] || die "wrong amd64 binary: $desc"; else [[ "$(echo "$desc" | tr '[:upper:]' '[:lower:]')" == *aarch64* ]] || die "wrong arm64 binary: $desc"; fi
  install -D -m 0755 "$bin" "$tmp/payload/bin/auditbeat"
  mkdir -p "$tmp/payload/share/upstream" "$tmp/payload/config/audit.rules.d" "$tmp/payload/share/auditd" "$tmp/payload/systemd" "$tmp/payload/examples" "$tmp/payload/docs"
  for f in LICENSE.txt NOTICE.txt; do [[ ! -f "$bin_dir/$f" ]] || install -m 0644 "$bin_dir/$f" "$tmp/payload/share/upstream/$f"; done
  [[ -s "$tmp/payload/share/upstream/LICENSE.txt" ]] || die "upstream LICENSE.txt missing"
  for f in fields.yml auditbeat.reference.yml; do [[ ! -f "$bin_dir/$f" ]] || install -m 0644 "$bin_dir/$f" "$tmp/payload/$f"; done
  for mode in multicast unicast; do
    profile="config/auditbeat-$mode.yml"
    if [[ "$DIST" == default ]]; then
      sed '/^auditbeat\.modules:$/r config/system.yml.inc' "$profile" > "$tmp/payload/$profile"
      grep -qx '  - module: system' "$tmp/payload/$profile" || die "missing system in $profile"
    else
      if grep -Eq '^[[:space:]]*-[[:space:]]+module:[[:space:]]+system([[:space:]]|$)' "$profile"; then
        die "OSS profile $profile cannot enable system"
      fi
      install -m 0644 "$profile" "$tmp/payload/$profile"
    fi
  done
  install -m 0644 config/audit.rules.d/10-archinfra-base.conf "$tmp/payload/config/audit.rules.d/"
  install -m 0644 share/auditd/10-archinfra.rules "$tmp/payload/share/auditd/"
  install -m 0644 systemd/auditbeat.service "$tmp/payload/systemd/"
  install -m 0644 examples/90-network-connect.conf.example "$tmp/payload/examples/"
  install -m 0644 docs/INSTALL.md "$tmp/payload/docs/"
  cat > "$tmp/payload/manifest.json" <<EOF
{
  "package": "$PKG",
  "package_version": "$PACKAGE_VERSION",
  "auditbeat_version": "$VERSION",
  "distribution": "$DIST",
  "architecture": "$arch",
  "upstream_archive": "$archive",
  "upstream_url": "$url",
  "upstream_sha512": "$checksum"
}
EOF
  if [[ "$HOST_ARCH" == "$arch" ]]; then
    "$tmp/payload/bin/auditbeat" version | grep -F "$VERSION"
    for mode in multicast unicast; do
      "$tmp/payload/bin/auditbeat" test config -e -c "$tmp/payload/config/auditbeat-$mode.yml" --path.home "$tmp/payload" --path.config "$tmp/payload/config" --path.data "$tmp/data-$mode" --path.logs "$tmp/logs-$mode"
    done
  else
    log "cross-architecture package: skipped binary execution on $HOST_ARCH"
  fi
  mkdir -p "$OUT"
  name="$PKG-$PACKAGE_VERSION$SUFFIX-$arch.run"
  (cd "$tmp/payload" && tar --sort=name --mtime='@0' --owner=0 --group=0 --numeric-owner -cf - .) | gzip -n > "$tmp/payload.tar.gz"
  cat install.sh "$tmp/payload.tar.gz" > "$OUT/$name"
  chmod 0755 "$OUT/$name"
  (cd "$OUT" && sha256sum "$name" > "$name.sha256" && sha256sum -c "$name.sha256")
  log "built $OUT/$name"
}
case "$ARCH" in all) build_one amd64; build_one arm64 ;; amd64|arm64) build_one "$ARCH" ;; esac

#!/usr/bin/env bash
set -Eeuo pipefail

ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
PACKAGE_NAME="sec-agent-auditbeat"
DEFAULT_VERSION="$(tr -d '[:space:]' < "${ROOT_DIR}/VERSION")"

ARCH="all"
VERSION="${DEFAULT_VERSION}"
DISTRIBUTION="oss"
SOURCE_TARBALL=""
OUT_DIR="${ROOT_DIR}/dist"
SKIP_BINARY_TEST=0

log() { printf '[build] %s\n' "$*"; }
die() { printf '[build][ERROR] %s\n' "$*" >&2; exit 1; }

usage() {
  cat <<'USAGE'
Usage:
  ./build.sh --arch amd64|arm64|all [options]

Options:
  --arch <arch>                 Target architecture (required)
  --version <version>           Upstream Auditbeat version (default: VERSION)
  --distribution <oss|default>  Upstream distribution (default: oss)
  --source-tarball <path>       Use a local upstream tarball (for reproducible tests)
  --out-dir <path>              Output directory (default: ./dist)
  --skip-binary-test            Skip native Auditbeat version/config checks
  -h, --help                    Show this help

The build downloads the official Elastic tarball and its .sha512 sidecar,
verifies the upstream checksum, then embeds the binary and notices in a
self-extracting offline .run installer.
USAGE
}

while (($#)); do
  case "$1" in
    --arch) ARCH="${2:?missing value for --arch}"; shift 2 ;;
    --version) VERSION="${2:?missing value for --version}"; shift 2 ;;
    --distribution) DISTRIBUTION="${2:?missing value for --distribution}"; shift 2 ;;
    --source-tarball) SOURCE_TARBALL="${2:?missing value for --source-tarball}"; shift 2 ;;
    --out-dir) OUT_DIR="${2:?missing value for --out-dir}"; shift 2 ;;
    --skip-binary-test) SKIP_BINARY_TEST=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) die "unknown argument: $1" ;;
  esac
done

[[ -n "${ARCH}" ]] || { usage; die "--arch is required"; }
[[ "${ARCH}" == "amd64" || "${ARCH}" == "arm64" || "${ARCH}" == "all" ]] || die "unsupported architecture: ${ARCH}"
[[ "${DISTRIBUTION}" == "oss" || "${DISTRIBUTION}" == "default" ]] || die "distribution must be oss or default"
[[ "${VERSION}" =~ ^[0-9]+\.[0-9]+\.[0-9]+([.-][A-Za-z0-9.-]+)?$ ]] || die "invalid version: ${VERSION}"

for cmd in curl tar sha512sum sha256sum awk find install; do
  command -v "${cmd}" >/dev/null 2>&1 || die "required command not found: ${cmd}"
done

[[ -f "${ROOT_DIR}/install.sh" ]] || die "install.sh not found"
[[ -f "${ROOT_DIR}/config/auditbeat-multicast.yml" ]] || die "multicast config not found"
[[ -f "${ROOT_DIR}/config/auditbeat-unicast.yml" ]] || die "unicast config not found"
[[ -f "${ROOT_DIR}/config/audit.rules.d/10-archinfra-base.conf" ]] || die "baseline audit rules not found"
[[ -f "${ROOT_DIR}/systemd/auditbeat.service" ]] || die "systemd unit not found"
[[ -f "${ROOT_DIR}/share/auditd/10-archinfra.rules" ]] || die "auditd rules example not found"
[[ -f "${ROOT_DIR}/docs/INSTALL.md" ]] || die "install documentation not found"
[[ -f "${ROOT_DIR}/examples/90-network-connect.conf.example" ]] || die "network rule example not found"

bash -n "${ROOT_DIR}/install.sh" || die "install.sh syntax check failed"
marker_count="$(grep -c '^__PAYLOAD_BELOW__$' "${ROOT_DIR}/install.sh" || true)"
[[ "${marker_count}" == "1" ]] || die "install.sh must contain exactly one __PAYLOAD_BELOW__ marker"

native_arch="$(uname -m)"
case "${native_arch}" in
  x86_64|amd64) native_arch="amd64" ;;
  aarch64|arm64) native_arch="arm64" ;;
  *) native_arch="unknown" ;;
esac

build_one() {
  local arch="$1"
  local upstream_arch archive_name archive_url checksum_url
  local work_dir payload_dir extract_dir auditbeat_bin upstream_dir
  local source_sha512 source_file output_name output_path

  case "${arch}" in
    amd64) upstream_arch="x86_64" ;;
    arm64) upstream_arch="arm64" ;;
    *) die "unsupported target arch: ${arch}" ;;
  esac

  if [[ "${DISTRIBUTION}" == "oss" ]]; then
    archive_name="auditbeat-oss-${VERSION}-linux-${upstream_arch}.tar.gz"
  else
    archive_name="auditbeat-${VERSION}-linux-${upstream_arch}.tar.gz"
  fi
  archive_url="https://artifacts.elastic.co/downloads/beats/auditbeat/${archive_name}"
  checksum_url="${archive_url}.sha512"

  work_dir="$(mktemp -d "${TMPDIR:-/tmp}/${PACKAGE_NAME}-${arch}.XXXXXX")"
  payload_dir="${work_dir}/payload"
  extract_dir="${work_dir}/upstream"
  mkdir -p "${payload_dir}" "${extract_dir}"

  if [[ -n "${SOURCE_TARBALL}" ]]; then
    [[ -f "${SOURCE_TARBALL}" ]] || die "local source tarball not found: ${SOURCE_TARBALL}"
    source_file="${SOURCE_TARBALL }"
    source_sha512="$(sha512sum "${source_file}" | awk '{print $1}')"
    log "using local upstream tarball: ${source_file}"
  else
    source_file="${work_dir}/${archive_name}"
    log "downloading ${archive_url}"
    curl --fail --location --retry 3 --retry-delay 2 --connect-timeout 20 \
      --output "${source_file}" ${archive_url}" || die "failed to download upstream Auditbeat archive"
    log "downloading upstream SHA-512 sidecar"
    curl --fail --location --retry 3 --retry-delay 2 --connect-timeout 20 \
      --output "${source_file}.sha512" "${checksum_url}" || die "failed to download upstream checksum: ${checksum_url}"
    local expected_sha512 actual_sha512
    expected_sha512="$(awk 'NF {print $1; exit}' "${source_file}.sha512")"
    actual_sha512="$(sha512sum "${source_file}" | awk '{print $1}')"
    [[ -n "${expected_sha512}" ]] || die "upstream SHA-512 sidecar is empty"
    [[ "${actual_sha512}" == "${expected_sha512}" ]] || die "upstream SHA-512 verification failed for ${archive_name}"
    source_sha512="${actual_sha512}"
  fi

  log "extracting upstream archive"
  tar -xzf "${source_file}" -C "${extract_dir}" || die "failed to extract upstream archive"
  auditbeat_bin="$(find "${extract_dir}" -type f -name auditbeat -perm -u+x -print -quit)"
  [[ -n "${auditbeat_bin}" && -x "${auditbeat_bin}" ]] || die "upstream archive does not contain an executable auditbeat"
  upstream_dir="$(dirname "${auditbeat_bin}")"

  install -D -m 0755 "${auditbeat_bin}" "${payload_dir}/bin/auditbeat"
  mkdir -p "${payload_dir}/share/upstream"
  for notice in LICENSE.txt NOTICE.txt; do
    if [[ -f "${upstream_dir}/${notice}" ]]; then
      install -m 0644 "${upstream_dir}/${notice}" "${payload_dir}/share/upstream/${notice}"
    fi
  done
  [[ -s "${payload_dir}/share/upstream/LICENSE.txt" ]] || die "upstream archive is missing LICENSE.txt"
  if [[ -f "${upstream_dir}/fields.yml" ]]; then
    install -m 0644 "${upstream_dir}/fields.yml" "${payload_dir}/share/upstream/fields.yml"
  fi
  if [[ -f "${upstream_dir}/auditbeat.reference.yml" ]]; then
    install -m 0644 "${upstream_dir}/auditbeat.reference.yml" "${payload_dir}/share/upstream/auditbeat.reference.yml"
  fi

  mkdir -p "${payload_dir}/config/audit.rules.d" \
           "${payload_dir}/share/auditd" \
           "${payload_dir}/systemd" \
           "${payload_dir}/docs"
  install -m 0644 "${ROOT_DIR}/config/auditbeat-multicast.yml" "${payload_dir}/config/auditbeat-multicast.yml"
  install -m 0644 "${ROOT_DIR}/config/auditbeat-unicast.yml" "${payload_dir}/config/auditbeat-unicast.yml"
  install -m 0644 "${ROOT_DIR}/config/audit.rules.d/10-archinfra-base.conf" "${payload_dir}/config/audit.rules.d/10-archinfra-base.conf"
  install -m 0644 "${ROOT_DIR}/share/auditd/10-archinfra.rules" "${payload_dir}/share/auditd/10-archinfra.rules"
  install -m 0644 "${ROOT_DIR}/systemd/auditbeat.service" "${payload_dir}/systemd/auditbeat.service"
  install -m 0644 "${ROOT_DIR}/docs/INSTALL.md" "${payload_dir}/docs/INSTALL.md"
  install -m 0644 "${ROOT_DIR}/examples/90-network-connect.conf.example" "${payload_dir}/docs/90-network-connect.conf.example"

  cat > "${payload_dir}/manifest.json" <<MANIFEST
{
  "package": "${PACKAGE_NAME}",
  "package_version": "${VERSION}",
  "auditbeat_version": "${VERSION}",
  "distribution": "${DISTRIBUTION}",
  "architecture": "${arch}",
  "upstream_archive": "${archive_name}",
  "upstream_url": "${archive_url}",
  "upstream_sha512": "${source_sha512}"
}
MANIFEST

  if [[ "${SKIP_BINARY_TEST}" -eq 0 && "${native_arch}" == "${arch}" ]]; then
    local reported_version
    reported_version="$("${payload_dir}/bin/auditbeat" version 2>&1 || true)"
    printf '%s' "${reported_version}" | grep -F "${VERSION}" >/dev/null || {
      printf '%s\n' "${reported_version}" >&2
      die "Auditbeat binary version does not match ${VERSION}"
    }
    "${payload_dir}/bin/auditbeat" test config \
      -e \
      -c "${ROOT_DIR}/config/auditbeat-multicast.yml" \
      --path.home "${upstream_dir}" \
      --path.config "${ROOT_DIR}/config" \
      --path.data "${work_dir}/test-data" \
      --path.logs "${work_dir}/test-logs" || die "multicast config validation failed"
    "${payload_dir}/bin/auditbeat" test config \
      -e \
      -c "${ROOT_DIR}/config/auditbeat-unicast.yml" \
      --path.home "${upstream_dir}" \
      --path.config "${ROOT_DIR}/config" \
      --path.data "${work_dir}/test-data-unicast" \
      --path.logs "${work_dir}/test-logs-unicast" || die "unicast config validation failed"
  elif [[ "${SKIP_BINARY_TEST}" -eq 0 ]]; then
    log "skipping binary execution: build host ${native_arch}, target ${arch}"
  fi

  output_name="${PACKAGE_NAME}-${VERSION}-${DISTRIBUTION}-${arch}.run"
  output_path="${OUT_DIR}/${output_name}"
  mkdir -p "${OUT_DIR}"

  tar -czf "${work_dir}/payload.tar.gz" -C "${payload_dir}" .
  tar -tzf "${work_dir}/payload.tar.gz" >/dev/null || die "payload archive validation failed"

  cat "${ROOT_DIR}/install.sh" "${work_dir}/payload.tar.gz" > "${output_path}"
  chmod 0755 "${output_path}"
  (
    cd "${OUT_DIR}"
    sha256sum "${output_name}" > "${output_name}.sha256"
    sha256sum -c "${output_name}.sha256"
  )

  log "created ${output_path}"
  ls -lh "${output_path}" "${output_path}.sha256"
  rm -rf "${work_dir}"
}

case "${ARCH}" in
  all)
    build_one amd64
    build_one arm64
    ;;
  amd64|arm64)
    build_one "${ARCH}"
    ;;
esac

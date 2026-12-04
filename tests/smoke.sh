#!/usr/bin/env bash
set -Eeuo pipefail
ROOT_DIR="$(cd -- "$(dirname -- "$0")/.." && pwd)"
if [[ $# -lt 3 ]]; then echo "usage: tests/smoke.sh <package.run> <arch> <version>" >&2; exit 2; fi
PACKAGE="$1"
EXPECTED_ARCH="$2"
EXPECTED_VERSION="$3"
[[ -f "$PACKAGE" ]] || { echo "package not found: $PACKAGE" >&2; exit 1; }
bash -n "$ROOT_DIR/install.sh"
"$PACKAGE" help >/dev/null
"$PACKAGE" verify
"$PACKAGE" version | grep -F "$EXPECTED_VERSION" >/dev/null
TMP_DIR="$(mktemp -d)"
trap 'rm -rf -- "$TMP_DIR"' EXIT
PAYLOAD="$TMP_DIR/payload"
"$PACKAGE" unpack --dest "$PAYLOAD"
ACTUAL_ARCH="$(awk -F '"' '$2 == "architecture" {print $4; exit}' "$PAYLOAD/manifest.json")"
[[ "$ACTUAL_ARCH" == "$EXPECTED_ARCH" ]] || { echo "expected $EXPECTED_ARCH, got $ACTUAL_ARCH" >&2; exit 1; }
"$PAYLOAD/bin/auditbeat" version | grep -F "$EXPECTED_VERSION" >/dev/null
for PROFILE in multicast unicast; do
  "$PAYLOAD/bin/auditbeat" test config -e -c "$PAYLOAD/config/auditbeat-$PROFILE.yml" \
    --path.home "$PAYLOAD" --path.config "$PAYLOAD/config" \
    --path.data "$TMP_DIR/data-$PROFILE" --path.logs "$TMP_DIR/logs-$PROFILE"
done
echo "[smoke] $PACKAGE passed ($EXPECTED_ARCH, Auditbeat $EXPECTED_VERSION)"

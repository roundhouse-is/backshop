#!/usr/bin/env bash
# Lays down the docs renderer in site/.toolchain for a host with no container runtime, which is
# what a Cloudflare build image is: the latest okf-wiki release, verified against the
# checksums.txt published with it. The release archive carries the Mermaid runtime the docs'
# diagrams need. The Makefile picks the directory up on its own.
set -euo pipefail

REPO="https://github.com/abn/okf-wiki"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OUT="$SCRIPT_DIR/.toolchain"

case "$(uname -s)-$(uname -m)" in
  Linux-x86_64) target=linux_amd64 ;;
  Linux-aarch64 | Linux-arm64) target=linux_arm64 ;;
  Darwin-x86_64) target=darwin_amd64 ;;
  Darwin-arm64) target=darwin_arm64 ;;
  *) echo "error: no okf-wiki release for $(uname -s) $(uname -m)" >&2; exit 1 ;;
esac

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

echo "==> Fetching the latest okf-wiki release ($target)"
archive="okf-wiki_${target}.tar.gz"
curl -fsSL --retry 3 -o "$work/$archive" "$REPO/releases/latest/download/$archive"
curl -fsSL --retry 3 -o "$work/checksums.txt" "$REPO/releases/latest/download/checksums.txt"
(cd "$work" && grep "/$archive\$" checksums.txt | sha256sum --check --status -) \
  || { echo "error: $archive does not match the release's checksums.txt" >&2; exit 1; }
tar -xzf "$work/$archive" -C "$work"

rm -rf "$OUT"
mkdir -p "$OUT/bin"
install -m 0755 "$work/okf-wiki_${target}/okf-wiki" "$OUT/bin/okf-wiki"
cp -r "$work/okf-wiki_${target}/mermaid" "$OUT/mermaid"

echo "==> Renderer ready: $OUT"

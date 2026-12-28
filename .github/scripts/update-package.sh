#!/usr/bin/env bash
# Moves pkgs/<package>/source.json to the package's latest upstream release:
# its version and the hashes of what it downloads. Prints the new version, or
# nothing when the package is already current; exits 75 when the latest
# release's downloads are not up yet. The packages workflow runs it
# once a day; by hand:
#
#   .github/scripts/update-package.sh orca && nix build .#orca
#
# Needs curl, jq, nix and an authenticated gh.
set -euo pipefail

pkg=${1:?usage: update-package.sh <orca|claude-code|agent-browser|gcx|orca-otel-exporter>}
cd "$(git rev-parse --show-toplevel)"
file=pkgs/$pkg/source.json
current=$(jq -r .version "$file")

latest_release() { gh api "repos/$1/releases/latest" --jq '.tag_name | ltrimstr("v")'; }
prefetch() { nix store prefetch-file --json "$1" | jq -r .hash; }
# A release can be published before its assets finish uploading: leave
# source.json alone, exit 75 so the workflow changes nothing, and let the
# next run pick it up.
require() {
  if ! curl -fsSIL -o /dev/null "$1"; then
    echo "$pkg $version: $1 is not available yet" >&2
    exit 75
  fi
}

claude_dist=https://storage.googleapis.com/claude-code-dist-86c565f3-f756-42ad-8dfa-d59b1c096819/claude-code-releases

case "$pkg" in
  orca) version=$(latest_release stablyai/orca) ;;
  claude-code) version=$(curl -fsS "$claude_dist/latest") ;;
  agent-browser) version=$(latest_release vercel-labs/agent-browser) ;;
  gcx) version=$(latest_release grafana/gcx) ;;
  orca-otel-exporter) version=$(latest_release flpdorea/orca-otel-exporter) ;;
  *) echo "unknown package: $pkg" >&2; exit 2 ;;
esac

# The version ends up in a branch name, a commit and a pull request title.
if ! [[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "$pkg: unexpected version '$version'" >&2
  exit 1
fi
[ "$version" != "$current" ] || exit 0

case "$pkg" in
  orca)
    url=https://github.com/stablyai/orca/releases/download/v$version/orca-ide_${version}_amd64.deb
    require "$url"
    hash=$(prefetch "$url")
    jq -n --arg v "$version" --arg h "$hash" '{version: $v, hash: $h}' >"$file"
    ;;
  claude-code)
    # Anthropic publishes each version's SHA-256, so nothing is downloaded.
    require "$claude_dist/$version/manifest.json"
    checksum=$(curl -fsS "$claude_dist/$version/manifest.json" | jq -r '.platforms["linux-x64"].checksum')
    hash=$(nix hash convert --hash-algo sha256 --to sri "$checksum")
    jq -n --arg v "$version" --arg h "$hash" '{version: $v, hash: $h}' >"$file"
    ;;
  agent-browser)
    url=https://github.com/vercel-labs/agent-browser/releases/download/v$version/agent-browser-linux-x64
    require "$url"
    hash=$(prefetch "$url")
    skills=$(nix flake prefetch --json "github:vercel-labs/agent-browser/v$version" | jq -r .hash)
    jq -n --arg v "$version" --arg h "$hash" --arg s "$skills" '{version: $v, hash: $h, skillsHash: $s}' >"$file"
    ;;
  gcx)
    # Each release lists its files' SHA-256, so nothing is downloaded.
    url=https://github.com/grafana/gcx/releases/download/v$version
    tarball=gcx_${version}_linux_amd64.tar.gz
    require "$url/$tarball"
    require "$url/gcx_${version}_checksums.txt"
    checksum=$(curl -fsSL "$url/gcx_${version}_checksums.txt" | awk -v f="$tarball" '$2 == f {print $1}')
    hash=$(nix hash convert --hash-algo sha256 --to sri "$checksum")
    jq -n --arg v "$version" --arg h "$hash" '{version: $v, hash: $h}' >"$file"
    ;;
  orca-otel-exporter)
    # The plugin's files at the tag, as fetchFromGitHub unpacks them.
    hash=$(nix flake prefetch --json "github:flpdorea/orca-otel-exporter/v$version" | jq -r .hash)
    jq -n --arg v "$version" --arg h "$hash" '{version: $v, hash: $h}' >"$file"
    ;;
esac
echo "$version"

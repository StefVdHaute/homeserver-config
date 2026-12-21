#!/usr/bin/env bash
# Pins the latest Claude Code release from Anthropic's download server.
set -euo pipefail
base=https://downloads.claude.ai/claude-code-releases
version=$(curl -fsSL "$base/latest")
[[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "bad version: $version" >&2; exit 1; }
curl -fsSL "$base/$version/manifest.zst.json" | jq . > "$(dirname "$0")/manifest.zst.json"
echo "claude-code $version"

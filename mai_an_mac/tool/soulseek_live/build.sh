#!/bin/bash
set -euo pipefail
repo=$(cd "$(dirname "$0")/../../.." && pwd)
project="$repo/soulseek_engine/tools/CompanionLive"
revision=94fba7d4056796af067e6d7b2a8628099723cd26
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
if [[ -n "${SOULSEEK_SOURCE_CHECKOUT:-}" ]]; then
  git -C "$SOULSEEK_SOURCE_CHECKOUT" archive "$revision" | tar -xf - -C "$scratch"
else
  git -C "$scratch" init -q
  git -C "$scratch" fetch -q --depth=1 https://github.com/jpdillingham/Soulseek.NET "$revision"
  git -C "$scratch" checkout --detach -q "$revision"
fi
(cd "$scratch" && git apply "$project/protocol/passive.patch")
dotnet build "$project/CompanionLive.csproj" -c Release "-p:MacProtocolSource=$scratch/src"

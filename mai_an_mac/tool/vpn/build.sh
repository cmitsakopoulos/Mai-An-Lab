#!/bin/sh
# Build the native helper beside the host executable on the release builder.
set -eu
src=$(dirname "$0")
case "$(uname -s)" in
    Darwin) set -- "$1" -mmacosx-version-min=11.0 ;;
    Linux) set -- "$1" ;;
    *) echo "Unsupported VPN helper build platform" >&2; exit 1 ;;
esac
out=$1
shift
cc -std=gnu11 -Wall -Wextra -Werror -O2 "$@" "$src/maian_vpn.c" -lresolv -o "$out"

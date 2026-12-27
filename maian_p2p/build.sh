#!/bin/bash
# Builds libmaian_p2p for the apps that load it.
#
#   maian_p2p/build.sh --mac       target/release/libmaian_p2p.dylib
#                                  (tool/make_app.sh bundles it)
#   maian_p2p/build.sh --android   arm64 .so into the app's jniLibs
#                                  (packed into the APK by flutter build)
#   maian_p2p/build.sh --linux     target/release/libmaian_p2p.so, on a Linux
#                                  machine of the bundle's architecture
#                                  (tool/make_linux.sh bundles it)
#   maian_p2p/build.sh --ios       device + simulator XCFramework for CocoaPods
#   maian_p2p/build.sh             Mac and Android
#
# Needs rustup's toolchain (not Homebrew's rust), the aarch64-linux-android
# target, cargo-ndk, cmake, and the NDK Flutter uses.
set -euo pipefail
cd "$(dirname "$0")"

mac=0 android=0 linux=0 ios=0
for a in "$@"; do
  case $a in
    --mac) mac=1 ;;
    --ios) ios=1 ;;
    --android) android=1 ;;
    --linux) linux=1 ;;
    *) echo "Unknown option: $a" >&2; exit 2 ;;
  esac
done
((mac || android || linux || ios)) || { mac=1; android=1; }

# rustup's cargo first: Homebrew's rust may be installed too, and broken.
for d in /opt/homebrew/opt/rustup/bin /usr/local/opt/rustup/bin "$HOME/.cargo/bin"; do
  [[ -d $d ]] && PATH="$d:$PATH"
done
PATH="$PATH:$HOME/.cargo/bin"
command -v cargo >/dev/null || { echo "cargo not found: install rustup" >&2; exit 1; }

# Keep the builder's home and checkout paths out of panic/tracing strings
# (make_app.sh --release refuses bundles that mention $HOME).
remap="--remap-path-prefix=$HOME/.cargo/registry/src=/crates --remap-path-prefix=$(pwd)=/maian_p2p --remap-path-prefix=$HOME=/home"
export RUSTFLAGS="${RUSTFLAGS:+$RUSTFLAGS }$remap"

if ((mac)); then
  cargo build --release --lib
  echo "Mac: $(pwd)/target/release/libmaian_p2p.dylib"
fi

if ((linux)); then
  # No cross-compiling: the .so is built where it will run (CI's Linux
  # runners, one per architecture).
  [[ $(uname -s) == Linux ]] || { echo "--linux builds on Linux only (this is $(uname -s))" >&2; exit 1; }
  cargo build --release --lib
  echo "Linux: $(pwd)/target/release/libmaian_p2p.so"
fi

if ((android)); then
  sdk="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-$HOME/Android}}"
  ndk_version=$(grep -o 'ndkVersion: String = "[^"]*"' \
    "$(dirname "$(dirname "$(readlink -f "$(command -v flutter)")")")/packages/flutter_tools/gradle/src/main/kotlin/FlutterExtension.kt" \
    2>/dev/null | cut -d'"' -f2 || true)
  ndk="${ANDROID_NDK_HOME:-$sdk/ndk/${ndk_version:-}}"
  [[ -d $ndk ]] || ndk=$(ls -d "$sdk"/ndk/* 2>/dev/null | sort -V | tail -1)
  [[ -d $ndk ]] || { echo "Android NDK not found under $sdk/ndk" >&2; exit 1; }
  command -v cargo-ndk >/dev/null || { echo "cargo-ndk missing: cargo install cargo-ndk" >&2; exit 1; }
  out=../mai_an_flutter/android/app/src/main/jniLibs
  ANDROID_NDK_HOME="$ndk" cargo ndk -t arm64-v8a --platform 24 -o "$out" build --release --lib --features opus
  # cargo-ndk also copies iroh's own cdylibs, which nothing loads.
  rm -f "$out"/arm64-v8a/libiroh*.so
  echo "Android: $(cd "$out" && pwd)/arm64-v8a/libmaian_p2p.so"
fi

if ((ios)); then
  bash ios/build-framework.sh
fi

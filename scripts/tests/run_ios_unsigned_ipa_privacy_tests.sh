#!/usr/bin/env bash
# Run the synthetic privacy-safeguard tests for scripts/build_ios_unsigned_ipa.sh
# in a throwaway sandbox. HOME, CFFIXED_USER_HOME and TMPDIR point inside it;
# the test file checks that itself and refuses to run otherwise. Runs only the
# one explicit test file below, never a full suite. Needs Xcode (iPhoneOS SDK)
# for the small arm64 fixtures; no Flutter, CocoaPods, device or signing.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TEST_FILE="$SCRIPT_DIR/test_ios_unsigned_ipa_privacy.py"

SANDBOX="$(mktemp -d /private/tmp/maian-ipa-privacy-test.XXXXXX)"
cleanup() {
  chmod -R u+rwx "$SANDBOX" 2>/dev/null || true
  rm -rf "$SANDBOX"
}
trap cleanup EXIT
mkdir -p "$SANDBOX/home" "$SANDBOX/tmp"

PYTHON3="$(xcrun --find python3 2>/dev/null || command -v python3)"

env -i \
  PATH="/usr/bin:/bin:/usr/sbin:/sbin" \
  LANG=C \
  HOME="$SANDBOX/home" \
  CFFIXED_USER_HOME="$SANDBOX/home" \
  TMPDIR="$SANDBOX/tmp/" \
  MAIAN_TEST_SANDBOX="$SANDBOX" \
  "$PYTHON3" -I -B "$TEST_FILE" "$@"

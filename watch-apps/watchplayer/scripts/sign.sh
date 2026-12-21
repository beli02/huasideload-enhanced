#!/usr/bin/env bash
# Sign the WatchPlayer lite .bin with the existing AGC debug credentials and
# validate it against HuaSideload's installer rules.
#
# Usage: scripts/sign.sh
#
# Requires (all in signing/):
#   watchplayer.p12              private key (alias watchplayer)
#   keystore-password.txt        p12/key password
#   WatchPlayerProfileDebug.p7b  signed debug profile for com.vesstra.watchplayer
#   watchplayer.cer              DEBUG CERTIFICATE CHAIN downloaded from AGC
#                                (leaf -> "Huawei CBG Developer Relations CA G2 DRE"
#                                 -> "Huawei CBG Root CA G2")
#
# Input:  build/out/unsigned.bin (from scripts/build.sh / upstream legacy builder)
# Output: WatchPlayer.bin (install through HuaSideload from Files or bundle in WatchApps/)
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

SIGNING="${WATCHPLAYER_SIGNING_DIR:-${HUASIDELOAD_SIGNING_DIR:-$ROOT/signing}}"
PASS_FILE="$SIGNING/keystore-password.txt"
CERT="$SIGNING/watchplayer.cer"
PROFILE="$SIGNING/WatchPlayerProfileDebug.p7b"
KEYSTORE="$SIGNING/watchplayer.p12"
IN_BIN="$ROOT/build/out/unsigned.bin"
OUT_BIN="${WATCHPLAYER_OUT_BIN:-$ROOT/WatchPlayer.bin}"
JAR="${HAP_SIGN_JAR:-$HOME/.local/opt/harmonyos/command-line-tools/sdk/default/openharmony/toolchains/lib/hap-sign-tool.jar}"
CHECKER="${HUASIDELOAD_REPO:-$(cd "$ROOT/../.." && pwd)}/tools/check-watch-bin.py"
# Standalone checkout of this repository: the checker is vendored locally.
if [ ! -f "$CHECKER" ] && [ -f "$ROOT/tools/check-watch-bin.py" ]; then
    CHECKER="$ROOT/tools/check-watch-bin.py"
fi

fail() { echo "ERROR: $*" >&2; exit 1; }

[ -f "$IN_BIN" ] || fail "unsigned bin not found: $IN_BIN (run scripts/build.sh first)"
[ -f "$PASS_FILE" ] || fail "missing $PASS_FILE"
[ -f "$CERT" ] || fail "missing $CERT — download the debug certificate CHAIN from AGC and save it as signing/watchplayer.cer"
[ -f "$PROFILE" ] || fail "missing $PROFILE"
[ -f "$KEYSTORE" ] || fail "missing $KEYSTORE"
[ -f "$JAR" ] || fail "hap-sign-tool.jar not found at $JAR"
[ -f "$CHECKER" ] || fail "check-watch-bin.py not found at $CHECKER"

PASS="$(cat "$PASS_FILE")"

# Verify the AGC-signed profile and show the device UDID(s) it authorizes.
PROFILE_CHECK="$(mktemp -t watchplayer-profile).json"
trap 'rm -f "$PROFILE_CHECK"' EXIT
java -jar "$JAR" verify-profile -inFile "$PROFILE" -outFile "$PROFILE_CHECK" >/dev/null
python3 - "$PROFILE_CHECK" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
if not d.get("verifiedPassed"):
    raise SystemExit("ERROR: profile signature verification failed: %s" % d.get("message"))
c = d["content"]
devices = c.get("debug-info", {}).get("device-ids") or []
print("Profile verified: bundle=%s devices=%s" % (c.get("bundle-info", {}).get("bundle-name"), ", ".join(devices)))
PY

echo "Signing $IN_BIN -> $OUT_BIN"
java -jar "$JAR" sign-app -mode localSign \
  -keyAlias watchplayer -keyPwd "$PASS" \
  -appCertFile "$CERT" \
  -profileFile "$PROFILE" -profileSigned 1 \
  -inFile "$IN_BIN" -inForm bin \
  -signAlg SHA256withECDSA \
  -keystoreFile "$KEYSTORE" -keystorePwd "$PASS" \
  -outFile "$OUT_BIN"

echo
echo "Checking installer rules"
python3 "$CHECKER" "$OUT_BIN"

echo
ls -lh "$OUT_BIN"
shasum -a 256 "$OUT_BIN"
echo "Next: import WatchPlayer.bin through HuaSideload (Install -> Install from Files) or copy it into the iPhone repo's WatchApps/ before building the IPA."

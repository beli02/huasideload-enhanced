#!/usr/bin/env bash
# Build WatchPlayer as a Lite Wearable .bin and sign it for HuaSideload.
#
# Uses the verified upstream legacy-Lite builder (ace-loader + restool +
# haptobin), because hvigor 6.1 emits the newer js/MainAbility + PNG.bin layout
# that does not match the watch installer's legacy bin checks
# (`/assets/js/default`, `icon.bin`, `icon_small.bin`).
#
# Usage: scripts/build.sh
# Output: WatchPlayer.bin (signed + installer-rule check)
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

IPHONE_REPO="${HUASIDELOAD_REPO:-$(cd "$ROOT/../.." && pwd)}"
# Standalone checkout of this repository: the builder tools are vendored locally.
if [ ! -f "$IPHONE_REPO/tools/build-watch-app.sh" ] && [ -f "$ROOT/tools/build-watch-app.sh" ]; then
    IPHONE_REPO="$ROOT"
fi
SDK="${OHOS_SDK:-$HOME/.local/opt/harmonyos/command-line-tools/sdk/default/openharmony}"
NODE="${NODE16:-$HOME/.local/opt/harmonyos/command-line-tools/tool/node/bin/node}"
PHONE_PACKAGE="${HUASIDELOAD_PHONE_PACKAGE:-com.example.huasideload}"

[ -f "$IPHONE_REPO/tools/build-watch-app.sh" ] || { echo "ERROR: upstream builder not found under $IPHONE_REPO" >&2; exit 1; }
[ -d "$SDK/js/build-tools/ace-loader" ] || { echo "ERROR: OpenHarmony SDK not found: $SDK" >&2; exit 1; }
[ -x "$NODE" ] || { echo "ERROR: Node.js not found: $NODE" >&2; exit 1; }

echo "Building WatchPlayer with upstream legacy-Lite builder (phone=$PHONE_PACKAGE)"
echo "Signing materials stay local: WATCHPLAYER_SIGNING_DIR or $ROOT/signing"
OHOS_SDK="$SDK" NODE16="$NODE" \
  HUASIDELOAD_SKIP_SIGN=1 HUASIDELOAD_PHONE_PACKAGE="$PHONE_PACKAGE" \
  HUASIDELOAD_OUT_DIR="$ROOT/build" \
  bash "$IPHONE_REPO/tools/build-watch-app.sh" "$ROOT"

"$ROOT/scripts/sign.sh"

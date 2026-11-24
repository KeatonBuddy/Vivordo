#!/bin/sh
# tool/screens/render.sh <spec.json> [out dir]   → one PNG per screen (default: out/ beside the spec)
set -e
spec=$(cd "$(dirname "$1")" && pwd)/$(basename "$1")
[ -n "$2" ] && { mkdir -p "$2"; export SCREENS_OUT=$(cd "$2" && pwd); }
cd "$(dirname "$0")/../.."
SCREENS_SPEC="$spec" flutter test --update-goldens tool/screens/screens_test.dart

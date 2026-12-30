#!/usr/bin/env bash
# iPhone の通しの試験。端末の外の相手（tools/stand）を起こし、つないで回す。JDK 21 と ffmpeg が要る。
# - Mac（Xcode・XcodeGen）: アプリをシミュレーターで組み立て、部品の試験と、画面を押す試験。シミュレーターは DEVICE で選ぶ
# - Linux: 画面と撮影のほかは本物で、同じ道をたどる（ios/LiveApp の StandTests）
set -euo pipefail
cd "$(dirname "$0")/.."

device="${DEVICE:-iPhone 17}"
results="${RESULTS:-ios/App/build/E2E.xcresult}"
work=$(mktemp -d)
stand_pid=""
cleanup() {
  [ -z "$stand_pid" ] || kill "$stand_pid" 2>/dev/null || true
  rm -rf "$work"
}
trap cleanup EXIT

[ -n "${SKIP_STAND_BUILD:-}" ] || (cd android && ./gradlew --no-daemon :stand:installDist)
tools/stand/build/install/stand/bin/stand \
  --host localhost --control 18081 --youtube 18080 --rtmp 11935 --dir "$work/received" > "$work/stand.log" 2>&1 &
stand_pid=$!
for _ in $(seq 60); do
  curl -sf http://localhost:18081/state > /dev/null && break
  sleep 0.5
done
curl -sf http://localhost:18081/state > /dev/null || { cat "$work/stand.log"; exit 1; }

if [ "$(uname)" != Darwin ]; then
  LC_STAND=http://localhost:18081 swift test --package-path ios/LiveApp --filter StandTests
  exit
fi

xcodegen generate --spec ios/App/project.yml
rm -rf "$results"
mkdir -p "$(dirname "$results")"
# TEST_RUNNER_ で始まる名前は、それを取った名前で試験に渡る。
TEST_RUNNER_LC_STAND=http://localhost:18081 xcodebuild test \
  -project ios/App/LiveCaster.xcodeproj -scheme LiveCaster \
  -destination "platform=iOS Simulator,name=$device" \
  -derivedDataPath ios/App/build/DerivedData -resultBundlePath "$results" \
  -parallel-testing-enabled NO

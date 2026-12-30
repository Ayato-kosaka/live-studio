#!/usr/bin/env bash
# iPhone のアプリをシミュレーターで組み立て、部品の試験と、端末の外の相手（tools/stand）につなぐ通しの試験を回す。
# Xcode・XcodeGen・JDK 21・ffmpeg の入った Mac で動かす。シミュレーターは DEVICE で選ぶ。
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

(cd android && ./gradlew --no-daemon :stand:installDist)
tools/stand/build/install/stand/bin/stand \
  --host 127.0.0.1 --control 18081 --youtube 18080 --rtmp 11935 --dir "$work/received" > "$work/stand.log" 2>&1 &
stand_pid=$!
for _ in $(seq 60); do
  curl -sf http://127.0.0.1:18081/state > /dev/null && break
  sleep 0.5
done
curl -sf http://127.0.0.1:18081/state > /dev/null || { cat "$work/stand.log"; exit 1; }

xcodegen generate --spec ios/App/project.yml
rm -rf "$results"
mkdir -p "$(dirname "$results")"
# TEST_RUNNER_ で始まる名前は、それを取った名前で試験に渡る。
TEST_RUNNER_LC_STAND=http://127.0.0.1:18081 xcodebuild test \
  -project ios/App/LiveCaster.xcodeproj -scheme LiveCaster \
  -destination "platform=iOS Simulator,name=$device" \
  -derivedDataPath ios/App/build/DerivedData -resultBundlePath "$results" \
  -parallel-testing-enabled NO

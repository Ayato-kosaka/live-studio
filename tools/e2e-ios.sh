#!/usr/bin/env bash
# iPhone の通しの試験。端末の外の相手（tools/stand）を起こし、つないで回す。JDK 21 と ffmpeg が要る。
# - Mac（Xcode・XcodeGen）: アプリをシミュレーターで組み立て、部品の試験と、画面を押す試験。シミュレーターは DEVICE で選ぶ。
#   ONLY=LiveFlowTests のように書くと、画面の試験をその組だけにする
# - Linux: 画面と撮影のほかは本物で、同じ道をたどる（ios/LiveApp の StandTests）
set -euo pipefail
cd "$(dirname "$0")/.."

# 主力の実機と同じ大きさで見る。
device="${DEVICE:-iPhone 11 Pro}"
work=$(mktemp -d)
stand_pid=""
video_pid=""
udid=""
cleanup() {
  [ -z "$video_pid" ] || kill -INT "$video_pid" 2>/dev/null || true
  [ -z "$udid" ] || xcrun simctl delete "$udid" 2>/dev/null || true
  [ -z "$stand_pid" ] || kill "$stand_pid" 2>/dev/null || true
  rm -rf "$work"
}
trap cleanup EXIT

touch "$work/started"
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

# 成果物: 組み立ての記録・試験の結果・画面写真・操作の録画。
out="${OUT:-ios/App/build/out}"
rm -rf "$out"
mkdir -p "$out"
# 記録は何万行にもなる。全部は成果物に残し、画面には誤り・警告・試験の結果だけを出す。
run() {
  local log="$out/$1.log"
  shift
  "$@" 2>&1 | tee "$log" | { grep -E --line-buffered \
    '(error|warning): |Stack dump|While (evaluating|emitting)|^Test (Case|Suite)|^[◇✔✘]|XCTAssert|Executed [0-9]+|\*\* |Failed frontend|Testing failed' | cut -c1-600 || true; }
}

xcodegen generate --spec ios/App/project.yml
udid=$(xcrun simctl create "e2e $device" "$device")
# アプリが使わない OS の部品を止める。CI の Mac はメモリーが 7GB で、壁紙とウィジェットの支度だけで使い切り、
# 通しの試験の相手まで何十秒も止まる。プッシュ通知の係は、つながらないまま記録を書き続けて CPU を1つ使う。
# 一度起こさないと止められない。はじめて起こすときの支度も、ここで済む。
xcrun simctl bootstatus "$udid" -b > /dev/null
for service in PosterBoard chronod apsd healthd searchd intelligenceplatformd mediaanalysisd photoanalysisd ScreenTimeAgent nanotimekitcompaniond; do
  xcrun simctl spawn "$udid" launchctl disable "user/foreground/com.apple.$service"
done
xcrun simctl shutdown "$udid"
common=(-project ios/App/LiveCaster.xcodeproj -scheme LiveCaster -destination "platform=iOS Simulator,id=$udid" -derivedDataPath ios/App/build/DerivedData)
run build xcodebuild build-for-testing "${common[@]}"
code=0
# 部品の試験が落ちても、画面の試験の写真と録画は残す。
TEST_RUNNER_LC_PARTS="$PWD/$out/parts" run units xcodebuild test-without-building "${common[@]}" -resultBundlePath "$out/units.xcresult" \
  -only-testing:LiveCasterTests -only-testing:LiveMediaTests -only-testing:LiveFaceTests || code=$?

# 時計と電波の表示をそろえ、画面写真を見比べられるようにする。
xcrun simctl bootstatus "$udid" -b > /dev/null
xcrun simctl status_bar "$udid" override --time 9:41 --batteryState charged --batteryLevel 100 --cellularBars 4 --wifiBars 3 || true
xcrun simctl io "$udid" recordVideo --codec h264 --force "$out/flow.mov" > "$work/video.log" 2>&1 &
video_pid=$!
# TEST_RUNNER_ で始まる名前は、それを取った名前で試験に渡る。
TEST_RUNNER_LC_STAND=http://localhost:18081 run e2e xcodebuild test-without-building "${common[@]}" \
  -resultBundlePath "$out/e2e.xcresult" -parallel-testing-enabled NO -only-testing:"LiveCasterUITests${ONLY:+/$ONLY}" || code=$?
kill -INT "$video_pid" 2>/dev/null || true
wait "$video_pid" || cat "$work/video.log"
xcrun xcresulttool export attachments --path "$out/e2e.xcresult" --output-path "$out/screens" > /dev/null || true
# 画面写真を、試験で付けた名前にする。成果物の名前に使えない字は除く。
python3 - "$out/screens" <<'PY' || true
import json, pathlib, re, sys
root = pathlib.Path(sys.argv[1])
for test in json.loads((root / "manifest.json").read_text()):
    for item in test["attachments"]:
        name = re.sub(r"_\d+_[0-9A-Fa-f-]{36}(?=\.\w+$)", "", item["suggestedHumanReadableName"])
        (root / item["exportedFileName"]).rename(root / re.sub(r'["<>|*?:\\/\r\n]', "", name))
PY
cp "$work/stand.log" "$out/stand.log"
# 異常終了の場所は、OS の報告にしか残らない。
mkdir -p "$out/crashes"
find ~/Library/Logs/DiagnosticReports -name '*.ips' -newer "$work/started" -exec cp {} "$out/crashes/" \; 2>/dev/null || true
# 結果の束は細かいファイルが何千もあるので、1つにまとめる。
for result in units e2e; do
  tar -czf "$out/$result.xcresult.tar.gz" -C "$out" "$result.xcresult" && rm -rf "$out/$result.xcresult"
done
exit "$code"

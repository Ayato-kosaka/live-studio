#!/usr/bin/env bash
# つないだ端末・エミュレーターでの E2E を全部。
# 1. 端末だけの試験  2. 端末の外の相手（tools/stand）につなぐ通しの試験  3. 出荷用（R8 済み）の版が起動すること
# 前の段で落ちても次へ進み、最後に全部の結果を出す。飛ばされた試験も失敗とみなす。
#
# エミュレーター以外では、端末から見えるこの機械の名前を STAND_HOST に渡し、`adb reverse` を使うなら 127.0.0.1 にする。
# 遅い機械では PACE に倍率を渡す（待つ長さと、止まったとみなす長さが、試験の中だけ延びる）。実機では渡さない。
# 途中の記録は E2E_LOGS（既定は android/app/build/outputs/e2e）に残す。
# RECORD=1 を付けると、2 の画面を録画して android/app/build/outputs/e2e-video/ に置く。人が目で追えるように、押す前に少し待つ。
set -euo pipefail
cd "$(dirname "$0")/../android"
gradle() { ./gradlew --no-daemon "$@"; }

host="${STAND_HOST:-10.0.2.2}"
pace="-Pandroid.testInstrumentationRunnerArguments.pace=${PACE:-1}"
logs="${E2E_LOGS:-$PWD/app/build/outputs/e2e}"
mkdir -p "$logs"
linger=0
results=app/build/outputs/androidTest-results
videos=app/build/outputs/e2e-video
on_device=/data/local/tmp/e2e-video
work=$(mktemp -d)
stand_pid=""
recorder_pid=""
failed=""

cleanup() {
  timeout 60 adb logcat -d > "$logs/logcat.txt" 2>/dev/null || true
  cp "$work/stand.log" "$logs/" 2>/dev/null || true
  [ -z "$stand_pid" ] || kill "$stand_pid" 2>/dev/null || true
  rm -rf "$work"
}
trap cleanup EXIT

step() {
  local name=$1
  shift
  echo "== $name"
  "$@" || failed="$failed / $name"
}

# screenrecord は1本3分までなので、止めるまで続きを撮る。
start_recording() {
  adb shell "rm -rf $on_device; mkdir -p $on_device; touch $on_device/on"
  # 組み立てと入れ直しのあいだは撮らない。
  adb shell "until pidof app.livecaster > /dev/null || [ ! -e $on_device/on ]; do sleep 0.2; done; i=1; while [ -e $on_device/on ]; do screenrecord --bit-rate 8000000 $on_device/\$i.mp4; i=\$((i+1)); done" &
  recorder_pid=$!
}

stop_recording() {
  adb shell "rm $on_device/on; pkill -INT screenrecord" || true
  wait "$recorder_pid" || true
  mkdir -p "$videos"
  for file in $(adb shell ls "$on_device"); do adb pull "$on_device/$file" "$videos/${file%$'\r'}"; done
  adb shell rm -r "$on_device"
}

# エミュレーターは、ネットワークがつながらないまま起動し終えることがある。アプリの誤りと取り違えないように、先に確かめる。
reach_the_stand() {
  for try in $(seq 40); do
    if adb shell "printf 'GET /state HTTP/1.0\r\n\r\n' | timeout 5 nc -w 3 $host 18081" | grep " 200 " > /dev/null; then return 0; fi
    if [ "$try" = 10 ]; then
      echo "端末から $host に届かないので、ネットワークを入れ直す"
      adb shell "svc wifi disable; svc data disable; sleep 2; svc wifi enable; svc data enable" || true
    fi
    sleep 3
  done
  echo "端末から $host:18081 に届かない"
  return 1
}

whole_way() {
  ../tools/stand/build/install/stand/bin/stand \
    --host "$host" --control 18081 --youtube 18080 --rtmp 11935 --dir "$work/received" > "$work/stand.log" 2>&1 &
  stand_pid=$!
  for _ in $(seq 60); do
    curl -sf http://127.0.0.1:18081/state > /dev/null && break
    sleep 0.5
  done
  curl -sf http://127.0.0.1:18081/state > /dev/null || { cat "$work/stand.log"; return 1; }
  reach_the_stand || return 1
  if [ "${RECORD:-}" = 1 ]; then
    linger=1500
    start_recording
  fi
  local status=0
  gradle :app:connectedDebugAndroidTest \
    "-Pandroid.testInstrumentationRunnerArguments.class=$STAND_TEST" \
    "-Pandroid.testInstrumentationRunnerArguments.stand=http://$host:18081" \
    "-Pandroid.testInstrumentationRunnerArguments.lingerMs=$linger" "$pace" || status=1
  [ -z "$recorder_pid" ] || stop_recording
  return $status
}

release_starts() {
  # 出荷用の版にはスマートフォンの CPU の分しか入っていない。エミュレーターでは、その CPU の分を足す（スマートフォンでは何も増えない）。
  gradle :app:assembleRelease "-PextraAbi=$(adb shell getprop ro.product.cpu.abi | tr -d '\r')" || return 1
  adb install -r app/build/outputs/apk/release/app-release.apk || return 1
  timeout 60 adb logcat -d > "$logs/logcat-tests.txt" || true
  adb logcat -c
  adb shell am start -W -n app.livecaster/.MainActivity
  sleep 10
  adb shell pidof app.livecaster > /dev/null || { adb logcat -d -b crash; echo "出荷用の版が落ちた"; return 1; }
  adb uninstall app.livecaster
}

# 1つも走らなかった・飛ばされた試験があっても、Gradle は成功と言う。
summary() {
  python3 - "$@" <<'PY'
import pathlib, sys, xml.etree.ElementTree as xml
bad = False
for root in sys.argv[1:]:
    files = sorted(pathlib.Path(root).rglob("TEST-*.xml"))
    cases = [case for file in files for case in xml.parse(file).getroot().iter("testcase")]
    wrong = [case for case in cases if len(case)]
    print(f"{root}: {len(cases)}件のうち {len(cases) - len(wrong)}件が成功")
    for case in wrong:
        text = (case[0].text or "").strip().splitlines()
        print(f"  {case[0].tag} {case.get('classname')}#{case.get('name')}: {text[0] if text else ''}")
    bad = bad or not cases or bool(wrong)
sys.exit(bad)
PY
}

STAND_TEST=app.livecaster.stand.StandOnDeviceTest
rm -rf "$results" "$results-alone" media/build/outputs/androidTest-results "$videos"

# 遅い機械では OS の部品も「応答していません」を出し、その板が画面を覆ったまま残る。アプリが落ちたことは、試験の結果で分かる。
adb shell settings put global hide_error_dialogs 1
adb logcat -G 16M || true

step "組み立て" gradle assembleDebug assembleDebugAndroidTest :stand:installDist
step "端末だけの試験" gradle connectedDebugAndroidTest --continue \
  "-Pandroid.testInstrumentationRunnerArguments.notClass=$STAND_TEST" "$pace"
# 次の回が同じ場所に書くので、よける。
[ ! -d "$results" ] || mv "$results" "$results-alone"
step "通しの試験" whole_way
step "出荷用の版の起動" release_starts
step "結果" summary media/build/outputs/androidTest-results "$results-alone" "$results"

[ -z "$failed" ] || { echo "落ちた:${failed# /}"; exit 1; }
echo "E2E は全部通った"

#!/usr/bin/env bash
# つないだ端末・エミュレーターでの E2E を全部。
# 1. 端末だけの試験  2. 端末の外の相手（tools/stand）につなぐ通しの試験  3. 出荷用（R8 済み）の版が起動すること
#
# エミュレーター以外では、端末から見えるこの機械の名前を STAND_HOST に渡し、`adb reverse` を使うなら 127.0.0.1 にする。
set -euo pipefail
cd "$(dirname "$0")/../android"
gradle() { ./gradlew --no-daemon "$@"; }

host="${STAND_HOST:-10.0.2.2}"
work=$(mktemp -d)
stand_pid=""
cleanup() {
  [ -z "$stand_pid" ] || kill "$stand_pid" 2>/dev/null || true
  rm -rf "$work"
}
trap cleanup EXIT

gradle connectedDebugAndroidTest
# 次の回が同じ場所に書くので、よける。
rm -rf app/build/outputs/androidTest-results-1 && cp -r app/build/outputs/androidTest-results app/build/outputs/androidTest-results-1

gradle :stand:installDist :app:assembleRelease
../tools/stand/build/install/stand/bin/stand \
  --host "$host" --control 18081 --youtube 18080 --rtmp 11935 --dir "$work/received" > "$work/stand.log" 2>&1 &
stand_pid=$!
for _ in $(seq 60); do
  curl -sf http://127.0.0.1:18081/state > /dev/null && break
  sleep 0.5
done
curl -sf http://127.0.0.1:18081/state > /dev/null || { cat "$work/stand.log"; exit 1; }
gradle :app:connectedDebugAndroidTest \
  "-Pandroid.testInstrumentationRunnerArguments.class=app.livecaster.stand.StandOnDeviceTest" \
  "-Pandroid.testInstrumentationRunnerArguments.stand=http://$host:18081"

adb install -r app/build/outputs/apk/release/app-release.apk
adb logcat -c
adb shell am start -W -n app.livecaster/.MainActivity
sleep 10
adb shell pidof app.livecaster > /dev/null || { adb logcat -d -b crash; echo "出荷用の版が落ちた"; exit 1; }
adb uninstall app.livecaster
echo "E2E は全部通った"

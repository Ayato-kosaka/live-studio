#!/usr/bin/env bash
# 出荷用の APK に、試験の部品・平文の許可・デバッグの印が入っていないことを確かめ、大きさと権限を出す。
# 使い方: tools/release-check.sh（先に `./gradlew :app:assembleDebug :app:assembleRelease`）
set -euo pipefail
app="$(cd "$(dirname "$0")/../android/app/build/outputs" && pwd)"
apk="$app/apk/release/app-release.apk"
mapping="$app/mapping/release/mapping.txt"
tools=$(ls -d "${ANDROID_HOME:?}"/build-tools/* | sort -V | tail -1)

fail() { echo "だめ: $1" >&2; exit 1; }

# R8 はクラスを混ぜたり消したりするが、残った中身の出所は、対応表のどこかの行に元の名前で出る。
for real in live.DefaultLiveParts media.DefaultLiveEngine media.input.DeviceInputs stream.RtmpStreamPublisher core.chat.DefaultChatHub \
  core.control.DefaultQualityController core.profile.DefaultPersonalizer; do
  grep -qF "app.livecaster.$real" "$mapping" || fail "本物の部品（$real）が無い"
done
test_only='app\.livecaster\.(fake|fakeyt|stand|stream\.e2e)\.|app\.livecaster\.(TestApp|Fake)|app\.livecaster\.media\.input\.(Synthetic|PatternSource|VideoFileSource|Tone)|(org\.junit|kotlin\.test|androidx\.test|androidx\.compose\.ui\.test|okhttp3\.mockwebserver)\.'
found=$(grep -E "$test_only" "$mapping" | head -5 || true)
[ -z "$found" ] || fail "試験の部品が入っている: $found"

# 設定（`livecaster.googleSignIn`）が無い版には、ログインの部品ごと入らない。
if grep -qF "app.livecaster.auth.GoogleAuthSession" "$mapping"; then echo "Google ログイン: 入っている"; else echo "Google ログイン: 入っていない"; fi

manifest=$("$tools/aapt2" dump xmltree --file AndroidManifest.xml "$apk")
grep -q 'debuggable.*=true' <<< "$manifest" && fail "debuggable になっている"
grep -Eq 'networkSecurityConfig|usesCleartextTraffic.*=true' <<< "$manifest" && fail "平文の通信を許す設定がある"
"$tools/apksigner" verify "$apk" || fail "署名が無い"

for kind in debug release; do
  file="$app/apk/$kind/app-$kind.apk"
  [ -f "$file" ] && echo "$kind: $(stat -c %s "$file") バイト"
done
echo "権限:"
"$tools/aapt2" dump permissions "$apk" | sed -n "s/^uses-permission: name='\(.*\)'.*/- \1/p" | sort

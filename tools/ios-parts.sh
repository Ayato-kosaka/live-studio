#!/usr/bin/env bash
# iPhone のアプリに入れる推論の部品（LiteRT）を取り寄せて、ios/LiveFace/Vendor に置く。Mac で `xcodegen generate` が呼ぶ（ios/App/project.yml）。
#
# 公開版は静的な部品なのに framework の形で、中に Info.plist が無い。Xcode はそれをアプリへ写し、出荷用の検査で断る。
# 中身は変えずに、写されない形（.a とヘッダー）へ包み直す。
set -euo pipefail
cd "$(dirname "$0")/../ios/LiveFace"

version=2.5.0
sha256=0fb8e5ff99cf2f566655f611589f8b02147670f67ed1ee9e23aa9318c8c7c0b7
name=TensorFlowLiteC
[ "$(cat Vendor/version 2>/dev/null)" != "$sha256" ] || exit 0

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
curl -fsSL --retry 5 -o "$work/part.zip" "https://github.com/google-ai-edge/LiteRT/releases/download/v$version/$name.xcframework.zip"
echo "$sha256  $work/part.zip" | shasum -a 256 --check --quiet
unzip -q "$work/part.zip" -d "$work"

libraries=()
for slice in ios-arm64_arm64e ios-arm64-simulator; do
  from="$work/$name.xcframework/$slice/$name.framework"
  to="$work/$slice"
  mkdir -p "$to/include/$name"
  cp "$from/$name" "$to/lib$name.a"
  cp "$from/Headers/"*.h "$to/include/$name/"
  printf 'module %s {\n  umbrella header "%s/%s.h"\n  export *\n  module * { export * }\n}\n' $name $name $name > "$to/include/module.modulemap"
  libraries+=(-library "$to/lib$name.a" -headers "$to/include")
done
rm -rf Vendor
mkdir Vendor
xcodebuild -create-xcframework "${libraries[@]}" -output "Vendor/$name.xcframework"
echo "$sha256" > Vendor/version

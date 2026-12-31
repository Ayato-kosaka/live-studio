# 配信アプリ（YouTube Live 専用・Android / iOS）

仕様は [`docs/spec.md`](docs/spec.md)、構成は [`docs/architecture.md`](docs/architecture.md)、共有の試験データの決まりは [`testdata/README.md`](testdata/README.md)。
審査と公開の書類（ポリシー・ストアの申告・手順）は [`docs/store/`](docs/store/README.md)。
機能ごとの実装の場所・試験・状態は [`docs/traceability.md`](docs/traceability.md)、APK の大きさと権限は [`docs/results/build.md`](docs/results/build.md)。

## Android

### 要るもの

- JDK 21
- Android SDK（`ANDROID_HOME` を設定し、ライセンスに同意しておく。足りない部品は最初のビルドが取り込む）
- ffmpeg 6.1 以上（送信の結合試験と通しの試験で、受信サーバーと検査に使う。無ければその試験だけ飛ばす。CI では必ず要る）
- 言語の設定が UTF-8 であること（試験の名前が日本語なので、`LC_ALL=C.UTF-8` が無いとクラスを書き出せない）

### ビルドと試験

`android/` の中で実行します。

| すること | 命令 |
|---|---|
| 端末なしで動く試験を全部 | `./gradlew jvmTest` |
| 1つのモジュールの試験だけ | `./gradlew :core:test`（`:stream:test`・`:fakeyt:test`・`:media:testDebugUnitTest`・`:data:testDebugUnitTest`・`:app:testDebugUnitTest`） |
| コメントの負荷試験（約16分。結果は `docs/results/chat-load.md`） | `./gradlew :fakeyt:chatLoad` |
| lint | `./gradlew lintDebug` |
| 画面写真を作る（縦・横・文字の拡大。`app/build/screenshots/`） | `./gradlew :app:testDebugUnitTest -Pscreenshots` |
| APK を作る | `./gradlew assembleDebug`（`app/build/outputs/apk/debug/app-debug.apk`） |
| 端末なしの通しの試験だけ（画面の操作 → 配信枠 → 送信 → コメント → 固定 → 回線断 → 終了 → まとめ） | `./gradlew :app:testDebugUnitTest --tests '*StandOnJvm*'` |
| 出荷用の APK を作って調べる | `./gradlew :app:assembleRelease && ../tools/release-check.sh`（いまはデバッグ用の鍵で署名） |
| つないだ端末・エミュレーターの中だけの試験 | `./gradlew connectedDebugAndroidTest` |
| エミュレーターの E2E を全部（通しの試験と、出荷用の版の起動まで） | `../tools/e2e.sh`（`RECORD=1` を付けると、通しの試験の画面を `app/build/outputs/e2e-video/` に録画） |

共有の作業機では `--no-daemon --max-workers=2` を付けます。試験の名前が日本語なので、`LANG` が無い環境では先に `export LC_ALL=C.UTF-8` が要ります。

### 版ごとに変わる接続先

どれも秘密ではありませんが、値はリポジトリに置かず、`-P` か `~/.gradle/gradle.properties` で渡します。渡さなくてもビルドでき、その機能を出さない版になります。

| 名前 | 渡さないとき | 渡すもの |
|---|---|---|
| `livecaster.googleSignIn` | ログインを出さず、配信キーで配信する | Google Cloud に、パッケージ名と署名で OAuth クライアントを登録してから `true` |
| `livecaster.remoteConfigUrl` | 内蔵の既定値 | 遠隔設定の JSON の URL（https） |
| `livecaster.youtubeApiKey` | ログインなしでコメントを読む項目を出さない | Google Cloud で作った YouTube Data API v3 の API キー。このアプリにだけ使えるように絞る |
| `livecaster.feedbackUrl` | 端末の共有の画面を開く | 要望を受け取る URL（https） |

### GitHub Actions

`.github/workflows/android.yml` が、PR と main で試験・lint・APK の作成を行います。エミュレーターの E2E（`tools/e2e.sh`）は main と手動の起動（Actions の画面の Run workflow）だけで、API 29・35・36 の3つで回します。手動のときは、E2E だけ・版を選んで回せます。通しの試験の画面の録画は `e2e-video-<版>` です。APK は実行結果の `app-debug` から取れます。

## iOS

中核（`ios/LiveCore`）は Swift Package で、Linux でも Mac でも試験できます。要るのは Swift 6.2 以降だけで、外の部品は使いません。`ios/LiveCore/` の中で実行します。

| すること | 命令 |
|---|---|
| 試験を全部（`testdata/` の共通データで Android と同じ結果になることを含む） | `swift test` |
| コメントの負荷試験（仕様6章。約14分） | `swift run -c release chat-load viewers-10k.json` |

負荷試験の結果は [`docs/results/chat-load-swift.md`](docs/results/chat-load-swift.md) にあります。

### アプリ

画面以外（進行・保存・ログイン・リモコン・画面の値と言葉）は `ios/LiveApp`、端末の中のデータベースは `ios/LiveStore` にあり、ほかのパッケージと同じく Linux で `swift test` できます（この2つは、Linux では `libsqlite3-dev` が要ります）。

画面（`ios/App`）には Mac が要ります。組み立てとシミュレーターの試験は CI で通っています（実機ではまだ動かしていません）。要るのは Xcode 26 以降と [XcodeGen](https://github.com/yonaskolb/XcodeGen) 2.49.1 以降です。

| すること | 命令（リポジトリの直下で） |
|---|---|
| Xcode のプロジェクトを作る（作ったものは git に入れない） | `xcodegen generate --spec ios/App/project.yml` |
| シミュレーターで、部品の試験と E2E（JDK 21 と ffmpeg も要る） | `tools/e2e-ios.sh`（機種は `DEVICE="iPhone 17"`、画面の試験の組は `ONLY=LiveFlowTests` のように選ぶ。画面写真と録画は `ios/App/build/out`） |
| Linux で、画面と撮影のほかを本物にした通しの試験（JDK 21 と ffmpeg が要る） | 同じ `tools/e2e-ios.sh` |

版ごとに変わる接続先（Google のクライアント ID・YouTube の API キー・遠隔の設定・要望の受け取り先）は、`ios/App/Config/Local.xcconfig` に書きます（git の対象外。項目は同じ場所の `App.xcconfig`）。空のままでもビルドでき、配信キーで配信できます。実機に入れるときは、同じファイルに `DEVELOPMENT_TEAM` を足します。

CI は `.github/workflows/ios.yml`。Linux の試験は PR ごと、シミュレーターは main に入ったときと手動だけです。

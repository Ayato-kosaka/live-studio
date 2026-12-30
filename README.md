# 配信アプリ（YouTube Live 専用・Android / iOS）

仕様は [`docs/spec.md`](docs/spec.md)、構成は [`docs/architecture.md`](docs/architecture.md)、共有の試験データの決まりは [`testdata/README.md`](testdata/README.md)。

## Android

### 要るもの

- JDK 21
- Android SDK（`ANDROID_HOME` を設定し、ライセンスに同意しておく。足りない部品は最初のビルドが取り込む）
- ffmpeg 6.1 以上（送信の結合試験で、受信サーバーと検査に使う。無ければその試験だけ飛ばす。CI では必ず要る）
- 言語の設定が UTF-8 であること（試験の名前が日本語なので、`LC_ALL=C.UTF-8` が無いとクラスを書き出せない）

### ビルドと試験

`android/` の中で実行します。

| すること | 命令 |
|---|---|
| 端末なしで動く試験を全部 | `./gradlew jvmTest` |
| 1つのモジュールの試験だけ | `./gradlew :core:test`（`:stream:test`・`:fakeyt:test`・`:media:testDebugUnitTest`・`:app:testDebugUnitTest`） |
| lint | `./gradlew lintDebug` |
| APK を作る | `./gradlew assembleDebug`（`app/build/outputs/apk/debug/app-debug.apk`） |
| つないだ端末・エミュレーターで E2E | `./gradlew connectedDebugAndroidTest` |

共有の作業機では `--no-daemon --max-workers=2` を付けます。試験の名前が日本語なので、`LANG` が無い環境では先に `export LC_ALL=C.UTF-8` が要ります。

### GitHub Actions

`.github/workflows/android.yml` が、PR と main で試験・lint・APK の作成を行います。エミュレーターの E2E は main と手動の起動だけです。APK は実行結果の `app-debug` から取れます。

# 構成と担当範囲

```
android/            Gradle（AGP 9.5.3・Kotlin 2.5.0・compileSdk 37.1・targetSdk 37・minSdk 29・Compose）
  core/             純粋な Kotlin/JVM。Android に依存しない。ここに判断を集める
    chat/           ChatHub・取得口・割り当て・まとめ・負荷試験の対象
    control/        熱・回線の自動制御
    profile/        使う人に合わせた調整
    scene/          場面・貼り付けの型と保存（JSON）
    youtube/        YouTube Data API / OAuth の口
    metrics/        1秒ごとの記録とまとめ
    remote/         遠隔の設定を読み、止める機能と数を決める（取りに行くのは app）
    encoded/        符号化済みの映像・音の型（media が作り、stream と録画が受け取る）
  stream/           純粋な Kotlin/JVM。RTMP(S) 送信・再接続・送信待ちの管理
  media/            Android ライブラリ。カメラ・GPU 合成・符号化・音・録画
  app/              画面（Compose）・前面サービス・組み立て
ios/
  LiveCore/         Swift Package。core と同じ中身。Linux で試験できる
  App/              SwiftUI・AVFoundation・Metal・VideoToolbox。XcodeGen の project.yml
tools/fakeyt/       擬似 YouTube（JVM・試験用）。配信枠・コメント・1万人規模のコメントの発生
tools/stand/        E2E の相手（JVM・試験用）。擬似 YouTube と本物の RTMP 受信（ffmpeg）をつなぎ、端末の外から回線を切る・コメントを送る
tools/e2e.sh        エミュレーター・端末での E2E を全部。tools/release-check.sh は出荷用 APK の検査
```

- 依存の向き: app → media・stream・core。media と stream は core だけに依存する
- 担当どうしの約束は `core` ほかの interface の KDoc に書いてある。形を変えるときは、使う側も同じ変更で直す
- 両 OS で同じ判断になるよう、自動制御・コメントの試験は `testdata/` の同じ JSON を読む（決まりは `testdata/README.md`。Kotlin の読み口は core の testFixtures）
- パッケージ名 `app.livecaster`（仮。正式名が決まれば公開前に変える）

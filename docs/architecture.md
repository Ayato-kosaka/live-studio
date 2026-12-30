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
    companion/      リモコンの頼みと様子の型（両 OS で同じ JSON）・つなぎ方（`companion-protocol.md`）
    net/            同じ回線の相手かどうか
    remote/         遠隔の設定を読み、止める機能と数を決める（取りに行くのは app）
    encoded/        符号化済みの映像・音の型（media が作り、stream と録画が受け取る）
  stream/           純粋な Kotlin/JVM。RTMP(S) 送信・再接続・送信待ちの管理・遅延、外部カメラの RTMP 受信（`receive/`）
  media/            Android ライブラリ。カメラ・GPU 合成・符号化・音・録画・動画の再生。`input/feed/` は外部カメラの復号、`input/screen/` は画面の取り込み
  app/              画面（Compose）・前面サービス・組み立て
ios/
  LiveCore/         Swift Package。core と同じ中身。Linux で試験できる
  LiveStream/       Swift Package。RTMP(S) の送信と外部カメラの受信。通信（ByteChannel）だけを差し替えて Linux で試験する
  LiveMedia/        Swift Package。LiveMediaCore は撮影・合成・音・録画の判断と計算（Linux で試験）、LiveMedia は Apple の枠組みに触る薄い層
                    LiveMediaBroadcast は画面を撮る拡張の中身、LiveMediaParts は両方が使う符号化などの薄い層
  Broadcast/        画面を撮る拡張（F-20）の入口・申告・組み立ての設定。ios/App/project.yml が読み込む
  LiveApp/          Swift Package。iPhone のアプリの、画面以外の全部（進行・設定と記録の保存・ログイン・リモコン・画面の値と言葉）。Linux で試験する
  App/              SwiftUI の画面と、OS に触る薄い部品。XcodeGen の project.yml
tools/fakeyt/       擬似 YouTube（JVM・試験用）。配信枠・コメント・1万人規模のコメントの発生
tools/stand/        E2E の相手（JVM・試験用）。擬似 YouTube と本物の RTMP 受信（ffmpeg）をつなぎ、端末の外から回線を切る・コメントを送る
tools/e2e-ios.sh    iPhone の E2E。Mac ではシミュレーター、Linux では画面と撮影のほかを本物にして回す
tools/e2e.sh        エミュレーター・端末での E2E を全部。tools/release-check.sh は出荷用 APK の検査
```

- 依存の向き: app → media・stream・core。media と stream は core だけに依存する
- 担当どうしの約束は `core` ほかの interface の KDoc に書いてある。形を変えるときは、使う側も同じ変更で直す
- 両 OS で同じ判断になるよう、自動制御・コメントの試験は `testdata/` の同じ JSON を読む（決まりは `testdata/README.md`。Kotlin の読み口は core の testFixtures）
- パッケージ名 `app.livecaster`（仮。正式名が決まれば公開前に変える）
- iPhone の画面配信は、拡張 → 端末の中だけの RTMP（127.0.0.1）→ アプリ、とつなぐ。待ち合わせは App Group（`group.<アプリの識別子>`）に置く `screen-link.json` で、アプリが、場面に画面を出した配信のあいだだけ置く。拡張の識別子は `<アプリの識別子>.broadcast`。3つの名前は `ScreenShare`（LiveMediaCore）・`ios/Broadcast/broadcast.yml`・画面の側のボタンでそろえる

## 並行して足すときの分担

F-17・F-19〜F-36 を、Android 3人と iPhone 2人で同時に作るための決まり。全部入ったら、この節は消す。

| 担当 | 機能 | 主に触る所 |
|---|---|---|
| media | F-22〜F-30・F-36 | `media/`（`input/` の新しいファイルを除く）、`ui/SceneEditorScreen`・`ui/ScenesScreen`・`scene/`・`store/AssetStore` |
| input | F-17・F-19・F-20・F-21 | `stream/receive/`・`media/input/feed/`・`media/input/screen/`・core `companion/`、app の `input/`・`ui/InputScreens`・`ui/CompanionScreens`、`live/LiveService`・AndroidManifest |
| service | F-31〜F-35、投げ銭の保持の上限（両 OS） | core `chat/`・`youtube/`、`auth/`、`live/Moderation`・`live/AlertQueue`、`ui/CommentsScreen`・`ui/RecapScreen`・`ui/PrepareScreen`、`tools/fakeyt`、`ios/LiveCore` の Chat・YouTube |
| iPhone 映像 | F-01・04・05・08・11・12、F-17・20〜22・25・27〜30 | `ios/LiveStream`・`ios/LiveMedia` と、画面配信の拡張 `ios/Broadcast` |
| iPhone 画面 | F-02・03・06・07・09・10・13〜16、F-19・23・24・26・31〜36 | `ios/App` の画面・進行・ログイン・保存、project.yml |

- 機能は新しいファイルに書き、`live/LiveController`・`ui/Panels`・`ui/SettingsScreen`・`store/AppSettings`・`ui/icons/AppIcons`・`build.gradle.kts`・`NOTICE.md` のような共用のファイルには、つなぐ行だけを足す
- `core` の `scene/`・`control/`・`remote/`・`companion/` と `testdata/` の型は、もう置いてある。形を変えるときは、両 OS と `testdata/` を同じ変更で直し、ほかの担当に知らせる
- 外の映像と音は `LiveEngine.setFeed` に渡す。`FeedInput.createVideo` は場面に出したときだけ呼ばれ、`FeedAudio.read` は音のスレッドから呼ばれる（待たない）。合成の側は直さなくてよい
- 熱で止めるものは `ThermalLevel.allows(OptionalLoad)` で決める。自分でしきい値を持たない
- YouTube の新しい呼び出しは `LiveApi` に足さず、別の interface にする（いまの仮の部品と試験を、全員が直さずに済むように）
- iPhone の画面は `LiveMediaCore` の `LiveEngine` と `LiveStream` の `StreamPublisher` だけを見て作る。本物は `DefaultLiveEngine(assets:clock:)` と `RtmpStreamPublisher(clock:)`、プレビューは `EnginePreviewView`（`UIView`）で、どれも `LiveMedia` にある
- iPhone で、エンジンが自分で描くのは画像・文字・時計・固定コメント・通知・字幕・動画・外の映像・演出。ウィジェット・QR・重ねるコメント・お絵描きは、画面の側が描いて `LiveEngine.setPicture` で渡す（変わったときだけ）
- リモコンのつなぎ方（見つけ方・合言葉の確かめ方・送る形）は input が決めて `testdata/companion/` に見本を置き、iPhone はそれに合わせる

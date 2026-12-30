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
  data/             Android ライブラリ。端末の中のデータベース（Room。`history.db` と `studio.db`）・暗号化した保管（`SecretStore`）・前の版のファイルの取り込み
  app/              画面（Compose）・前面サービス・組み立て
ios/
  LiveCore/         Swift Package。core と同じ中身。Linux で試験できる
  LiveStore/        Swift Package。端末の中のデータベース（OS の SQLite。`history.db` と `studio.db`）。Linux で試験する
  LiveStream/       Swift Package。RTMP(S) の送信と外部カメラの受信。通信（ByteChannel）だけを差し替えて Linux で試験する
  LiveMedia/        Swift Package。LiveMediaCore は撮影・合成・音・録画の判断と計算（Linux で試験）、LiveMedia は Apple の枠組みに触る薄い層
                    LiveMediaBroadcast は画面を撮る拡張の中身、LiveMediaParts は両方が使う符号化などの薄い層
  LiveFace/         Swift Package。顔の点を取る推論（LiteRT）だけ。Apple 用の実物を取り込むので、Mac で組んで試験する
  Broadcast/        画面を撮る拡張（F-20）の入口・申告・組み立ての設定。ios/App/project.yml が読み込む
  LiveApp/          Swift Package。iPhone のアプリの、画面以外の全部（進行・設定と記録の保存・ログイン・リモコン・画面の値と言葉）。Linux で試験する
  App/              SwiftUI の画面と、OS に触る薄い部品。XcodeGen の project.yml
tools/fakeyt/       擬似 YouTube（JVM・試験用）。配信枠・コメント・1万人規模のコメントの発生
tools/stand/        E2E の相手（JVM・試験用）。擬似 YouTube と本物の RTMP 受信（ffmpeg）をつなぎ、端末の外から回線を切る・コメントを送る
tools/e2e-ios.sh    iPhone の E2E。Mac ではシミュレーター、Linux では画面と撮影のほかを本物にして回す
tools/e2e.sh        エミュレーター・端末での E2E を全部。tools/release-check.sh は出荷用 APK の検査
```

- 依存の向き: app → media・stream・data・core。media・stream・data は core だけに依存する
- 担当どうしの約束は `core` ほかの interface の KDoc に書いてある。形を変えるときは、使う側も同じ変更で直す
- 両 OS で同じ判断になるよう、自動制御・コメントの試験は `testdata/` の同じ JSON を読む（決まりは `testdata/README.md`。Kotlin の読み口は core の testFixtures）
- 規約とポリシーの本文、公開のページの URL は `legal/legal.json` の1か所。両 OS がそのまま同梱する（作り方は `docs/store/README.md`）。同意は Android `legal/Legal.kt` の `Consent`、iPhone `AppModel.hasConsented`。同意の前に通信やカメラを使う道を足さない
- パッケージ名 `app.livecaster`（仮。正式名が決まれば公開前に変える）
- iPhone の画面配信は、拡張 → 端末の中だけの RTMP（127.0.0.1）→ アプリ、とつなぐ。待ち合わせは App Group（`group.<アプリの識別子>`）に置く `screen-link.json` で、アプリが、場面に画面を出した配信のあいだだけ置く。拡張の識別子は `<アプリの識別子>.broadcast`。3つの名前は `ScreenShare`（LiveMediaCore）・`ios/Broadcast/broadcast.yml`・画面の側のボタンでそろえる

## 機能を足すときの決まり

- 機能は新しいファイルに書き、`live/LiveController`・`ui/Panels`・`store/AppSettings` のような共用のファイルには、つなぐ行だけを足す。`core` の `scene/`・`control/`・`remote/`・`companion/` と `testdata/` の型を変えるときは、両 OS を同じ変更で直す
- **熱**: 止めるものは `ThermalLevel.allows(OptionalLoad)` で決める。自分でしきい値を持たない
- **遠隔停止**: 止められる機能は `Feature`（両 OS で同じ名前）に足す。場面に貼るものは `Layer.feature` に1行足せば、配信の絵から外れ、記録にも残る。貼るもののほかは、`LiveController` がエンジンに渡す所と、画面の入口の両方で `isOn` を見る。保存した場面と設定は変えない
- **記録**: 熱と電池に効く機能は `featuresInUse()` に足す。入切が時刻つきで残り（`FEATURE_ON`・`FEATURE_OFF`）、何を使っていて熱くなったかを後から引ける。鍵・コメント・名前は書かない
- **YouTube から受け取った値**を保存するなら、期限とログアウトで消す道に入れる。データベースなら `youtube_broadcast` にぶら下げる（親を消せば、一緒に消える）。28日で消す（Android `data` の `HistoryStore.tidy`、iPhone `LiveStore` の `History`）。計測のファイルの視聴者数なども同じ
- **データベース**の表は `testdata/db/*.sql` が正。両 OS の試験が、実際に作った表と比べる。変えるときは、版を1つ上げ、両 OS の移行を同じ変更で書く。Android 10 の SQLite（3.22）で動く書き方だけを使う
- iPhone の配信中の記録は `SessionBook`（メモリの帳面）に足すだけにし、書くのは `LiveController+Records` の1本に任せる。投げ銭と出来事は最大1秒、計測は1分をまとめて、1つの取引で書く。書けなくても配信は止めない
- Android の配信中の記録は `SessionRecorder`（メモリの帳面）に足すだけにし、書くのは `HistoryStore` の1本に任せる。まとめ方は iPhone と同じ（投げ銭と出来事は最大1秒、計測は1分）。映像と音のスレッドから、データベースを呼ばない
- Android の秘密（配信キー・外部カメラの合言葉・アカウント・ウィジェットの URL）は `SecretStore` だけに置く。端末のデータは、`AppGraph.eraseEverything` がアプリの保存領域ごと消すので、置き場を足しても消し忘れない
- iPhone の秘密（配信キー・ログインの許可・ウィジェットの URL）は `SecretVault`（キーチェーン）だけに置く。名前を足したら `SecretVault.deleteAll` にも足す（「この端末のデータを消す」で残らないように）
- 外の映像と音は `LiveEngine.setFeed` に渡す。`FeedInput.createVideo` は場面に出したときだけ呼ばれ、`FeedAudio.read` は音のスレッドから呼ばれる（待たない）
- YouTube の新しい呼び出しは `LiveApi`（始める・終える・読む）に足さず、`StudioApi` のような別の interface にする
- iPhone の画面は `LiveMediaCore` の `LiveEngine` と `LiveStream` の `StreamPublisher` だけを見て作る。本物は `DefaultLiveEngine(assets:clock:)` と `RtmpStreamPublisher(clock:)`、プレビューは `EnginePreviewView`（`UIView`）
- iPhone で、エンジンが自分で描くのは画像・文字・時計・固定コメント・通知・字幕・動画・外の映像・演出。ウィジェット・QR・重ねるコメント・お絵描きは、画面の側が描いて `LiveEngine.setPicture` で渡す（変わったときだけ）

# 機能と、実装・試験の対応（Android）

仕様3章の F-01〜F-36 を、画面のボタンから本物の処理までコードでたどった結果。機能を足す・動かす変更では、同じ変更でここも直す。2026-12-30 の状態。

状態は3つだけ。

- **試験済み** — 端末なしの試験（`./gradlew jvmTest`）で確かめた。端末の部品が要らないか、要る部分が無い
- **実機待ち** — つながっていて、端末なしで試せるところは通った。カメラ・GPU・符号化・熱・本物の YouTube など、端末や相手が要るところはまだ
- **未実装** — コードが無い

エミュレーターの試験（`app`・`media` の `androidTest`）は、CI の API 29・35・36 で全部通った。KVM の無い機械の API 30 での記録と合わせて `docs/results/emulator.md`。本物の端末では、まだ走らせていない。下の表の「試験」には、走った試験だけを書く。

場所の書き方: `live/LiveController` は `android/app/src/main/kotlin/app/livecaster/` の下、ほかは先頭にモジュール名を付ける。

| 機能 | 要求 | 実装の場所（画面 → 進行 → 処理） | 走った試験 | 状態 |
|---|---|---|---|---|
| F-01 開始・終了・再接続 | OW-002・013 | `ui/PrepareScreen`・`ui/LiveScreen` → `live/LiveController`・`live/LiveService` → stream `RtmpStreamPublisher` | stream `RtmpDeliveryTest`・`ReconnectTest`・`RejectionTest`（本物の受信サーバー）、app `StandOnJvmTest`・`LiveControllerTest`・`LaunchTest`（出荷する組み立てで開く・前面サービス） | 実機待ち（本物の YouTube・モバイル回線・画面を消したままの継続） |
| F-02 ログインと配信枠・配信キー | OW-012 | `ui/Panels`・`ui/PrepareScreen` → `auth/GoogleAuthSession`・`store/StreamKeyStore`・data `SecretStore`（アカウント） → core `YouTubeLiveApi` | core `OAuthSessionTest`、fakeyt `YouTubeLiveApiTest`、app `YouTubeWiringTest`・`StandOnJvmTest`・`StreamKeyStoreTest` | 実機待ち（Google の同意の画面・本物の API。OAuth クライアントの登録が要る。登録するまでの版にはログインが入らない） |
| F-03 続きから配信 | OW-013 | `ui/Panels` → `live/LiveController`（`Continue`・`keepBroadcastLive`）→ core `YouTubeLiveApi.disableAutoStop` | app `LiveControllerTest`・`YouTubeWiringTest` | 実機待ち（2台の端末での引き継ぎ） |
| F-04 カメラと消音 | OW-009 | `ui/LiveScreen`・`ui/Panels`・`ui/InsetControls`（小窓）→ `live/LiveController` → media `engine/FrontInset`・`camera/`・`input/DeviceInputs` | media `FrontInsetTest`・`PairProfileTest`・`CameraCatalogTest`・`CameraChoicesTest`、app `InsetFramingTest`・`LiveControllerTest`・`ScreensTest` | 実機待ち（A56 で両方が届くことだけ確認。`results/camera-a56.md`） |
| F-05 顔の補正・メイク・フィルター | OW-010 | `ui/EffectsPanel` → `live/LiveController` → media `engine/FaceScout`・`face/`・`gl/FacePainter`・`gl/Compositor`・`EffectPresets` | media `FaceRenderTest`・`FaceMathTest`・`FaceSceneTest`・`CompositorTest`・`ShadersTest`（CG の顔を Mesa で描く） | 実機待ち（見た目・GPU の重さ） |
| F-06 貼り付けと場面 | OW-008 | `ui/ScenesScreen`・`ui/SceneEditorScreen` → `scene/SceneRepository` → data `StudioStore`（URL は `SecretStore`）・media `overlay/` | core `SceneCodecTest`・`SceneEditsTest`・`FileSceneStoreTest`、data `StudioStoreTest`・`SharedCaseTest`、media `OverlayTest`・`CompositorTest`、app `SceneEditsTest`・`ScreensTest` | 実機待ち（指での操作・配信に出た見た目） |
| F-07 ブラウザウィジェット | OW-008 | `ui/SceneEditorScreen` → media `overlay/WebWidget`・`WidgetTextures`、回数の上限は core `DefaultQualityController` | media `OverlayTest`、core `DefaultQualityControllerTest`・`SceneCodecTest`（枚数・https） | 実機待ち（WebView の描画。JVM では動かない） |
| F-08 BGM | OW-008 | `ui/SoundPanel` → `live/LiveController` → media `audio/`（`Players`・`Mixing`） | media `AudioTest` | 実機待ち（端末の曲の読み取り・聞こえ方） |
| F-09 コメントの取得は1か所 | OW-005 | `live/LiveController` → core `DefaultChatHub` → 一覧・固定・通知・記録・迷惑の候補 | core `DefaultChatHubTest`、fakeyt `ChatEndToEndTest`、`docs/results/chat-load.md`、app `StandOnJvmTest`・`AlertQueueTest` | 実機待ち（本物の `streamList` の応答・端末の電池） |
| F-10 固定・送信・非表示・追放・スパム | OW-012 | `ui/CommentsScreen`・`ui/ActingChannel`（操作するチャンネル・相手へのリンク・隠す・報告） → `ui/AppViewModel`・`live/Moderation`・`live/SpamWatch` → core `DefaultChatHub`・`YouTubeLiveApi`・`SpamDetector` | core `SpamDetectorTest`、app `ModerationTest`・`LiveControllerTest`・`YouTubeWiringTest`・`ScreensTest`・`StandOnJvmTest` | 実機待ち（本物の API） |
| F-11 熱・回線の自動制御 | OW-004 | `live/LiveController`（1秒ごと・開始前の熱も渡す）→ core `DefaultQualityController` → media `DefaultLiveEngine.applyQuality`・media `device/DeviceHealth` | core `DefaultQualityControllerTest`・`ClosedLoopTest`、media `DeviceHealthTest`、app `LiveControllerTest`・`HeatCutsTest`（知らせの文） | 実機待ち（境目の温度は仮の値。A56 の測定で決める） |
| F-12 録画 | OW-015 | `ui/Panels`・`ui/SettingsScreen` → `live/LiveController` → media `record/` | media `RecorderTest`、app `LiveControllerTest` | 実機待ち（長時間・空き容量） |
| F-13 使う人に合わせた調整 | オーナー 2026-12-30 | `ui/PrepareScreen`（提案と断り）・`ui/SettingsScreen`（停止・初期化）→ `live/LiveController.learn` → core `profile/` | core `DefaultPersonalizerTest`・`OutcomeRecorderTest`・`FileProfileStoreTest`、app `LiveControllerTest` | 試験済み（提案の当たり外れは、実機の履歴が溜まってから見る） |
| F-14 記録とまとめ・JSON | OW-006 | `live/LiveController`（1秒ごと）→ core `FileSessionLog`・data `HistoryStore`（`SessionRecorder`）、`ui/RecapScreen`（YouTube の数字と、このアプリの数字を分ける） | core `FileSessionLogTest`（28日とログアウトで YouTube の数だけを消す）、data `HistoryStoreTest`・`HistoryImportTest`・`SchemaTest`（作成の文と同じ表）・`SharedCaseTest`（`testdata/db` の両 OS の見本）、app `RecordedFeaturesTest`（小窓・補正・投げ銭・熱の段が表に入り、遠隔で止めた分は入らない）・`LiveControllerTest`（機能の入切・落ちたあとに一覧と合計が戻り二度鳴らない）・`StandOnJvmTest`（書き出しに鍵・コメント・名前が無いこと）・`YouTubeWiringTest` | 試験済み（ファイルを渡す画面は実機で見る） |
| F-15 要望・更新のお知らせ | OW-016・017 | `ui/SettingsScreen` → `feedback/FeedbackSender`・`remote/RemoteConfigRepository`（設定の丸印は、未読のお知らせか新しい版） | app `RemoteConfigTest`・`ScreensTest` | 実機待ち（受け取り先の URL がまだ無い。無い版は共有の画面を開く） |
| F-16 遠隔の設定と停止 | OW-022 | `remote/RemoteConfigRepository` → core `remote/`（割り当ての1台の上限も）、各画面と `live/LiveController` が `isOn` を見る | core `RemoteConfigReaderTest`、app `RemoteConfigTest`・`LiveControllerTest`・`StageControlsTest`（足した機能を全部止める） | 実機待ち（配る先の URL がまだ無い） |
| F-17 外部カメラ | OW-011 | `ui/InputScreens`・`ui/SceneEditorScreen` → `input/ExternalCamera` → stream `receive/RtmpReceiver`（合言葉・同じ回線だけ。合言葉は data `SecretStore`）→ media `input/feed/EncodedFeed`（復号・そろえ）→ `LiveEngine.setFeed` | stream `RtmpReceiverTest`（ffmpeg から本物の映像を送る）、media `PlayoutTest`・`GeometryTest`、core `LocalNetworkTest`、app `ExternalCameraTest`・`ScreensTest` | 実機待ち（端末の復号・Wi-Fi の揺れ・熱） |
| F-18 AI サムネイル・ショート | OW-018 | — | — | 未実装（仕様で公開後） |
| F-19 リモコン | PRISM の63機能 | 受ける側: `ui/CompanionScreens` → `input/CompanionDesk`・`CompanionControl` → core `companion/CompanionHost`。つなぐ側: `input/CompanionRemote` → core `CompanionClient`。つなぎ方は `companion-protocol.md` | core `CompanionLinkTest`・`CompanionTest`、app `CompanionTest`・`ScreensTest`（どれも本物のソケット） | 実機待ち（2台の端末・iPhone との相互） |
| F-20 画面の配信 | PRISM の63機能 | `ui/InputScreens` → `input/ScreenShare`・`live/LiveService`（前面サービスの種類）→ media `input/screen/ScreenFeed` → `LiveEngine.setFeed`。映すものの切り替え・許可を尋ねる所・重ねるものは `ui/SourceControls`。操作の部品と浮かぶコメントは `input/FloatingControls` | media `ScreenSizeTest`、app `ScreenShareTest`・`ScreensTest` | 実機待ち（画面と端末の音の取り込み・前面サービス・浮く部品・浮かぶコメントの下のゲームを触れること） |
| F-21 自動字幕 | PRISM の63機能 | `ui/InputScreens`・`ui/SceneEditorScreen` → `input/Captions`（いつ聞くか・熱・やり直し）→ `input/AndroidSpeech`（端末内の認識だけ）、音は media `LiveEngine.setMicTap` から | app `CaptionsTest`・`ScreensTest`、media `OverlayTest` | 実機待ち（認識そのもの・配信とのマイクの共用・熱） |
| F-22 動画・再生リスト・オープニング | PRISM の63機能 | `ui/ScenesScreen`（オープニング）・`ui/LayerSections` → `live/LiveController` → media `playlist/` | core `SceneCodecTest`、media `PlaylistPlayerTest`、app `StageControlsTest`・`ScreensTest` | 実機待ち（端末の復号器での動画の再生・そのときの熱） |
| F-23 お絵描き | PRISM の63機能 | `ui/Drawing`（配信中・場面の編集）→ `live/LiveController` → media `overlay/ArtworkPainter` | core `SceneCodecTest`、media `LayersOnGpuTest`、app `StageControlsTest`・`ScreensTest` | 実機待ち（指での描き心地） |
| F-24 QR | PRISM の63機能 | `ui/LayerSections` → core `qr/QrCode` → media `overlay/ArtworkPainter` | core `QrCodeTest`（ZXing で読み戻す）、media `LayersOnGpuTest`、app `ScreensTest` | 実機待ち（1080p の配信を別の端末で読み取る） |
| F-25 動き | PRISM の63機能 | `ui/LayerSections`・`ui/StagePanels` → `live/LiveController` → media `overlay/`（`Motion`・`FrameSequence`・`AnimatedTextures`） | core `SceneCodecTest`・`OptionalLoadTest`、media `MotionTest`・`FrameSequenceTest`・`LayersOnGpuTest`、app `StageControlsTest`・`ScreensTest` | 実機待ち（見た目・熱） |
| F-26 コメントを重ねる・自動で消す | PRISM の63機能 | `ui/SceneEditorScreen`・`ui/LayerSections` → `live/LiveController`（`flowingComments`）→ media `overlay/CommentFlow`・`OverlayPlanner` | core `SceneCodecTest`、media `OverlayTest`・`LayersOnGpuTest`、app `StageControlsTest` | 実機待ち（本物のコメントでの見た目） |
| F-27 画質の拡張 | PRISM の63機能 | `ui/SettingsScreen` → `live/LiveController`（`codecFor`・`FormatWatch`）→ media `encode/`、熱と履歴での下げ方は core | core `DefaultQualityControllerTest`・`DefaultPersonalizerTest`、media `EncoderCatalogTest`・`AnnexBTest`、stream `RtmpDeliveryTest`（HEVC が受信サーバーに届く）、app `StageControlsTest`・`ScreensTest` | 実機待ち（HEVC・1440p・60コマの符号化と、下げて始めるところ。YouTube が受けるか） |
| F-28 カメラの手動設定 | PRISM の63機能 | `ui/CameraPanel`・`ui/Stage`・`ui/Panels` → `live/LiveController`・`live/StageScene` → media `camera/` | media `CameraCatalogTest`・`CameraChoicesTest`・`GeometryTest`、app `StageControlsTest`・`ScreensTest` | 実機待ち（ピント・ISO・シャッター・色合いの効き） |
| F-29 音 | PRISM の63機能 | `ui/SoundPanel` → `live/LiveController` → media `audio/`（`Mixing`・`MicDevices`・`NoiseReducer`・`Players`） | media `AudioTest`・`NoiseReducerTest`、app `StageControlsTest`・`ScreensTest` | 実機待ち（USB・Bluetooth のマイクの切り替わり・雑音を減らした声の聞こえ方） |
| F-30 遅延 | PRISM の63機能 | `ui/SettingsScreen`・`ui/LiveScreen`（終え方）→ `live/LiveController`・`live/StreamDelay` → stream `DelayedPublisher`・`DelayLine` | stream `DelayedPublisherTest`・`RtmpDeliveryTest`（本物の受信サーバーで、切れた後も続きが届く）、app `StageControlsTest`・`ScreensTest` | 実機待ち（本物の YouTube での30秒・60秒と、メモリの量） |
| F-31 予約と枠の設定 | PRISM の63機能 | `ui/Panels`・`ui/BroadcastSetupScreen` → `ui/StudioModel`・`live/BroadcastSetups`・`live/MadeBroadcasts`（使わなかった枠を消す）・`live/LiveController`（配信中の知らせ）→ core `YouTubeLiveApi`・`YouTubeStudioApi`、`store/ThumbnailStore` | fakeyt `YouTubeLiveApiTest`・`YouTubeStudioApiTest`、app `MadeBroadcastsTest`・`StudioFlowTest`・`YouTubeWiringTest`・`ScreensTest` | 実機待ち（本物の API・サムネイルの権限・写真と日時を選ぶ画面） |
| F-32 広告 | PRISM の63機能 | `ui/StudioPanels`（「ほか」の板）→ `ui/StudioModel` → core `YouTubeStudioApi` | fakeyt `YouTubeStudioApiTest`、app `StudioFlowTest`・`ScreensTest`（収益化していないと出ない） | 実機待ち（収益化しているチャンネルでの配信） |
| F-33 管理者・制限・ギフト | PRISM の63機能 | `ui/CommentsScreen`・`ui/StudioPanels`（止める長さ・任命・管理の画面・Studio を開く）→ `live/Moderation`・`ui/StudioModel` → core `YouTubeLiveApi`・`YouTubeStudioApi` | core `ChatApiCodecTest`、fakeyt `YouTubeStudioApiTest`、app `StudioFlowTest`・`ModerationTest`・`ScreensTest` | 実機待ち（本物のギフトの絵と個数・Studio のリンク先） |
| F-34 分析・アカウント・履歴 | PRISM の63機能 | `ui/RecapScreen`・`ui/InsightsSection`・`ui/Panels`（切替）・`ui/LiveScreen`（高評価）→ `live/LiveController`（1分ごと）・`auth/GoogleAuthSession` → core `InsightsRecorder`・`YouTubeStudioApi`、data `HistoryStore` | core `SessionInsightsTest`、app `StudioFlowTest`・`LiveControllerTest`・`YouTubeWiringTest`・`ScreensTest` | 実機待ち（アカウントの切替・ブランドアカウント） |
| F-35 ログインなしのコメント | PRISM の63機能 | `ui/LiveScreen`・`ui/StudioPanels` → `live/LiveController`・`live/PublicChat` → core `PublicLiveLookup`・`DefaultChatHub` | fakeyt `YouTubeLiveApiTest`、app `StudioFlowTest`・`YouTubeWiringTest`（キーだけの版）・`AppSignatureTest`（キーを限るための印）・`ScreensTest` | 実機待ち（API キーがまだ無い。無い版では項目を出さない） |
| F-36 素材の一覧 | PRISM の63機能 | `ui/LibraryScreen` → `ui/AppViewModel` → `store/AssetStore`・data `StudioStore`・`scene/SceneEdits` | app `AssetStoreTest`・`SceneEditsTest`・`ScreensTest` | 実機待ち（写真・ファイルの選択画面からの取り込み） |
| 端末のデータの期限と消去（仕様8章） | 審査（`docs/store/checklist.md` S-2・S-8） | `ui/SettingsScreen`・`CleanUpService`（1日1回）・`AppGraph.start` → `live/LiveController`（`forgetExpired`・`forgetAccount`・`forgetYouTube`）→ data `HistoryStore`、`AppGraph.eraseEverything` | data `HistoryStoreTest`・`SharedCaseTest`（`purge/`）・`SecretStoreTest`、core `FileSessionLogTest`・`FileSceneStoreTest`（退けた控えの URL）、app `LiveControllerTest`・`MadeBroadcastsTest`・`ScreensTest`（`erasing`）・`CleanUpServiceTest`。iPhone は `HistoryTests`・`MetricsTests`・`RecordTests`・`MadeBroadcastsTests` | 実機待ち（1日1回の間隔・Keystore・OS による消去） |
| 前の版からの上書き | 試用版の利用者 | `AppGraph.start` → `store/AppSettings`・`store/AssetStore`・data `StudioStore`・`HistoryImport`・`SecretStore` | app `UpgradeTest`（0.1.0・0.2.0 が書いた保存ファイル `testdata/upgrade/`） | 実機待ち（端末の Keystore で暗号にした配信キーと、APK の上書き） |
| 規約への同意・本文・取り消し方・YouTube の出所の表示・規約の確約・ログインのボタン | 審査（`docs/store/checklist.md` S-1・S-5・S-10〜S-15） | `ui/LegalScreens` → `legal/Legal`・`AppGraph.consent` ← `legal/legal.json` | app `ScreensTest`（`consent`・`legalInSettings`・`readyWithAccount`・`live`）・`LaunchTest`、`docs/store/check.py` | 試験済み（公開のページの URL がまだ無い） |

PRISM の番号ごとの状態は `prism-coverage.md`。

## 機能をまたぐ仕組みに、入っているか

止める・下げる・残す・保存するの4つは、機能ごとに作らず、まとめて1か所で決める。機能を足したら、この表の行も足す。両 OS で同じ。

| 機能 | 遠隔停止（`Feature`） | 熱で止まる段（`OptionalLoad`） | 記録に残る入切 | 場面・設定の保存 |
|---|---|---|---|---|
| F-04 小窓 | `DUAL_CAMERA` | HOT で写真に替える（Android） | 残る | 場面 |
| F-05 補正 | `BEAUTY` | 段ごとに軽くする | 残る | 設定・プリセット |
| F-07 ウィジェット | `WIDGET` | 更新を毎秒1回まで下げる（通知を落とさない） | 残る | 場面 |
| F-08 BGM・F-29 音 | `BGM`・`NOISE_REDUCTION`・`EXTERNAL_MIC` | 雑音の抑制は CRITICAL | 残る | 設定 |
| F-12 録画 | `RECORDING` | — | 残る | — |
| F-17 外部カメラ・F-20 画面の配信 | `EXTERNAL_CAMERA`・`SCREEN_SHARE` | — | 残る | 場面 |
| F-21 字幕 | `CAPTIONS` | HOT | 残る | 場面 |
| F-22 動画 | `PLAYLIST` | CRITICAL | 残る | 場面 |
| F-23 お絵描き・F-24 QR | `DRAWING`・`QR` | —（止まった絵を貼るだけ） | 残る | 場面（配信中に描いた線は残さない） |
| F-25 動き | `MOTION` | HOT | 残る | 場面 |
| F-26 重ねるコメント | `COMMENT_OVERLAY` | — | 残る | 場面 |
| F-27 画質 | `HIGH_QUALITY`・`HEVC` | 画質の段を下げる | 残る | 設定 |
| F-28 手動の撮影 | `MANUAL_CAMERA` | — | 残る | —（次の配信は自動から） |
| F-30 遅延 | `STREAM_DELAY` | — | 残る | 設定 |
| F-33 ギフトの絵 | — | HOT（`COMMENT_IMAGES`） | — | — |

記録の試験は Android `LiveControllerTest`、iPhone `LiveControllerTests`。停止の試験は Android `StageControlsTest`、iPhone `LiveControllerTests`。

## たどって見つけ、直した切れ目

| 機能 | 切れていたこと | 直し方 |
|---|---|---|
| F-04 | 前後を同時に映せない機種で項目が消えるだけで、仕様の「切替に案内」が無かった | 項目は残して押せなくし、「切替」を案内する（のちに、写真の小窓を出す形に変えた。`front-inset.md`） |
| F-06 | 文字のふちを「無し」にしても、保存すると黒いふちに戻った（保存で「無し」が省かれ、読むと既定の黒になる） | 場面だけは「無し」も書く |
| F-01 | 始めるを押した直後に取り消すと、「準備中」のまま戻れなかった | 順番待ちの取り消しでも、準備の画面に戻す |
| F-14 | 記録に、どの機能を使っていたかが残らなかった。YouTube の数は計測のファイルに残り続けた | 機能の入切を時刻つきで残す。数は28日とログアウトで消す |
| F-16 | お絵描き・QR・手動の撮影・高い画質・外のマイクを、遠隔で止める口が無かった | 5つを足し、配信の絵・エンジンの設定・画面の入口の3か所で見る |
| F-34 | まとめの移り変わりが、途中で落ちると残らなかった | 1分ごとに控える |
| F-10 | 迷惑なコメントを選ぶ判定はあるのに、どの画面からも使われていなかった | コメントの画面に「迷惑かも」を足した。選ぶだけで、消すのは配信者 |
| F-11 | 熱い端末でも最初は選んだ画質で始まり、直後に下がって画が乱れた | 始める前の熱を先に渡し、下げた画質から始める |
| F-15 | 新しい版があっても、お知らせを開くまで分からなかった | 設定の丸印に含める |

## 長い配信で落ちる・止まるところを点検して、直したもの

「試験」が空のものは、GPU・カメラ・WebView が要り、端末なしでは確かめられない（組み立てと lint だけ通っている）。

| 起きること | 直し方 | 試験 |
|---|---|---|
| 熱・回線・通話の見張りを OS に断られると、アプリを開いた瞬間に落ちる | その値だけを諦めて開く | `LaunchTest` |
| 送信が同じ理由で続けて断られると、始め直しが止まったままになる | 届いた知らせではなく、いまの状態を見て始め直す | `LiveControllerTest` |
| 送信の始め直しと映像の作り直しが重なると、アプリが落ちる | 始め直しを1つずつ行う | `LiveControllerTest` |
| 映像を作り直した直後にまた失敗すると、映像が戻らない | 間を空けながら、戻るまで続ける | `LiveControllerTest` |
| 枠を作る通信のあいだにカメラ・GPU を失うと、アプリが落ちる。つなぐ途中なら待ち続ける | 始められない理由として画面に出す | `LiveControllerTest` |
| 録画などで空きが無くなると、設定・学習の保存で落ちる | 保存を諦め、終える手順は続ける | `LiveControllerTest` |
| 映像を作り直すと、録画が止まったままになる | 利用者が止めていなければ、続きを別のファイルに録る | `LiveControllerTest` |
| 落ちたあとのまとめに、再生できない書きかけの録画が並ぶ | 書き終えたものだけを出す | `LiveControllerTest` |
| 前後同時に使える組の選び方しだいで、1台だけの配信でも超広角などで写す | 主のカメラを含む組を選ぶ | `CameraCatalogTest` |
| 失敗の知らせが無いまま、カメラの絵（5秒）や符号化（8秒）が止まる | 見張って、カメラを開き直す・映像を作り直す | 止まったことの判定だけ `TimingTest` |
| GPU の文脈を失うと、アプリが落ちるか、カメラと符号化器を放せず次が開けない | 作り直しに回し、片づけは途中で失敗しても最後まで行う | |
| 作り直しの途中で配信を終えると、カメラを握ったままになる | 片づけは途中でやめない | |
| 準備から配信へ画面が替わるとき、前の面の片づけが新しいプレビューを消すことがある | 自分の面のときだけ外す | |
| 配信中に WebView が更新されると、アプリが落ちる | そのウィジェットだけを閉じ、開き直しを続ける | |
| 毎秒の仕事・映像の作り直しが一度でも思わぬ失敗をすると、熱に合わせて画質を下げることも、映像が戻ることも無くなる | その1回だけを諦めて続ける | `LiveControllerTest` |
| 終える途中で部品が失敗すると、「終えています」のままカメラを握り続ける | 全部を手放して準備に戻す。まとめは記録から作り直せる | `LiveControllerTest` |
| 送り先に断られ続けると、3秒ごとに休まずつなぎ直して、熱と通信量を使う | 10秒まで間を延ばし、回線が替わったらすぐ送り直す | `LiveControllerTest` |
| つながらないウィジェットを、5秒ごとに開き直し続ける（失敗を隠す空のページを「読めた」と数えていた） | 1分まで間を延ばす | `WebWidgetTest` |
| ウィジェットのページが確認の窓を開くと、窓が配信に映り、ページが止まる | 窓は全部断る | |
| 映像・音・素材の糸で思わぬ失敗をすると、アプリごと落ちる | 部品の失敗として扱い、作り直しか次の素材へ回す | |
| 壊れた動く画像（大きさの嘘）で、復号の側が落ちる | 復号する前に大きさを確かめ、合わないコマは描かない | `FrameSequenceTest` |
| 知らせの番号や予定の枠が重なって届くと、一覧の画面が落ちる | 同じ番号は1つにまとめる | `RemoteConfigTest` |
| 出し切れなかった投げ銭の通知が、次の配信の始めに鳴る | 終えるときに空にする | `AlertQueueTest` |
| 静かな時間が続くと、自動字幕が「聞き取れない」と見て止まる | 長く聞いていて終わった回は、失敗に数えない | `CaptionsTest` |

## 外から届く口を、攻める側から見て直したもの

リモコンと RTMP の受信は、同じ Wi-Fi の誰でもつなげる。使っているあいだだけ開き、閉じると待ち受けも終わる。

| できたこと | 直し方 | 試験 |
|---|---|---|
| 名乗らない接続を並べて、正しい相手を入れなくする | 名乗らない接続は、相手の番地ごとに2本・5秒まで | `CompanionLinkTest`・`RtmpReceiverTest` |
| 思わぬ値を送って受け口の糸を落とし、アプリごと（配信ごと）終わらせる | どの失敗も、その1本を切るだけにする | `CompanionLinkTest`・`RtmpReceiverTest` |
| 偽のリモコン先が合言葉の計算を1回にさせ、受け取った証明から合言葉を手早く当てる（両 OS） | 10万回より少なければ、答える前に切る | `CompanionLinkTest`・`CompanionTests`（iPhone） |
| 画面の配信中にリモコンの合言葉・外部カメラの鍵・場面のウィジェットの URL を開くと、そのまま配信に映る | 画面を配信しているあいだ、その画面だけ映さない | 端末で確かめる |
| 1つの便りに収まらない様子を送ろうとして、つながりが切れる・返事を読まない相手が居座る | 収まらない様子は送らない。5秒読まない相手は切る | `CompanionLinkTest`・`RtmpReceiverTest` |

## 画面から届かないと分かっていること

- 配信キーだけの配信では、公開の配信の URL を入れたときだけコメントを読む（F-35）。限定公開・非公開の配信は、ログインが要る
- 低速モード・メンバー限定・チャンネル側のブロックは、API に口が無い。「コメントの管理」から YouTube Studio を開く
- 投げ銭の通知に「この段より上だけ」を選ぶ欄が無い（判定は `AlertQueue` にある）。仕様は求めていない

# 機能と、実装・試験の対応（iPhone の画面とアプリ本体）

`ios/App`・`ios/LiveApp` の分。映像・音・送信（`ios/LiveMedia`・`ios/LiveStream`）は含めない。2026-12-30 の状態。

Mac（Xcode 26.6）で組み立て、シミュレーター（iPhone 11 Pro・iOS 26.5）で画面の試験を通した。実機用（出荷用の設定・署名なし）の組み立ても通っている。どれも `.github/workflows/ios.yml` で回る。
画面の試験は `ios/App/UITests`: `LiveFlowTests`（最初の起動 → 設定 → 開始 → コメント → 固定 → 切断と復帰 → 終了 → まとめ → 受けた映像の検査）、`ScreenTourTests`（配信前の全画面・場面の編集・小窓の操作）、`WhileLiveTests`（配信中の板と小窓）。相手は `tools/stand`、カメラは仮のもの（`SimulatedCameras`）。

状態の列の読み方: 「画面で確認」はシミュレーターで操作して結果まで見たもの、「開くまで」は画面が開くことだけを見たもの、「画面は未確認」は組み立てと Linux の試験だけのもの。**どれも、実機ではまだ動かしていない。** カメラ・前後同時・熱・裏の動き・本物の YouTube は実機待ち。

同じ道を、画面と撮影のほかを本物にした形（`StandTests`）でも Linux で通している: 開始 → 配信枠が始まる → コメント → 固定 → 回線断と復帰 → 終了 → まとめ → 書き出しに鍵と名前が無いこと → 受けた映像の検査。

| 機能 | 実装の場所（画面 → 進行 → 処理） | 走った試験 | 状態 |
|---|---|---|---|
| F-02 ログインと配信枠・配信キー | `UI/Panels` → `Model/AppModel+Account` → LiveCore `GoogleSignIn`、`Platform/GoogleConsent`・`Platform/KeychainVault` | `AppModelTests`・`PartsTests` | 画面で確認（擬似 YouTube の枠・配信キーの保存）。本物の Google のログインは、クライアントの登録後に実機で |
| F-03 続きから配信 | `UI/PrepareScreen`・`UI/Panels` → `Live/LiveController` | `LiveControllerTests` | 画面は未確認。実機待ち（2台の端末での引き継ぎ） |
| F-06 貼り付けと場面 | `UI/ScenesScreen`・`UI/SceneEditorScreen`・`UI/LayerControls` → `Scene/` → `Store/SceneRepository` → `Store/StudioSceneStore`・LiveStore `Studio`（URL はキーチェーン） | `PartsTests`、LiveStore `StudioTests` | 画面で確認（文字・QR・お絵描きを足して保存・横向き・場面の一覧） |
| F-07 ブラウザウィジェット | `Platform/WidgetPainter`（WKWebView の画を渡す）、開く・回数は `Picture/WidgetPlan` | `PartsTests` | 画面は未確認。実機待ち（取り出しの重さと熱） |
| F-09 コメントの取得は1か所 | `Live/LiveController` → LiveCore `DefaultChatHub` | `LiveControllerTests`・`AppModelTests` | 画面で確認 |
| F-10 固定・送信・非表示・追放 | `UI/CommentsScreen`・`UI/ActingChannel` → `Model/AppModel`・`Live/Moderation` | `PartsTests`・`AppModelTests`・`PolicyTests` | 固定は画面で確認。ほかの操作は板が開くまで |
| F-13 使う人に合わせた調整 | `UI/PrepareScreen`・`UI/SettingsScreen` → `Live/LiveController` | `LiveControllerTests`（最後に使った設定を変えないことを含む） | 画面は未確認 |
| F-14 記録とまとめ・JSON | `UI/RecapScreen` → `Live/LiveController+Records` → `Store/HistoryStore`・LiveStore `SessionBook`・`History`、LiveCore `FileSessionLog` | `LiveControllerTests`・`RecordTests`（小窓・補正・熱の段が表に入る・落ちたあとに一覧と合計が戻る・二度鳴らない・1秒以内に書く・空きが無くても続く）、LiveStore `SchemaTests`（作成の文と同じ表・移行・壊れたとき）・`SharedCaseTests`（`testdata/db` の両 OS の見本）・`HistoryTests` | まとめは画面で確認。JSON の書き出しは画面は未確認 |
| 端末のデータの期限と消去（仕様8章） | `UI/SettingsScreen`・`App/LiveCasterApp`（`Housekeeping`）・`App/Boot` → `Model/AppModel+Data` → `Store/LocalStorage`・LiveStore `History` | `RecordTests`（28日・配信中のログアウト・全部消す）、LiveStore `SharedCaseTests`（`purge/`） | 画面は未確認。実機待ち（OS に起こされる消去・キーチェーン・ウィジェットのページの記憶） |
| 前の版からの上書き | `App/Boot` → `AppServices.assemble` → `Store/SettingsStore`・`Store/Secrets`・LiveStore `Studio`・`History`（取り込み） | `UpgradeTests`（データベースにする前の形の保存ファイル `testdata/upgrade/`） | Linux で確認。実機待ち（TestFlight での上書き） |
| F-15 お知らせ・要望 | `UI/SettingsScreen` → `Remote/Feedback` | `PartsTests` | 開くまで（受け取り先が未定） |
| F-16 遠隔の停止 | `Remote/RemoteConfig` → 各画面の `model.isOn` | `PartsTests`（1時間ごとに取りに行く）・`LiveControllerTests`・`MadeBroadcastsTests`（割り当ての上限） | 画面は未確認 |
| F-19 リモコン | `UI/CompanionScreens` → `Companion/`、暗号は `Platform/SystemCiphers` | `CompanionTests`（Android の見本 `testdata/companion` と同じ鍵・証明・暗号文になること、外れた合言葉、切れたとき） | 開くまで。実機待ち（実機どうし・Android との相互） |
| F-23 お絵描き・F-24 QR | `UI/Stage`・`UI/LayerControls` → `Picture/PictureBoard` → `Platform/ScreenPainter`・`Platform/Pictures` | `PartsTests`・`AppModelTests` | 画面で確認（合成した映像の QR を読む・配信中に描く）。別の端末で QR を読むのは実機待ち |
| F-26 コメントを重ねる・自動で消す | `Live/CommentOverlay` → `Picture/PictureBoard` | `LiveControllerTests` | 画面は未確認。実機待ち（毎秒500件での見え方と熱） |
| F-31 枠の設定と予約 | `UI/StudioScreens` → `Live/LiveController+Studio`・`Live/MadeBroadcasts` | `StudioTests`・`MadeBroadcastsTests` | 開くまで。実機待ち（本物の YouTube） |
| F-32 広告 | `UI/Panels` → `Live/LiveController+Studio` | `StudioTests` | 画面は未確認。実機待ち（収益化しているチャンネル） |
| F-33 管理者・ギフト | `UI/CommentsScreen`・`UI/StudioScreens` → `Live/Moderation` | `PartsTests`・`StudioTests` | コメントの操作の板が開くまで |
| F-34 高評価・まとめの移り変わり | `UI/LiveScreen`・`UI/RecapScreen` → `Live/LiveController+Watching` → `Store/HistoryStore` | `StudioTests`・`LiveControllerTests`（落ちる前までの分が残る） | まとめの画面で確認 |
| F-35 ログインなしのコメント | `UI/Panels` → `Live/LiveController` | `AppModelTests`・`LiveControllerTests` | 画面は未確認 |
| F-36 素材 | `UI/AssetsScreen` → `Store/AssetLibrary` → LiveStore `Studio` | `PartsTests`、LiveStore `StudioTests` | 開くまで |
| 規約への同意・本文・取り消し方・YouTube の出所の表示・規約の確約・ログインのボタン | `UI/LegalScreens`・`UI/RootView` → `Model/AppModel+Policy`・`Legal/Legal` ← `legal/legal.json` | `PolicyTests` | 画面は未確認（本文のファイルが入ることも、Mac で確かめる） |
| ほかの担当の機能の、設定と操作（F-01・04・05・08・12・17・20〜22・25・27〜30） | `UI/LiveScreen`・`UI/Panels`・`UI/SoundPanel`・`UI/InputScreens`・`UI/SettingsScreen` → `Live/LiveController` → `LiveEngine` の口 | `LiveControllerTests`・`ScreenTextTests` | 設定の画面・小窓・消音・演出・省電力は画面で確認。ほかは開くまで |

# 機能と、実装・試験の対応（iPhone の映像・音・送信）

`ios/LiveStream`・`ios/LiveMedia`・`ios/Broadcast` の分。2026-12-30 の状態。画面と進行は、上の節。

Mac で組み立て、シミュレーターで次を動かした: `ApplePartsTests`（Metal の合成の向き・色・丸の抜け、VideoToolbox の H.264・HEVC の符号化と復号、AAC の往復、描画の片づけ）と、上の節の画面の試験（合成 → 符号化 → `NetworkChannel` → 本物の RTMP 受信、切断と復帰、ffprobe での照合）。
判断と計算の試験は Linux で走らせたもの。`LiveStream` は本物の TCP の回線と ffmpeg を相手に、`LiveMediaCore` は仮の端末（カメラ・符号化器・描画）と手で進める時計で動かす。**カメラ（`CaptureCameras`）・画面を撮る拡張・画質・熱・電池は、どの行もまだ実機で確かめていない。**

| 機能 | 実装の場所（判断 → 端末に触る所） | 走った試験 | 状態 |
|---|---|---|---|
| F-01 開始・終了・再接続 | LiveStream `RtmpStreamPublisher`・`PublishLink`・`SendQueue` → `Net/NetworkChannel` | `DeliveryTests`（ffmpeg が受けて ffprobe で照合・細い回線・切断）・`ReconnectTests`・`RejectionTests`（断られた理由・鍵が文に出ないこと）・`SendQueueTests`・`WireTests` | 実機待ち（TLS と本物の YouTube） |
| F-04 カメラと消音 | `Engine/CameraPlan`・`Engine/VideoPipeline` → `CaptureCameras`・`EngineMicrophone` | `CameraPlanTests`・`VideoPipelineTests`・`EngineTests` | 実機待ち（前後同時・向き・割り込みからの戻り） |
| F-05 顔の補正・メイク・フィルター | `UI/EffectsPanel`・`EffectDials` → `Engine/FaceDesk`・`FaceScout`・`Look/Face/` → `LiveFace`（顔の点）・`Shaders/Face.metal`・`Compose.metal`・`MetalFaces` | `FaceNumbersTests`（Android と同じ数値）・`FaceDeskTests`・`FaceShaderTests`（シェーダーを CPU で動かす）・`EffectDialTests`、Mac の `FaceLookTests`（本物のモデルと Metal） | 実機待ち（見た目・GPU の重さ） |
| F-08 BGM・F-29 音 | `Audio/` → `EngineMicrophone`・`AssetMediaReader` | `MixingTests`・`PcmTests`・`NoiseTests`・`AudioProgramTests`・`SoundEngineTests` | 実機待ち（聞こえ方・マイクの切替） |
| F-11 熱・回線の自動制御 | LiveCore の判断を `Engine/VideoPipeline`・`CameraPlan` が受ける | `VideoPipelineTests`・`CameraPlanTests`、LiveApp `HeatCutsTests`（知らせの文）・`LiveControllerTests` | 実機待ち（境目の温度） |
| F-12 録画 | `Record/Mp4Writer`・`Record/Recorder` | `RecorderTests`・`SampleFormatTests`・`SinkHubTests`（ffprobe で照合。分割・空き不足・書き込みの遅れ・前回の書きかけの片づけ） | 実機待ち（長時間） |
| F-17 外部カメラ | LiveStream `Receive/` → `Feed/ExternalCamera`・`Feed/EncodedFeed` → `ToolboxDecoders`・`NetworkAddresses` | `ReceiverTests`（ffmpeg から受ける・合言葉・壊れた入力）・`PlayoutTests`・`EncodedFeedTests` | 実機待ち（市販のカメラ・ローカルネットワークの許可） |
| F-20 画面の配信 | `Screen/ScreenSender`・`ScreenReceiver`・`ScreenLink`、裏での受け渡しは `Engine/VideoPipeline` → `LiveMediaBroadcast`・`ios/Broadcast` | `ScreenSenderTests`・`ScreenLinkTests`（送信から受信までを本物の回線で通す）・`VideoPipelineTests`・`EngineTests`・`ReceiverTests` | 実機待ち（拡張のメモリの上限・端末内の回線・向き・端末の音）。ほかのアプリの上ではカメラの小窓を重ねられない |
| F-21 字幕 | `Captions/` → `OnDeviceSpeech` | `CaptionsTests` | 実機待ち（認識の正しさ・熱） |
| F-22 動画・再生リスト・オープニング | `Playlist/PlaylistPlayer` → `AssetMediaReader` | `PlaylistTests` | 実機待ち（形式ごとの再生） |
| F-25 動き | `Overlay/Motion`・`Overlay/TextPlan` → `CoreTextPainter` | `OverlayTests`・`TextPlanTests` | 実機待ち（字の見た目） |
| F-27 画質の拡張 | `Engine/VideoPipeline`（1440p・60コマ・HEVC・キーフレームの間隔。使えなければ戻す） → `ToolboxEncoders` | `VideoPipelineTests`・`DeliveryTests` | 実機待ち（機種ごとの上限） |
| F-28 カメラの手動設定・カメラのオフ | `Engine/CameraPlan` → `CaptureCameras` | `CameraPlanTests`・`VideoPipelineTests` | 実機待ち |
| F-30 遅延 | LiveStream `DelayLine`・`RtmpStreamPublisher` | `DelayLineTests`・`ReconnectTests` | 実機待ち（1440p で60秒溜めたときのメモリ） |
| 裏に回ったとき | `Engine/StandbyLoop`・`Engine/VideoPipeline` | `VideoPipelineTests`・`EngineTests` | 実機待ち（音が続くこと・電話） |

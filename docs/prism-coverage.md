# PRISM Live の63機能と、いまの対応

公開版までに対応すると決めた63機能（オーナー 2026-12-30）を、1件ずつ Android のコードでたどった結果。
2026-12-30 の状態。機能を足したら、同じ変更でその行を直す。

**ある 56・一部 7・無い 0（計63）。** iPhone は、画面とアプリ本体（`ios/App`）を書いたが、Mac が無く未コンパイル。「iPhone」の列は、作れるかどうか（実装の場所と確かめた段は `traceability.md` の iPhone の節）。

- **ある** — 画面から使えて、本物の処理につながっている。端末や本物の YouTube で動いたという意味ではない（確かめた段は `traceability.md`）
- **一部** — 使えるが、PRISM にある働きの一部が無い
- **無い** — 画面から使えない。型だけ先に置いたものも、ここに入れる

置き場所の書き方は `traceability.md` と同じ。担当の「—」は、足すものが無い。F-xx は `spec.md` 3章の番号。

## プラットフォームの制約で、PRISM と同じにはできないもの

| 機能 | できないこと | 代わり |
|---|---|---|
| PF-008 バックグラウンド配信（iPhone） | 裏に回ると、カメラの映像を送れない [A1] | 待機の絵と音声で配信を続け、戻ったら映像も戻す |
| PF-067 他アプリの上に浮く操作部品（iPhone） | 浮く部品を出す公式の口が無い | ロック画面の表示 [A11] |
| PF-067 通話中のマイク（iPhone） | 通話中は、マイクが使えなくなる [A12] | 通話が終わったら自動で戻す |
| PF-066 画面配信でのカメラの小窓（iPhone） | ほかのアプリを映しているあいだは、カメラが使えず小窓を重ねられない [A1] | 本アプリを開いているあいだは重ねる。裏では画面と音声だけを送る |
| PF-066・067 端末の音（Android） | 相手のアプリが許していない音は取り込めない [N1] | マイクの音で配信を続ける |
| PF-057 USB の外部カメラ（iPhone） | iPad だけ [A6] | RTMP で受ける |

## 仕様で、作らないと決まっているもの

| 機能 | 作らないもの | 決まり |
|---|---|---|
| PF-042 | 輪郭の変形 | 仕様3章。特許の確認まで |
| PF-078 | YouTube 以外への配信 | OW-002 |

## オーナーの確認が要るもの

いまの仕様・権利・審査と食い違うので、作る前に決めてもらう。決まるまで、担当は手を付けない。ほかの働きは先に作る。

| 機能 | PRISM にあるもの | 食い違うこと | 案 |
|---|---|---|---|
| PF-002 | 360p | 仕様4章の下限は 480p | 足さない |
| PF-029 | ウィジェット4枚目 | いまの上限は3枚（熱のため） | A56 の測定で余裕があれば4枚にする |
| PF-042 | 目・頬・唇の加工 | 顔の検出が要り、熱が増える。特許も未確認 | 特許の確認と A56 の測定のあとに決める |
| PF-060 | 内蔵の曲 | 配信で使ってよい曲の用意が要る | 権利のはっきりした曲が用意できてから足す |
| PF-067 | 通話中のマイク（Android） | 通話中に音を取れるのは、利用補助（アクセシビリティ）のサービスだけ [N2]。ストアの審査に申告が要る | 作らない |

## 63件

| 番号 | 機能 | Android | 置き場所 | 残り | iPhone で作れるか | 担当 |
|---|---|---|---|---|---|---|
| PF-001 | スマホのカメラ配信 | ある | `ui/PrepareScreen`・`live/LiveController`・media `camera/` | — | 可能 | — |
| PF-002 | 解像度・コマ数の設定 | 一部 | `ui/SettingsScreen`（480p〜1440p・30と60コマ。端末が始められる組だけ出す）→ media `EngineCapabilities.videoModes` | 360p は確認待ち（下の表） | 可能 | 確認待ち |
| PF-003 | ビットレートの自動調整 | ある | core `DefaultQualityController`・`DefaultPersonalizer`、上限は `ui/SettingsScreen` | — | 可能 | — |
| PF-004 | キーフレーム間隔の設定 | ある | `ui/SettingsScreen`（1・2・3秒。既定は2秒）→ media `encode/VideoEncoder` | — | 可能 | — |
| PF-005 | HEVC（H.265）配信 | ある | `ui/SettingsScreen`（使える端末だけ。既定は H.264）→ media `encode/`。始められなければ H.264・30コマ・1080p に下げる | — | 可能 | — |
| PF-006 | 配信の状態表示 | ある | `ui/LiveScreen`・`ui/Panels` | — | 可能 | — |
| PF-007 | 発熱保護モード | ある | core `ThermalGovernor`（警告ではなく自動で下げる） | — | 可能 | — |
| PF-008 | バックグラウンド配信 | ある | `live/LiveService`（前面サービス） | —（他アプリの上に浮く操作部品は PF-067） | **不可（映像）**。裏ではカメラが使えない [A1]。複数の画面でのカメラの使用は、対応する iPad・通話アプリなどに限られる [A2]。裏に回ったら待機の絵と音声だけを続ける | — |
| PF-009 | 再接続と配信エラーの詳細表示 | ある | stream `RtmpStreamPublisher`、`ui/LiveScreen` | — | 可能 | — |
| PF-010 | 終了の取り消しの猶予 | ある | `ui/LiveScreen`（終える前に確かめる板） | 押したあとの猶予は付けない。確かめる板で足りる | 可能 | — |
| PF-011 | 縦・横の配信 | ある | `ui/PrepareScreen` | — | 可能 | — |
| PF-012 | 全画面／全体表示の切替 | ある | `ui/CameraPanel`（全体・画面いっぱい）→ `ui/Stage`。配信に出る範囲は変わらない | — | 可能 | — |
| PF-013 | YouTubeへのログインと枠の自動作成 | ある | `auth/GoogleAuthSession`・core `YouTubeLiveApi`（OAuth クライアントの登録が要る） | —（登録者50人未満は API で枠を作れない。配信キーで配信する） | 可能 | — |
| PF-014 | 予約配信の選択と作成 | ある | `ui/BroadcastSetupScreen`（予約の作成・一覧・開始・取り消し） | — | 可能 | — |
| PF-015 | 配信前にリンクを共有 | ある | `ui/BroadcastSetupScreen`（予約の URL を送る） | — | 可能 | — |
| PF-016 | 配信中のリンク共有・題の編集 | ある | `ui/Panels` | — | 可能 | — |
| PF-017 | 直前の題の再利用 | ある | `store/AppSettings`・`ui/BroadcastSetupScreen`（題・説明・公開範囲・カテゴリ・サムネイル・遅延・DVR を引き継ぐ） | — | 可能 | — |
| PF-018 | 続きから配信 | ある | `ui/PrepareScreen`・`ui/Panels`（続きから）→ `live/LiveController` | — | 可能 | — |
| PF-019 | 追加の遅延 | ある | `ui/SettingsScreen`（30・60秒）→ `live/StreamDelay` → stream `DelayedPublisher` | — | 可能 | — |
| PF-020 | 広告収益化の操作 | ある | `ui/StudioPanels`（「ほか」→「広告」。いま入れる・自動の間隔。収益化しているチャンネルだけ）[YT広告] | — | 可能 | — |
| PF-021 | ブランドアカウントの利用 | ある | `ui/Panels`（チャンネルの名前と切替）・`auth/GoogleAuthSession` | 同意の画面でブランドアカウントを選べるかは要実機 | 可能 | — |
| PF-022 | コメント投稿者のブロック | ある | `ui/CommentsScreen`・`ui/StudioPanels`・`live/Moderation`（追放・決めた長さの制限・管理者の任命。チャンネル側のブロックは Studio を開く） | — | 可能 | — |
| PF-023 | YouTube Giftsの通知 | ある | `ui/CommentsScreen`・`ui/StudioPanels`（絵・名前・まとめ買いの数） | — | 可能 | — |
| PF-024 | 配信者用のコメント一覧 | ある | `ui/LiveScreen`・`ui/CommentsScreen`（端末が直接読む。視聴者数と高評価の数も） | — | 可能 | — |
| PF-025 | チャットウィジェット | ある | `ui/SceneEditorScreen`（流れるコメント）→ media `overlay/` | — | 可能 | — |
| PF-026 | コメントの画面固定 | ある | `ui/CommentsScreen` → `Layer.PinnedComment` | — | 可能 | — |
| PF-027 | コメントの自動消去 | ある | `ui/LayerSections`（固定・重ねたコメントを消すまでの長さ）→ media `overlay/OverlayPlanner` | — | 可能 | — |
| PF-028 | スーパーチャットの表示 | ある | `live/AlertQueue`・media `overlay/`、`ui/CommentsScreen` | — | 可能 | — |
| PF-029 | ブラウザウィジェット | ある | media `overlay/WebWidget`（3枚・毎秒15回・https だけ。音は入らない） | 4枚目は確認待ち | 可能（`WKWebView` の画を取り出す [A3]。更新の重さは要実機） | — |
| PF-030 | 画像の貼付 | ある | `ui/SceneEditorScreen`・`store/AssetStore` → media `overlay/`（GIF・WebP は動いたまま） | — | 可能 | — |
| PF-031 | テキスト | ある | `ui/SceneEditorScreen`（文字・時計・ふち・背景）・`ui/LayerSections`（流す・明滅・揺らす）→ media `overlay/Motion` | — | 可能 | — |
| PF-032 | 動画の貼付と再生リスト | ある | `ui/LayerSections`（20件まで順に・くり返し）→ media `playlist/` | — | 可能 | — |
| PF-033 | QRコード | ある | `ui/LayerSections` → core `qr/QrCode` → media `overlay/ArtworkPainter` | — | 可能 | — |
| PF-036 | お絵描き | ある | `ui/Drawing`（配信中と場面の編集の両方）→ media `overlay/ArtworkPainter` | — | 可能 | — |
| PF-037 | 位置の固定 | ある | `ui/SceneEditorScreen` | — | 可能 | — |
| PF-038 | 素材の保存と並べ替え | 一部 | `ui/LibraryScreen` → `store/AssetStore`。使っている素材は、確かめてから場面からも外す。並べ替えられるのは、流す側（`ui/LayerSections`・`ui/SoundPanel`）と場面の重なり順 | 一覧そのものは新しい順だけで、並べ替えられない（F-36 の受入条件には無い） | 可能 | — |
| PF-039 | オープニング | ある | `ui/ScenesScreen`（場面と長さを選ぶ）→ `live/LiveController` | — | 可能 | — |
| PF-042 | 美肌 | 一部 | media `gl/BeautyPlan`（肌） | 輪郭は作らない（仕様3章）。目・頬・唇は確認待ち | 可能（同じ範囲） | 確認待ち |
| PF-043 | 色のフィルタ | ある | media `EffectPresets`・`gl/Compositor` | — | 可能 | — |
| PF-046 | 感情の効果 | ある | `ui/StagePanels`（8種）→ media `overlay/Motion` | — | 可能 | — |
| PF-049 | 前後カメラの切替 | ある | `ui/LiveScreen`・media `camera/` | — | 可能 | — |
| PF-050 | 前後カメラの同時表示 | ある | media `engine/FrontInset`（同時に使えない端末では写真の小窓） | — | 可能（対応機種だけ [A4]） | — |
| PF-051 | ズーム・望遠・広角 | ある | `ui/LiveScreen`（ズーム） | — | 可能 | — |
| PF-052 | 手ぶれ補正と画角の自動調整 | ある | `ui/CameraPanel`（入切。強さは選べない） | — | 可能 | — |
| PF-053 | フォーカスの固定 | ある | `ui/Stage`（映像を押す）→ media `camera/CameraFrameSource` | — | 可能 | — |
| PF-054 | 手動の撮影設定 | ある | `ui/CameraPanel`（明るさ・ISO・シャッター速度・色合い。1回で自動に戻す）→ media `camera/` | — | 可能 | — |
| PF-055 | 前面カメラの左右反転 | ある | `ui/CameraPanel`（前のカメラの左右反転）→ media `gl/` | — | 可能 | — |
| PF-056 | ライト | ある | `ui/CameraPanel` | — | 可能 | — |
| PF-057 | 外部カメラの接続 | ある | stream `receive/`・media `input/feed/`・app `input/ExternalCamera`・`ui/InputScreens` | — | 可能（RTMP の受信 [A5]）。USB の外部カメラは iPad だけ [A6] | — |
| PF-058 | マイクのオフ・カメラのオフ | ある | `ui/LiveScreen`（消音）・`ui/Panels`（カメラを隠す）・`ui/CameraPanel`（代わりの絵）→ `live/StageScene` | — | 可能 | — |
| PF-059 | 外部マイク | ある | `ui/SoundPanel`（有線・USB・Bluetooth。抜けたら端末のマイク）→ media `audio/AudioRecordMic` | — | 可能 | — |
| PF-060 | BGM | 一部 | `ui/SoundPanel`（端末の曲を50曲まで並べる）→ media `audio/Players` | 内蔵の曲は確認待ち | 可能。ただし保護された曲は使えない [A7] | 確認待ち |
| PF-061 | 音量ミキサー | ある | `ui/SoundPanel`（マイク・BGM・通知・動画・外の音を別々に）→ media `audio/Mixing` | — | 可能 | — |
| PF-062 | 雑音の抑制 | ある | `ui/SoundPanel` → media `audio/NoiseReducer` | — | 可能 [A8]（PRISM は iPhone で提供していない） | — |
| PF-064 | 配信の自動保存 | ある | media `record/` | — | 可能 | — |
| PF-066 | スマホの画面配信 | ある | media `input/screen/`・app `input/ScreenShare`・`ui/InputScreens` | — | 可能（配信用の拡張 [A9]） | — |
| PF-067 | 画面配信の補助 | 一部 | 端末の音 [N1] は media `ScreenFeed`、待機の画面は app `input/ScreenShare`、浮く操作部品は app `input/FloatingControls` | 通話中のマイクは確認待ち | 端末の音・待機の画面は可能 [A10]。他アプリの上に浮く部品は公式の口が無い（ロック画面の表示 [A11] で代える）。通話中のマイクは不可 [A12] | — |
| PF-071 | 配信の分析レポート | 一部 | `ui/RecapScreen`・`ui/InsightsSection`（視聴者数の移り変わり・盛り上がった時刻・投げ銭の通貨ごとの合計・高評価・時間・途切れ・画質・熱） | 文字起こしと AI の要約は F-18 と一緒に決める | 可能 | — |
| PF-072 | 配信中の自動字幕 | ある | app `input/Captions`・`input/AndroidSpeech` [N3]・media `MicTap` | — | 可能（端末内の認識 [A13]。iOS 26 からは新しい口 [A14]） | — |
| PF-075 | リモコン | ある | core `companion/`（つなぎ方は `companion-protocol.md`）・app `input/CompanionDesk`・`CompanionRemote`・`ui/CompanionScreens` | — | 可能 | — |
| PF-078 | RTMPの手入力 | 一部 | `ui/Panels`（配信キー）→ `store/StreamKeyStore` | 任意の送り先は作らない（OW-002。YouTube 専用） | 可能（同じ範囲） | 対象外 |
| PF-079 | アカウントと履歴 | ある | `ui/Panels`（切替）・`ui/RecapScreen`（この端末の30件と、チャンネルの過去の配信） | アプリ独自の会員登録は作らない | 可能 | — |
| PF-080 | 更新のお知らせ | ある | `remote/RemoteConfigRepository`（配る URL が未定） | — | 可能 | — |

## 出所

PRISM の機能の説明は、公式ガイド（https://guide.prismlive.com/mobile/overview ）による。

| 印 | 公式文書 | 書かれていること |
|---|---|---|
| YT画質 | https://support.google.com/youtube/answer/2853702 | キーフレーム間隔は2秒を推奨、4秒を超えない |
| YT広告 | https://developers.google.com/youtube/v3/live/revision_history | 広告の挿入（`insertCuepoint`）と収益化の設定（`monetizationDetails`） |
| A1 | https://developer.apple.com/documentation/avfoundation/avcapturesession/interruptionreason/videodevicenotavailableinbackground | 「Camera usage is prohibited while in the background.」 |
| A2 | https://developer.apple.com/documentation/avfoundation/avcapturesession/ismultitaskingcameraaccesssupported | 複数の画面でカメラを使える条件 |
| A3 | https://developer.apple.com/documentation/webkit/wkwebview/takesnapshot(with:completionhandler:) | Web の画を画像で取り出す |
| A4 | https://developer.apple.com/documentation/avfoundation/avcapturemulticamsession | 複数のカメラを同時に使う |
| A5 | https://developer.apple.com/documentation/network/nwlistener | 端末で接続を待ち受ける |
| A6 | https://developer.apple.com/documentation/avfoundation/avcapturedevice/devicetype-swift.struct/external | 「On iPad, external devices are those that conform to the UVC」 |
| A7 | https://developer.apple.com/documentation/mediaplayer/mpmediaitem/hasprotectedasset | 曲に保護が付いているかの印 |
| A8 | https://developer.apple.com/documentation/avfaudio/avaudioionode/setvoiceprocessingenabled(_:) | マイクの音声処理 |
| A9 | https://developer.apple.com/documentation/replaykit/rpbroadcastsamplehandler | 端末の画面と音を受け取って配信する拡張 |
| A10 | https://developer.apple.com/documentation/replaykit/rpsamplebuffertype/audioapp | 「The sample audio that originates from the app」 |
| A11 | https://developer.apple.com/documentation/activitykit | ロック画面とダイナミックアイランドの表示 |
| A12 | https://developer.apple.com/documentation/avfoundation/avcapturesession/interruptionreason/audiodeviceinusebyanotherclient | 電話やアラームのあいだ、マイクは使えなくなる |
| A13 | https://developer.apple.com/documentation/speech/sfspeechrecognitionrequest/requiresondevicerecognition | 音声をネットワークに送らずに認識する |
| A14 | https://developer.apple.com/documentation/speech/speechanalyzer | iOS 26 からの音声認識 |
| N1 | https://developer.android.com/media/platform/av-capture | 端末の音の取り込み。相手のアプリが許しているものだけ |
| N2 | https://developer.android.com/media/platform/sharing-audio-input | マイクの取り合いの決まり |
| N3 | https://developer.android.com/reference/android/speech/SpeechRecognizer | 端末内の音声認識（Android 12 から） |

# PRISM Live の63機能と、いまの対応

公開版までに対応すると決めた63機能（オーナー 2026-12-30）を、1件ずつ Android のコードでたどった結果。
2026-12-30、担当を分ける前の状態。機能を足したら、同じ変更でその行を直す。

**ある 29・一部 19・無い 15（計63）。** iPhone は、画面とアプリ本体（`ios/App`）を書いたが、Mac が無く未コンパイル。「iPhone」の列は、作れるかどうか（実装の場所と確かめた段は `traceability.md` の iPhone の節）。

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
| PF-002 | 解像度・コマ数の設定 | 一部 | `ui/SettingsScreen`（480p・720p・1080p、30・60コマ） | 1440p の符号化と選択肢、60コマを機種の能力で出し分ける。360p は確認待ち（下の表） | 可能 | media F-27 |
| PF-003 | ビットレートの自動調整 | ある | core `DefaultQualityController`・`DefaultPersonalizer`、上限は `ui/SettingsScreen` | — | 可能 | — |
| PF-004 | キーフレーム間隔の設定 | 一部 | media `encode/`（2秒に固定。YouTube の推奨と同じ [YT画質]） | 1秒・2秒・3秒の選択（既定は2秒） | 可能 | media F-27 |
| PF-005 | HEVC（H.265）配信 | 一部 | stream の送信は HEVC に対応。media `encode/` が H.264 だけ | HEVC の符号化と選択。使えなければ H.264 に戻す | 可能 | media F-27 |
| PF-006 | 配信の状態表示 | ある | `ui/LiveScreen`・`ui/Panels` | — | 可能 | — |
| PF-007 | 発熱保護モード | ある | core `ThermalGovernor`（警告ではなく自動で下げる） | — | 可能 | — |
| PF-008 | バックグラウンド配信 | ある | `live/LiveService`（前面サービス） | 他アプリの上に浮く小窓は F-20 と一緒に作る | **不可（映像）**。裏ではカメラが使えない [A1]。複数の画面でのカメラの使用は、対応する iPad・通話アプリなどに限られる [A2]。裏に回ったら待機の絵と音声だけを続ける | — |
| PF-009 | 再接続と配信エラーの詳細表示 | ある | stream `RtmpStreamPublisher`、`ui/LiveScreen` | — | 可能 | — |
| PF-010 | 終了の取り消しの猶予 | ある | `ui/LiveScreen`（終える前に確かめる板） | 押したあとの猶予は付けない。確かめる板で足りる | 可能 | — |
| PF-011 | 縦・横の配信 | ある | `ui/PrepareScreen` | — | 可能 | — |
| PF-012 | 全画面／全体表示の切替 | 無い | — | 配信に映る範囲を、端末の画面に「全体」「画面いっぱい」で見せる切替 | 可能 | media F-28 |
| PF-013 | YouTubeへのログインと枠の自動作成 | ある | `auth/GoogleAuthSession`・core `YouTubeLiveApi`（OAuth クライアントの登録が要る） | —（登録者50人未満は API で枠を作れない。配信キーで配信する） | 可能 | — |
| PF-014 | 予約配信の選択と作成 | 無い | core に予約の一覧と開始時刻の口だけ | 予約の作成・選択・開始 | 可能 | service F-31 |
| PF-015 | 配信前にリンクを共有 | 無い | — | 始める前に視聴 URL を共有する | 可能 | service F-31 |
| PF-016 | 配信中のリンク共有・題の編集 | ある | `ui/Panels` | — | 可能 | — |
| PF-017 | 直前の題の再利用 | 一部 | `store/AppSettings`（題と公開範囲を引き継ぐ） | 説明・カテゴリ・サムネイル・遅延・DVR の設定と引き継ぎ | 可能 | service F-31 |
| PF-018 | 続きから配信 | ある | `live/LiveController`（続きから） | — | 可能 | — |
| PF-019 | 追加の遅延 | 無い | — | 送る側で30秒・60秒遅らせる | 可能 | media F-30 |
| PF-020 | 広告収益化の操作 | 無い | — | 配信中の広告の挿入と自動の間隔（収益化しているチャンネルだけ）[YT広告] | 可能 | service F-32 |
| PF-021 | ブランドアカウントの利用 | 一部 | Google の同意の画面でチャンネルを選ぶ | 選んだチャンネルの名前を出し、切り替えられるようにする（要実機） | 可能 | service F-34 |
| PF-022 | コメント投稿者のブロック | ある | `ui/CommentsScreen`・`live/Moderation` | 管理者の任命と、チャンネル側のブロックは Studio を開く（追放と時間制限は済み） | 可能 | service F-33 |
| PF-023 | YouTube Giftsの通知 | 一部 | `ui/CommentsScreen`（字で一覧に出る） | ギフトの絵・まとめ買いの数、通知の見せ方 | 可能 | service F-33 |
| PF-024 | 配信者用のコメント一覧 | ある | `ui/LiveScreen`・`ui/CommentsScreen`（端末が直接読む） | 高評価の数 | 可能 | service F-34 |
| PF-025 | チャットウィジェット | 無い | 型 `Layer.Comments` だけ | 流れるコメントを配信に重ねる | 可能 | media F-26 |
| PF-026 | コメントの画面固定 | ある | `ui/CommentsScreen` → `Layer.PinnedComment` | — | 可能 | — |
| PF-027 | コメントの自動消去 | 無い | 型 `hideAfterMs` だけ | 固定・重ねたコメントを、決めた長さで消す | 可能 | media F-26 |
| PF-028 | スーパーチャットの表示 | ある | `live/AlertQueue`・media `overlay/`、`ui/CommentsScreen` | — | 可能 | — |
| PF-029 | ブラウザウィジェット | ある | media `overlay/WebWidget`（3枚・毎秒15回・https だけ。音は入らない） | 4枚目は確認待ち | 可能（`WKWebView` の画を取り出す [A3]。更新の重さは要実機） | — |
| PF-030 | 画像の貼付 | ある | `ui/SceneEditorScreen`・`store/AssetStore`（GIF は止まった絵） | GIF・WebP の動き | 可能 | media F-25 |
| PF-031 | テキスト | 一部 | `ui/SceneEditorScreen`（文字・時計・ふち・背景） | 流れる・明滅・揺れる文字と、置ける型 | 可能 | media F-25 |
| PF-032 | 動画の貼付と再生リスト | 無い | 型 `Layer.Playlist` だけ | 動画・画像・曲の復号と順送り | 可能 | media F-22 |
| PF-033 | QRコード | 無い | 型 `Layer.Qr` だけ | QR の生成と編集 | 可能 | media F-24 |
| PF-036 | お絵描き | 無い | 型 `Layer.Drawing` だけ | 描く画面・消す・1つ戻す | 可能 | media F-23 |
| PF-037 | 位置の固定 | ある | `ui/SceneEditorScreen` | — | 可能 | — |
| PF-038 | 素材の保存と並べ替え | 一部 | `scene/SceneRepository`（場面に置いた物の位置と大きさを覚える） | 取り込んだ素材の一覧と使い回し。いまは、どの場面にも無い素材は起動のときに消える | 可能 | media F-36 |
| PF-039 | オープニング | 無い | 型 `SceneCollection.opening` だけ | 始めに流して、自動で本編へ移る | 可能 | media F-22 |
| PF-042 | 美肌 | 一部 | media `gl/BeautyPlan`（肌） | 輪郭は作らない（仕様3章）。目・頬・唇は確認待ち | 可能（同じ範囲） | 確認待ち |
| PF-043 | 色のフィルタ | ある | media `EffectPresets`・`gl/Compositor` | — | 可能 | — |
| PF-046 | 感情の効果 | 無い | 型 `Reaction` だけ | 8種の演出を1回押して出す | 可能 | media F-25 |
| PF-049 | 前後カメラの切替 | ある | `ui/LiveScreen`・media `camera/` | — | 可能 | — |
| PF-050 | 前後カメラの同時表示 | ある | media `camera/CameraCatalog`（対応機種だけ） | — | 可能（対応機種だけ [A4]） | — |
| PF-051 | ズーム・望遠・広角 | ある | `ui/LiveScreen`（ズーム） | — | 可能 | — |
| PF-052 | 手ぶれ補正と画角の自動調整 | ある | `ui/Panels`（入切。強さは選べない） | — | 可能 | — |
| PF-053 | フォーカスの固定 | 無い | — | 押した所に合わせて固定する | 可能 | media F-28 |
| PF-054 | 手動の撮影設定 | 一部 | `ui/Panels`（明るさの補正だけ） | ピント・ISO・ホワイトバランス・シャッター速度 | 可能 | media F-28 |
| PF-055 | 前面カメラの左右反転 | 無い | 型 `mirrored` と描く処理だけ | 前のカメラの左右反転の入切 | 可能 | media F-28 |
| PF-056 | ライト | ある | `ui/LiveScreen` | — | 可能 | — |
| PF-057 | 外部カメラの接続 | ある | stream `receive/`・media `input/feed/`・app `input/ExternalCamera`・`ui/InputScreens` | — | 可能（RTMP の受信 [A5]）。USB の外部カメラは iPad だけ [A6] | input F-17 |
| PF-058 | マイクのオフ・カメラのオフ | 一部 | `ui/LiveScreen`（消音） | カメラのオフと待機の絵 | 可能 | media F-28 |
| PF-059 | 外部マイク | 一部 | OS が選んだマイクを使う | 使うマイクの選択（有線・USB・Bluetooth） | 可能 | media F-29 |
| PF-060 | BGM | 一部 | `ui/Panels`・media `audio/`（端末の曲1曲） | 端末の曲の並び。内蔵の曲は確認待ち | 可能。ただし保護された曲は使えない [A7] | media F-29 |
| PF-061 | 音量ミキサー | 一部 | `ui/Panels`（BGM と通知の音量） | マイク・外部の音・動画を含む音量の一覧 | 可能 | media F-29 |
| PF-062 | 雑音の抑制 | 無い | — | 雑音を減らす入切 | 可能 [A8]（PRISM は iPhone で提供していない） | media F-29 |
| PF-064 | 配信の自動保存 | ある | media `record/` | — | 可能 | — |
| PF-066 | スマホの画面配信 | ある | media `input/screen/`・app `input/ScreenShare`・`ui/InputScreens` | — | 可能（配信用の拡張 [A9]） | input F-20 |
| PF-067 | 画面配信の補助 | 一部 | 端末の音 [N1] は media `ScreenFeed`、待機の画面は app `input/ScreenShare`、浮く操作部品は app `input/FloatingControls` | 通話中のマイクは確認待ち | 端末の音・待機の画面は可能 [A10]。他アプリの上に浮く部品は公式の口が無い（ロック画面の表示 [A11] で代える）。通話中のマイクは不可 [A12] | input F-20 |
| PF-071 | 配信の分析レポート | 一部 | `ui/RecapScreen`（時間・途切れ・最大視聴・コメント数・画質・熱） | 投げ銭の合計・視聴者数の推移・盛り上がった時刻。文字起こしと AI の要約は F-18 と一緒に決める | 可能 | service F-34 |
| PF-072 | 配信中の自動字幕 | ある | app `input/Captions`・`input/AndroidSpeech` [N3]・media `MicTap` | — | 可能（端末内の認識 [A13]。iOS 26 からは新しい口 [A14]） | input F-21 |
| PF-075 | リモコン | 一部 | core `companion/`（つなぎ方は `companion-protocol.md`）・app `input/CompanionDesk`・`CompanionRemote`・`ui/CompanionScreens` | カメラを止める・感情の効果は、受けるだけ（F-28・F-25 ができたらつなぐ） | 可能 | input F-19 |
| PF-078 | RTMPの手入力 | 一部 | `ui/PrepareScreen`（配信キー） | 任意の送り先は作らない（OW-002。YouTube 専用） | 可能（同じ範囲） | 対象外 |
| PF-079 | アカウントと履歴 | 一部 | `auth/GoogleAuthSession`・`ui/RecapScreen`（直近30件） | アカウントの切替・履歴の一覧。アプリ独自の会員登録は作らない | 可能 | service F-34 |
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

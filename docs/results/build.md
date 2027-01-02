# Android の APK の大きさと権限

2026-12-30 に、版 0.2.0（2）で作ったもの。作り直して比べるときは `tools/release-check.sh` を使う（CI でも毎回走る）。

## 大きさ

| 版 | 大きさ | 作り方 |
|---|---|---|
| 出荷用（release） | 19,673,733 バイト（約 19.7 MB） | 増えた分は、顔の検出の部品（CPU 2種類）・モデル・飾りの絵。R8 とリソースの削減あり。**デバッグ用の鍵で署名**（ストアには出せない。端末で確かめるため） |
| 開発用（debug） | 72,221,268 バイト（約 72.2 MB） | 削減なし |

2026-12-31 の結合後（ログインの設定を渡さない版）は、出荷用 19,902,424 バイト、開発用 71,371,723 バイト。

場所は `android/app/build/outputs/apk/` の `release/app-release.apk` と `debug/app-debug.apk`。
Google ログイン（`livecaster.googleSignIn`）と API キー（`livecaster.youtubeApiKey`）を渡して作ったので、**ログインと、公開の配信のコメントが入っている**。渡さない版は、配信キーで配信する版になる。
顔のモデル2つは圧縮されずに入り、R8 のあとも、端末の部品（JNI）が名前で探す `org.tensorflow.lite.*` は元の名前のまま残っている（対応表で確認）。

## 出荷用に入っていないもの（検査で確かめたこと）

- 仮の部品・擬似 YouTube・E2E の相手・試験の部品（JUnit など）
- カメラの代わりの絵と音（`SyntheticInputs`。`media` にあるが、アプリが使わないので R8 が消す）
- 暗号化していない http の許可（開発用の版だけが、E2E の相手の 10.0.2.2 と 127.0.0.1 に許す）
- `debuggable`

## 権限（出荷用）

| 権限 | 使うところ |
|---|---|
| `CAMERA`・`RECORD_AUDIO` | 配信の映像と音 |
| `INTERNET`・`ACCESS_NETWORK_STATE` | 送信・YouTube の API、回線の切り替わりで早くつなぎ直す |
| `FOREGROUND_SERVICE`・`FOREGROUND_SERVICE_CAMERA`・`FOREGROUND_SERVICE_MICROPHONE` | 画面を消しても・別のアプリを開いても配信を続ける |
| `FOREGROUND_SERVICE_MEDIA_PROJECTION` | 画面の配信（F-20）。利用者が画面を選んだときだけ使う |
| `SYSTEM_ALERT_WINDOW` | 画面の配信中に、ほかのアプリの上に出す操作ボタンと、選んだときのコメント。利用者が端末の設定で許したときだけ |
| `ACCESS_LOCAL_NETWORK` | 外部カメラ（F-17）とリモコン（F-19）。Android 17 から、使うときに尋ねる |
| `POST_NOTIFICATIONS` | 配信中の通知 |
| `WAKE_LOCK` | 画面を消しているあいだも送り続ける |
| `RECEIVE_BOOT_COMPLETED` | 期限の過ぎた記録を消す1日1回の予定を、端末を起動し直したあとも続ける |
| `MODIFY_AUDIO_SETTINGS` | 選んだ Bluetooth のマイクにつなぐ（F-29）。許可の画面は出ない |
| `app.livecaster.DYNAMIC_RECEIVER_NOT_EXPORTED_PERMISSION` | AndroidX が自動で足す、アプリの中だけの権限。利用者には出ない |

位置情報・連絡先・写真やファイル全体の読み取りは求めない。

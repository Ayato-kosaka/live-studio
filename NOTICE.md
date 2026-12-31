# 使っている部品

使えるのは Apache-2.0・MIT・BSD（仕様8章）。書体は SIL Open Font License 1.1。部品を足したら、同じ変更でここに足す。版の正本は `android/gradle/libs.versions.toml`。

## Android アプリに入るもの

| 部品 | 版 | ライセンス |
|---|---|---|
| Kotlin 標準ライブラリ | 2.5.0 | Apache-2.0 |
| kotlinx.coroutines | 1.11.0 | Apache-2.0 |
| kotlinx.serialization | 1.13.0 | Apache-2.0 |
| OkHttp | 5.5.1 | Apache-2.0 |
| Okio（OkHttp が連れてくる） | 3.18.1 | Apache-2.0 |
| AndroidX Core KTX | 1.20.0 | Apache-2.0 |
| AndroidX Activity Compose | 1.13.1 | Apache-2.0 |
| AndroidX Lifecycle | 2.11.1 | Apache-2.0 |
| Jetpack Compose（BOM） | 2026.12.00 | Apache-2.0 |
| AndroidX DataStore | 1.3.0 | Apache-2.0 |
| AndroidX Room（room3-runtime） | 3.0.3 | Apache-2.0 |
| AndroidX SQLite（Room が連れてくる sqlite・sqlite-async・sqlite-framework） | 2.7.1 | Apache-2.0 |
| Material Icons（使う絵の形だけを `AppIcons.kt` に写した） | 1.7.8 | Apache-2.0 |
| Google Play 開発者サービス（play-services-auth と、連れてくる base・basement・tasks・fido・auth-base・auth-api-phone） | 22.0.0 ほか | **Android Software Development Kit License**（例外。理由は `docs/decisions.md`） |
| LiteRT（顔の点を取る推論。litert・litert-api） | 2.5.0 | Apache-2.0 |
| MediaPipe BlazeFace（短い距離用）のモデル `face_detector.tflite` | `face_landmarker.task` float16 版の中身 | Apache-2.0 |
| MediaPipe Face Mesh V2 のモデル `face_landmarks_detector.tflite` | 同 | Apache-2.0 |
| MediaPipe の標準の顔（`canonical_face_model.obj`。点の網 `mesh.bin` の元） | 取得日 2026-12-30 | Apache-2.0 |

上の部品が連れてくるもの（AndroidX の各部品、JetBrains Annotations、JSpecify、Guava とその ListenableFuture）も Apache-2.0。塗り分けの地図・メイクの色・フィルター・飾りの絵は自作。

## 商標

「developed with YouTube」のロゴと、ログインのボタンの「G」は Google LLC の商標。使っている部品ではなく、YouTube API の[ブランドの決まり](https://developers.google.com/youtube/terms/branding-guidelines)と [Google のログインのボタンの決まり](https://developers.google.com/identity/branding-guidelines)に従って、公式の素材を、まわりの余白を切り詰めただけで使っている。このリポジトリのライセンスは、この2つには及ばない。

## iPhone アプリに入るもの

OS の部品のほかは、次だけ。版の正本は `tools/ios-parts.sh`。

| 部品 | 版 | ライセンス |
|---|---|---|
| LiteRT（顔の点を取る推論。google-ai-edge/LiteRT-Swift の `TensorFlowLiteC`。中に XNNPACK・pthreadpool・cpuinfo・FlatBuffers などを含む） | 2.5.0 | Apache-2.0。中に **MPL-2.0 の Eigen** を含む（例外。下の注） |
| MediaPipe のモデル2つと標準の顔 | Android と同じファイル | Apache-2.0 |
| M PLUS 1p（文字の書体。Medium・Bold・ExtraBold） | 配布の npm 版 0.4.2 | SIL Open Font License 1.1（全文は `ios/App/Resources/Licenses/` に入れ、アプリと一緒に配る） |
| Barlow Semi Condensed（数字の書体。SemiBold・Bold） | 同 0.4.1 | 同 |

線のアイコン（`AppIcon.swift`）・切り貼りの絵（`Resources/Art`）・アプリの印は自作。

Eigen は、LiteRT の実物の記号（`eigen_support.o` など）で入っていることを確かめた。変えずに使うだけなら、アプリのソースを出す義務は無く、Eigen の入手先を利用者に示すことが条件になる（https://gitlab.com/libeigen/eigen ）。**仕様8章の Apache-2.0・MIT・BSD から外れるので、公開の前に、使うことの承認が要る。**アプリの中の表示は、両 OS の「使っている部品」に、入手先と一緒に載せた。 Android の `libLiteRt.so` は記号が消してあり、同じものが入っているかは実物からは分からない。同じ版のソースから作られているので、同じ扱いにする。

## ビルドと試験だけに使い、アプリに入らないもの

| 部品 | 版 | ライセンス |
|---|---|---|
| Gradle（wrapper を同梱） | 9.9.4 | Apache-2.0 |
| Android Gradle Plugin | 9.5.3 | Apache-2.0 |
| KSP | 2.3.16 | Apache-2.0 |
| AndroidX Room（room3-compiler） | 3.0.3 | Apache-2.0 |
| Turbine | 1.2.1 | Apache-2.0 |
| AndroidX Test（runner・ext-junit・espresso） | 1.7.0・1.3.0・3.7.0 | Apache-2.0 |
| AndroidX Test（core・rules） | 1.7.0 | Apache-2.0 |
| Robolectric（映像・音・画面の試験） | 4.18.1 | MIT |
| Roborazzi（画面写真） | 1.85.0 | Apache-2.0 |
| Differ（Roborazzi が連れてくる） | 0.3.0 | Apache-2.0 |
| Bouncy Castle（Robolectric が連れてくる） | 1.86 | MIT と同じ文面（Bouncy Castle Licence） |
| ASM（Robolectric が連れてくる） | 9.11.1 | BSD-3-Clause |
| Tomcat Annotations API（Robolectric に要る型を、下の外した部品の代わりに出す） | 9.0.125 | Apache-2.0 |
| ZXing（core。作った QR を読み取って確かめる） | 3.5.4 | Apache-2.0 |
| LWJGL（core・egl・opengles） | 3.4.3 | BSD-3-Clause |
| XcodeGen（iPhone のプロジェクトを作る道具。CI で取り込み、リポジトリには入れない） | 2.49.1 | MIT |
| JUnit 4 | 4.13.2 | **EPL-1.0**（例外。理由は `docs/decisions.md`） |
| Hamcrest（JUnit 4 が連れてくる） | 1.3 | BSD-3-Clause |

Robolectric がこのほかに連れてくるもの（Guava・Conscrypt・AutoValue・SnakeYAML・sqlite4java など）は Apache-2.0。`javax.annotation-api`（CDDL・GPL）と `icu4j`（Unicode）は、試験でも使わないように外している。

## OS に入っているものを呼ぶだけのもの

アプリに入れず、コードも写していない。

| 部品 | ライセンス | 使うところ |
|---|---|---|
| SQLite（Android・iPhone に入っているもの） | パブリックドメイン | Android `data`・`ios/LiveStore`。端末の中のデータベース |

## 試験のときに OS のものを使うだけのもの

アプリにもリポジトリにも入れず、コードも写していない。

| 道具 | 版 | ライセンス | 使うところ |
|---|---|---|---|
| ffmpeg・ffprobe | 6.1 以上（OS の配布物） | LGPL-2.1 以上・GPL-2 以上（作り方による） | 送信の結合試験。素材を作り、RTMP を受け、届いたものを検査する |
| Mesa（EGL・GLES のソフトウェア描画） | OS の配布物 | MIT | 映像の試験。GPU の無い場所で本物のシェーダーを動かす |
| ai-edge-litert・NumPy（Python） | 2.5.0・2.6.0 | Apache-2.0・BSD-3-Clause | 試験用の顔の点の記録。アプリと同じモデルを PC で動かす |
| Blender（bpy）・MPFB | 5.3.1・2.0.18 | GPL-3.0 以上（呼ぶだけで配らない） | 試験に使う、実在しない人の CG を描く |
| glslang（glslangValidator） | OS の配布物 | BSD-3-Clause・Apache-2.0・MIT ほか（配布物の表示では、構文解析の生成ファイル1組が GPL-3。呼ぶだけで配らない） | 映像の試験。シェーダーの文法を検査する |

## 試験の絵の素材

`android/media/src/test/resources/face/` の CG に使ったもの。どれも CC0 で、アプリには入らない。

| 素材 | ライセンス |
|---|---|
| MakeHuman の人体・肌・目・歯・髪・服（MPFB の標準の素材） | CC0-1.0 |
| Poly Haven の HDRI `urban_street_01` | CC0-1.0 |

RTMP(S) の送信は公開された仕様から自分で書いていて、外の部品は使っていない。

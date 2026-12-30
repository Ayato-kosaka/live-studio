# 使っている部品

使えるのは Apache-2.0・MIT・BSD（仕様8章）。部品を足したら、同じ変更でここに足す。版の正本は `android/gradle/libs.versions.toml`。

## Android アプリに入るもの

| 部品 | 版 | ライセンス |
|---|---|---|
| Kotlin 標準ライブラリ | 2.5.0 | Apache-2.0 |
| kotlinx.coroutines | 1.11.0 | Apache-2.0 |
| kotlinx.serialization | 1.13.0 | Apache-2.0 |
| AndroidX Core KTX | 1.20.0 | Apache-2.0 |
| AndroidX Activity Compose | 1.13.1 | Apache-2.0 |
| AndroidX Lifecycle | 2.11.1 | Apache-2.0 |
| Jetpack Compose（BOM） | 2026.12.00 | Apache-2.0 |

上の部品が連れてくるもの（AndroidX の各部品、JetBrains Annotations、JSpecify、Guava ListenableFuture）も Apache-2.0。

## ビルドと試験だけに使い、アプリに入らないもの

| 部品 | 版 | ライセンス |
|---|---|---|
| Gradle（wrapper を同梱） | 9.9.4 | Apache-2.0 |
| Android Gradle Plugin | 9.5.3 | Apache-2.0 |
| Turbine | 1.2.1 | Apache-2.0 |
| AndroidX Test（runner・ext-junit・espresso） | 1.7.0・1.3.0・3.7.0 | Apache-2.0 |
| JUnit 4 | 4.13.2 | **EPL-1.0**（例外。理由は `docs/decisions.md`） |
| Hamcrest（JUnit 4 が連れてくる） | 1.3 | BSD-3-Clause |

## 試験から別のプログラムとして呼ぶだけのもの

アプリにもリポジトリにも入れず、コードも写していない。

| 道具 | 版 | ライセンス | 使うところ |
|---|---|---|---|
| ffmpeg・ffprobe | 6.1 以上（OS の配布物） | LGPL-2.1 以上・GPL-2 以上（作り方による） | 送信の結合試験。素材を作り、RTMP を受け、届いたものを検査する |

RTMP(S) の送信は公開された仕様から自分で書いていて、外の部品は使っていない。

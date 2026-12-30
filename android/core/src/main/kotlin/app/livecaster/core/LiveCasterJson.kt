package app.livecaster.core

import kotlinx.serialization.json.Json

/**
 * 保存・書き出し・試験データで使う JSON の決まり。iOS と同じ形にするための正本。
 *
 * - 種類の見分けは `"type"`。列挙は大文字の名前（例 `"NORMAL"`）
 * - 省略時の値も書き出す（読む側が既定値を持たなくてよいように）。null の欄は書かない（既定が null でない欄を持つ場面だけは書く。`SceneCodec`）
 * - 知らない欄は読み飛ばす（新しい版が足した欄で、古い版が落ちないように）
 */
val LiveCasterJson: Json = Json {
    classDiscriminator = "type"
    encodeDefaults = true
    explicitNulls = false
    ignoreUnknownKeys = true
}

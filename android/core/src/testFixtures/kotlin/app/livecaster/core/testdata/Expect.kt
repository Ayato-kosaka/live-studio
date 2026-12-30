package app.livecaster.core.testdata

import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.doubleOrNull
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonPrimitive

/**
 * 試験データの `expect` と実際の値を比べる。書き方は `testdata/README.md`。
 * iOS も同じ決まりで比べるので、ここを変えたら README と Swift も直す。
 */
object Expect {
    private val OPS = setOf("lt", "lte", "gt", "gte", "in")

    fun isOperator(expected: JsonElement): Boolean =
        expected is JsonObject && expected.isNotEmpty() && expected.keys.all { it in OPS }

    /** 合わないところの一覧。空なら合格。[expected] に書いていない欄は見ない。 */
    fun mismatches(expected: JsonElement, actual: JsonElement?, path: String = "$"): List<String> {
        val value = actual ?: JsonNull
        val wrong = listOf("$path: $expected のはずが $value")
        return when (expected) {
            is JsonObject -> when {
                isOperator(expected) -> expected.flatMap { (op, bound) -> compare(op, bound, value, path) }
                value !is JsonObject -> wrong
                else -> expected.flatMap { (key, e) -> mismatches(e, value[key], "$path.$key") }
            }
            is JsonArray -> when {
                value !is JsonArray || value.size != expected.size -> wrong
                else -> expected.flatMapIndexed { i, e -> mismatches(e, value[i], "$path[$i]") }
            }
            else -> if (same(expected, value)) emptyList() else wrong
        }
    }

    private fun compare(op: String, bound: JsonElement, value: JsonElement, path: String): List<String> {
        val ok = if (op == "in") {
            bound.jsonArray.any { same(it, value) }
        } else {
            val limit = requireNotNull(bound.jsonPrimitive.doubleOrNull) { "$path: $op には数を書く" }
            val number = (value as? JsonPrimitive)?.takeIf { !it.isString }?.doubleOrNull
            number != null && when (op) {
                "lt" -> number < limit
                "lte" -> number <= limit
                "gt" -> number > limit
                else -> number >= limit
            }
        }
        return if (ok) emptyList() else listOf("$path: $op $bound のはずが $value")
    }

    /** 1 と 1.0 を同じとみなす。文字の "1" とは区別する。 */
    private fun same(a: JsonElement, b: JsonElement): Boolean {
        if (a is JsonPrimitive && b is JsonPrimitive && !a.isString && !b.isString) {
            val x = a.doubleOrNull
            val y = b.doubleOrNull
            if (x != null && y != null) return x == y
        }
        return a == b
    }
}

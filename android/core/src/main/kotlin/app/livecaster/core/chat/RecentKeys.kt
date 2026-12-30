package app.livecaster.core.chat

/** 最近見た文字列を [capacity] 個まで覚える。また見たものは新しい方へ移すので、くり返し届くものは忘れない。 */
internal class RecentKeys(private val capacity: Int) {
    private val keys = object : LinkedHashMap<String, Unit>(16, 0.75f, true) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, Unit>): Boolean = size > capacity
    }

    /** 初めて見たなら true。 */
    fun add(key: String): Boolean = keys.put(key, Unit) == null

    operator fun contains(key: String): Boolean = keys.containsKey(key)

    fun clear() = keys.clear()
}

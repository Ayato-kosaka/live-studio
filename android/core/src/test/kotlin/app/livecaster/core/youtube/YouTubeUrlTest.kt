package app.livecaster.core.youtube

import org.junit.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull

class YouTubeUrlTest {
    @Test
    fun どの形のURLからでもIDを取り出す() {
        val id = "abcDEF_-123"
        for (url in listOf(
            id, " $id\n",
            "https://www.youtube.com/watch?v=$id",
            "https://m.youtube.com/watch?app=desktop&v=$id&t=10s",
            "youtube.com/live/$id?si=xyz",
            "https://youtu.be/$id?si=xyz",
            "https://www.youtube.com/shorts/$id",
            "https://www.youtube.com/embed/$id",
            "https://studio.youtube.com/video/$id/livestreaming",
        )) assertEquals(id, YouTubeUrl.videoId(url), url)
    }

    @Test
    fun 違うサイトや壊れた形は読まない() {
        for (url in listOf(
            "", "short", "https://example.com/watch?v=abcDEF_-123", "https://notyoutube.com/watch?v=abcDEF_-123",
            "https://www.youtube.com/watch?v=abc", "https://www.youtube.com/@someone", "https://studio.youtube.com/",
            "javascript://youtube.com/watch?v=abcDEF_-123", "https://www.youtube.com/watch?v=%zz", "http://[", "https://youtu.be",
        )) assertNull(YouTubeUrl.videoId(url), url)
    }
}

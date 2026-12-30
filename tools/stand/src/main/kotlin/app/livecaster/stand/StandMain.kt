package app.livecaster.stand

import java.io.File

/**
 * E2E の相手を、手で止めるまで動かす。
 *
 * `./gradlew :stand:run --args="--host 10.0.2.2 --control 18081 --youtube 18080 --rtmp 11935 --dir /tmp/stand"`
 */
object StandMain {
    @JvmStatic
    fun main(args: Array<String>) {
        val given = args.toList().chunked(2).associate { it[0].removePrefix("--") to it[1] }
        val stand = LiveStand(
            StandOptions(
                directory = File(given["dir"] ?: "build/stand"),
                host = given["host"] ?: "127.0.0.1",
                controlPort = given["control"]?.toInt() ?: 0,
                youtubePort = given["youtube"]?.toInt() ?: 0,
                rtmpPort = given["rtmp"]?.toInt() ?: 0,
            ),
        )
        Runtime.getRuntime().addShutdownHook(Thread(stand::close))
        stand.start()
        println("待っています: ${stand.controlUrl}")
        Thread.currentThread().join()
    }
}

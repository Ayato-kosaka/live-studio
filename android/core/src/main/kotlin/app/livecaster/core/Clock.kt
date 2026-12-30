package app.livecaster.core

/**
 * 時刻の口。判断のコードは時計を自分で読まず、ここから受け取る（試験で時刻を進めるため）。
 *
 * - [monotonicMs]: 端末の起動からの経過。戻らない。間隔・待ち時間・制御の判断は必ずこちら。
 *   Android では `SystemClock.elapsedRealtime()`（消灯中も進む方）。
 * - [epochMs]: 壁時計（1970年からのミリ秒）。割り当ての日付・記録の開始時刻だけに使う。利用者の操作や時刻合わせで飛ぶ。
 */
interface Clock {
    fun monotonicMs(): Long

    fun epochMs(): Long
}

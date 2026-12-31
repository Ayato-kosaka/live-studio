package app.livecaster.data.db

import androidx.room3.Dao
import androidx.room3.Database
import androidx.room3.Insert
import androidx.room3.OnConflictStrategy
import androidx.room3.Query
import androidx.room3.RoomDatabase
import androidx.room3.Upsert

@Database(
    entities = [
        ChannelRow::class, BroadcastRow::class, SessionRow::class, MinuteRow::class,
        EventRow::class, RecordingRow::class, ReactionRow::class, SupportRow::class,
    ],
    version = HistoryDatabase.VERSION,
)
internal abstract class HistoryDatabase : RoomDatabase() {
    abstract fun dao(): HistoryDao

    companion object {
        const val VERSION = 1
    }
}

/** 何をいつ書くかは [app.livecaster.data.HistoryStore] が決める。ここは1文ずつの読み書きだけ。 */
@Dao
internal interface HistoryDao {
    // ---- 配信

    @Insert(onConflict = OnConflictStrategy.IGNORE)
    suspend fun add(session: SessionRow): Long

    @Upsert
    suspend fun put(session: SessionRow)

    @Query("SELECT * FROM live_session WHERE session_id = :id")
    suspend fun session(id: String): SessionRow?

    @Query("SELECT * FROM live_session WHERE state <> 'LIVE' ORDER BY started_at_ms DESC, session_id")
    suspend fun finished(): List<SessionRow>

    @Query("SELECT * FROM live_session WHERE state = 'LIVE' ORDER BY started_at_ms DESC")
    suspend fun live(): List<SessionRow>

    @Query("UPDATE live_session SET last_alive_at_ms = max(last_alive_at_ms, :atMs) WHERE session_id = :id")
    suspend fun alive(id: String, atMs: Long)

    @Query("UPDATE live_session SET broadcast_id = :broadcastId WHERE session_id = :id")
    suspend fun attach(id: String, broadcastId: String)

    @Query("UPDATE live_session SET title_input = :title WHERE session_id = :id")
    suspend fun setTitle(id: String, title: String)

    @Query("DELETE FROM live_session WHERE session_id = :id")
    suspend fun deleteSession(id: String)

    // ---- 計測と出来事

    @Upsert
    suspend fun putMinutes(rows: List<MinuteRow>)

    @Insert(onConflict = OnConflictStrategy.IGNORE)
    suspend fun addEvents(rows: List<EventRow>)

    @Query("SELECT * FROM session_minute WHERE session_id = :sessionId ORDER BY minute_index")
    suspend fun minutes(sessionId: String): List<MinuteRow>

    @Query("SELECT * FROM session_event WHERE session_id = :sessionId ORDER BY seq")
    suspend fun events(sessionId: String): List<EventRow>

    @Query("DELETE FROM session_minute WHERE session_id IN (SELECT session_id FROM live_session WHERE started_at_ms <= :before)")
    suspend fun deleteMinutesBefore(before: Long)

    @Query("DELETE FROM session_event WHERE session_id IN (SELECT session_id FROM live_session WHERE started_at_ms <= :before)")
    suspend fun deleteEventsBefore(before: Long)

    // ---- 録画

    @Upsert
    suspend fun putRecordings(rows: List<RecordingRow>)

    @Query("SELECT * FROM recording_file ORDER BY session_id, part")
    suspend fun recordings(): List<RecordingRow>

    @Query("SELECT * FROM recording_file WHERE session_id = :sessionId ORDER BY part")
    suspend fun recordingsOf(sessionId: String): List<RecordingRow>

    @Query("UPDATE recording_file SET gallery_saved_at_ms = :atMs WHERE file_name IN (:names)")
    suspend fun savedToGallery(names: List<String>, atMs: Long)

    @Query("DELETE FROM recording_file WHERE session_id = :sessionId")
    suspend fun deleteRecordings(sessionId: String)

    // ---- チャンネルと枠

    @Upsert
    suspend fun put(channel: ChannelRow)

    @Query("SELECT * FROM youtube_channel WHERE is_current = 1 LIMIT 1")
    suspend fun currentChannel(): ChannelRow?

    @Query("DELETE FROM youtube_channel WHERE channel_id <> :keep")
    suspend fun deleteOtherChannels(keep: String)

    @Query("DELETE FROM youtube_channel WHERE verified_at_ms <= :before OR verified_at_ms > :future")
    suspend fun deleteUnverifiedChannels(before: Long, future: Long)

    @Query("DELETE FROM youtube_channel")
    suspend fun deleteChannels()

    @Insert(onConflict = OnConflictStrategy.IGNORE)
    suspend fun add(broadcast: BroadcastRow): Long

    @Query("SELECT * FROM youtube_broadcast")
    suspend fun broadcasts(): List<BroadcastRow>

    @Query("SELECT * FROM youtube_broadcast WHERE broadcast_id = :id")
    suspend fun broadcast(id: String): BroadcastRow?

    /** 取り直した値。期限は延ばさない。 */
    @Query("UPDATE youtube_broadcast SET title = :title, privacy = :privacy, scheduled_start_ms = :scheduledStartMs, actual_start_ms = :actualStartMs WHERE broadcast_id = :id")
    suspend fun refresh(id: String, title: String, privacy: String?, scheduledStartMs: Long?, actualStartMs: Long?)

    /** 前に公開の配信として読んだ枠でも、ログインして使ったら、ログアウトで消す。 */
    @Query("UPDATE youtube_broadcast SET access = 'ACCOUNT', channel_id = COALESCE(channel_id, (SELECT channel_id FROM youtube_channel WHERE is_current = 1)) WHERE broadcast_id = :id")
    suspend fun own(id: String)

    /** 消した回だけが使っていた枠。 */
    @Query("DELETE FROM youtube_broadcast WHERE broadcast_id NOT IN (SELECT broadcast_id FROM live_session WHERE broadcast_id IS NOT NULL) AND broadcast_id NOT IN (SELECT broadcast_id FROM youtube_minute) AND broadcast_id NOT IN (SELECT broadcast_id FROM support_event)")
    suspend fun deleteUnusedBroadcasts()

    @Query("UPDATE youtube_broadcast SET needs_complete = :needs WHERE broadcast_id = :id")
    suspend fun setNeedsComplete(id: String, needs: Long)

    @Query("UPDATE youtube_broadcast SET channel_id = :channelId WHERE channel_id IS NULL AND access = 'ACCOUNT'")
    suspend fun adopt(channelId: String)

    @Query("DELETE FROM youtube_broadcast WHERE expires_at_ms <= :now OR saved_at_ms > :future")
    suspend fun deleteExpired(now: Long, future: Long)

    @Query("DELETE FROM youtube_broadcast WHERE channel_id IS NULL AND access = 'ACCOUNT'")
    suspend fun deleteUnowned()

    @Query("DELETE FROM youtube_broadcast WHERE access = 'ACCOUNT'")
    suspend fun deleteAccountBroadcasts()

    @Query("DELETE FROM youtube_broadcast")
    suspend fun deleteBroadcasts()

    // ---- YouTube から得た数

    @Upsert
    suspend fun putReactions(rows: List<ReactionRow>)

    @Query("SELECT * FROM youtube_minute WHERE session_id = :sessionId ORDER BY minute_index")
    suspend fun reactions(sessionId: String): List<ReactionRow>

    // ---- 投げ銭

    @Insert(onConflict = OnConflictStrategy.IGNORE)
    suspend fun add(support: SupportRow): Long

    @Query("SELECT * FROM support_event WHERE session_id = :sessionId ORDER BY published_at_ms, support_id")
    suspend fun supportOf(sessionId: String): List<SupportRow>

    @Query("SELECT * FROM support_event WHERE broadcast_id = :broadcastId ORDER BY published_at_ms, support_id")
    suspend fun supportIn(broadcastId: String): List<SupportRow>

    /** 連打が増えた。増えた分は、まだ知らせていない。 */
    @Query("UPDATE support_event SET combo_count = :combo, alerted = 0 WHERE support_id = :id AND (combo_count IS NULL OR combo_count < :combo)")
    suspend fun raiseCombo(id: String, combo: Long)

    /** 鳴らしているあいだに連打が増えていたら、増えた分は残す。 */
    @Query("UPDATE support_event SET alerted = 1 WHERE support_id = :id AND (combo_count IS NULL OR combo_count <= :combo)")
    suspend fun setAlerted(id: String, combo: Long)

    /** [atMs] は、消された時刻。 */
    @Query("UPDATE support_event SET author_channel_id = NULL, author_name = NULL, message = NULL, removed_at_ms = :atMs WHERE support_id = :id AND removed_at_ms IS NULL")
    suspend fun removeSupport(id: String, atMs: Long)

    /** 追放より後の投稿は残す。 */
    @Query("UPDATE support_event SET author_channel_id = NULL, author_name = NULL, message = NULL, removed_at_ms = :atMs WHERE broadcast_id = :broadcastId AND author_channel_id = :author AND published_at_ms <= :atMs AND removed_at_ms IS NULL")
    suspend fun removeSupportBy(broadcastId: String, author: String, atMs: Long)
}

extension Schema {
    static let history = Schema(name: "history", steps: [{ try $0.execute(history1) }])
}

/// `testdata/db/history.sql` と同じ表。試験で突き合わせる。
private let history1 = """
    CREATE TABLE youtube_channel (
      channel_id     TEXT    NOT NULL PRIMARY KEY,
      title          TEXT    NOT NULL,
      avatar_url     TEXT,
      is_current     INTEGER NOT NULL DEFAULT 0,
      verified_at_ms INTEGER NOT NULL
    );

    CREATE TABLE youtube_broadcast (
      broadcast_id       TEXT    NOT NULL PRIMARY KEY,
      channel_id         TEXT             REFERENCES youtube_channel(channel_id) ON DELETE CASCADE,
      access             TEXT    NOT NULL,
      title              TEXT    NOT NULL,
      privacy            TEXT,
      scheduled_start_ms INTEGER,
      actual_start_ms    INTEGER,
      needs_complete     INTEGER NOT NULL DEFAULT 0,
      saved_at_ms        INTEGER NOT NULL,
      expires_at_ms      INTEGER NOT NULL
    );
    CREATE INDEX index_youtube_broadcast_channel_id    ON youtube_broadcast(channel_id);
    CREATE INDEX index_youtube_broadcast_expires_at_ms ON youtube_broadcast(expires_at_ms);

    CREATE TABLE live_session (
      session_id            TEXT    NOT NULL PRIMARY KEY,
      broadcast_id          TEXT             REFERENCES youtube_broadcast(broadcast_id) ON DELETE SET NULL,
      state                 TEXT    NOT NULL,
      destination           TEXT    NOT NULL,
      title_input           TEXT,
      orientation           TEXT    NOT NULL,
      started_at_ms         INTEGER NOT NULL,
      last_alive_at_ms      INTEGER NOT NULL,
      ended_at_ms           INTEGER,
      duration_ms           INTEGER NOT NULL DEFAULT 0,
      device_model          TEXT    NOT NULL,
      os_version            TEXT    NOT NULL,
      app_version           TEXT    NOT NULL,
      target_resolution     TEXT    NOT NULL,
      target_fps            INTEGER NOT NULL,
      target_kbps           INTEGER NOT NULL,
      sample_count          INTEGER NOT NULL DEFAULT 0,
      average_kbps          INTEGER NOT NULL DEFAULT 0,
      average_fps           REAL    NOT NULL DEFAULT 0,
      disconnects           INTEGER NOT NULL DEFAULT 0,
      disconnected_ms       INTEGER NOT NULL DEFAULT 0,
      dropped_by_encoder    INTEGER NOT NULL DEFAULT 0,
      dropped_by_network    INTEGER NOT NULL DEFAULT 0,
      max_battery_c         REAL,
      battery_percent_used  INTEGER,
      severe_ms             INTEGER,
      recording_interrupted INTEGER NOT NULL DEFAULT 0
    );
    CREATE INDEX index_live_session_started_at_ms ON live_session(started_at_ms);
    CREATE INDEX index_live_session_state         ON live_session(state);
    CREATE INDEX index_live_session_broadcast_id  ON live_session(broadcast_id);

    CREATE TABLE session_minute (
      session_id          TEXT    NOT NULL REFERENCES live_session(session_id) ON DELETE CASCADE,
      minute_index        INTEGER NOT NULL,
      sample_count        INTEGER NOT NULL,
      connected_sec       INTEGER NOT NULL,
      average_kbps        INTEGER NOT NULL,
      average_fps         REAL    NOT NULL,
      max_queued_ms       INTEGER NOT NULL,
      dropped_by_encoder  INTEGER NOT NULL DEFAULT 0,
      dropped_by_network  INTEGER NOT NULL DEFAULT 0,
      resolution          TEXT    NOT NULL,
      target_fps          INTEGER NOT NULL,
      thermal_level       TEXT    NOT NULL,
      max_battery_c       REAL,
      battery_percent     INTEGER,
      average_cpu_percent REAL,
      max_memory_mb       INTEGER,
      network_kind        TEXT,
      PRIMARY KEY (session_id, minute_index)
    );

    CREATE TABLE session_event (
      session_id TEXT    NOT NULL REFERENCES live_session(session_id) ON DELETE CASCADE,
      seq        INTEGER NOT NULL,
      elapsed_ms INTEGER NOT NULL,
      kind       TEXT    NOT NULL,
      detail     TEXT    NOT NULL DEFAULT '',
      PRIMARY KEY (session_id, seq)
    );

    CREATE TABLE recording_file (
      file_name           TEXT    NOT NULL PRIMARY KEY,
      session_id          TEXT    NOT NULL REFERENCES live_session(session_id) ON DELETE RESTRICT,
      part                INTEGER NOT NULL,
      state               TEXT    NOT NULL,
      started_at_ms       INTEGER NOT NULL,
      duration_ms         INTEGER,
      byte_size           INTEGER NOT NULL DEFAULT 0,
      gallery_saved_at_ms INTEGER
    );
    CREATE INDEX index_recording_file_session_id ON recording_file(session_id);

    CREATE TABLE youtube_minute (
      session_id   TEXT    NOT NULL REFERENCES live_session(session_id)           ON DELETE CASCADE,
      minute_index INTEGER NOT NULL,
      broadcast_id TEXT    NOT NULL REFERENCES youtube_broadcast(broadcast_id)    ON DELETE CASCADE,
      viewers_max  INTEGER,
      likes_last   INTEGER,
      chat_count   INTEGER NOT NULL DEFAULT 0,
      PRIMARY KEY (session_id, minute_index)
    );
    CREATE INDEX index_youtube_minute_broadcast_id ON youtube_minute(broadcast_id);

    CREATE TABLE support_event (
      support_id        TEXT    NOT NULL PRIMARY KEY,
      session_id        TEXT    NOT NULL REFERENCES live_session(session_id)        ON DELETE CASCADE,
      broadcast_id      TEXT    NOT NULL REFERENCES youtube_broadcast(broadcast_id) ON DELETE CASCADE,
      kind              TEXT    NOT NULL,
      published_at_ms   INTEGER NOT NULL,
      author_channel_id TEXT,
      author_name       TEXT,
      message           TEXT,
      amount_micros     INTEGER,
      currency          TEXT,
      amount_display    TEXT,
      tier              INTEGER,
      item_name         TEXT,
      months            INTEGER,
      gift_count        INTEGER,
      jewels            INTEGER,
      combo_count       INTEGER,
      alerted           INTEGER NOT NULL DEFAULT 0,
      removed_at_ms     INTEGER
    );
    CREATE INDEX index_support_event_session_id_published_at_ms   ON support_event(session_id, published_at_ms);
    CREATE INDEX index_support_event_broadcast_id_published_at_ms ON support_event(broadcast_id, published_at_ms);
    """

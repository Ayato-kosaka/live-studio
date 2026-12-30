extension Schema {
    static let studio = Schema(name: "studio", steps: [{ try $0.execute(studio1) }])
}

/// `testdata/db/studio.sql` と同じ表。試験で突き合わせる。
private let studio1 = """
    CREATE TABLE scene (
      scene_id       TEXT    NOT NULL PRIMARY KEY,
      name           TEXT    NOT NULL,
      orientation    TEXT    NOT NULL,
      position       INTEGER NOT NULL,
      layers_json    TEXT    NOT NULL,
      format_version INTEGER NOT NULL DEFAULT 1,
      updated_at_ms  INTEGER NOT NULL
    );

    CREATE TABLE studio_state (
      id                  INTEGER NOT NULL PRIMARY KEY,
      active_scene_id     TEXT    NOT NULL REFERENCES scene(scene_id) ON DELETE RESTRICT,
      opening_scene_id    TEXT             REFERENCES scene(scene_id) ON DELETE SET NULL,
      opening_duration_ms INTEGER NOT NULL DEFAULT 30000
    );
    CREATE INDEX index_studio_state_active_scene_id  ON studio_state(active_scene_id);
    CREATE INDEX index_studio_state_opening_scene_id ON studio_state(opening_scene_id);

    CREATE TABLE asset (
      asset_id    TEXT    NOT NULL PRIMARY KEY,
      kind        TEXT    NOT NULL,
      title       TEXT    NOT NULL DEFAULT '',
      origin      TEXT    NOT NULL DEFAULT 'USER',
      byte_size   INTEGER NOT NULL,
      width       INTEGER,
      height      INTEGER,
      duration_ms INTEGER,
      added_at_ms INTEGER NOT NULL
    );
    CREATE INDEX index_asset_kind_added_at_ms ON asset(kind, added_at_ms);

    CREATE TABLE scene_asset (
      scene_id TEXT NOT NULL REFERENCES scene(scene_id) ON DELETE CASCADE,
      asset_id TEXT NOT NULL REFERENCES asset(asset_id) ON DELETE RESTRICT,
      PRIMARY KEY (scene_id, asset_id)
    );
    CREATE INDEX index_scene_asset_asset_id ON scene_asset(asset_id);

    CREATE TABLE asset_slot (
      slot     TEXT    NOT NULL,
      position INTEGER NOT NULL DEFAULT 0,
      asset_id TEXT    NOT NULL REFERENCES asset(asset_id) ON DELETE RESTRICT,
      PRIMARY KEY (slot, position)
    );
    CREATE INDEX index_asset_slot_asset_id ON asset_slot(asset_id);

    CREATE TABLE look (
      look_id        TEXT    NOT NULL PRIMARY KEY,
      name           TEXT    NOT NULL,
      position       INTEGER NOT NULL,
      effects_json   TEXT    NOT NULL,
      format_version INTEGER NOT NULL DEFAULT 1,
      updated_at_ms  INTEGER NOT NULL
    );
    """

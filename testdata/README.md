# 両 OS で同じ判断になることを確かめる試験データ

Android（Kotlin）と iOS（Swift）が**同じファイル**を読む。片方の OS に合わせて直さない。
人・コメント・URL は作り物だけを入れる（実在の人の発言・鍵を置かない）。

## 決まり

- 1ファイル1場面。`name` は、何が確かめられるかの1文
- 列挙は大文字の名前、種類の見分けは `"type"`、時刻は `…Ms`（ミリ秒）。書いていない欄は、型の既定値
- 読む側は**知らない欄があれば落とす**（書き間違えた見本が、何も確かめずに通るのを防ぐ）。`response` の中と、`scene/`・`upgrade/` は除く

### `expect` の比べ方

書いた欄だけを比べる。入れ子はその中も同じ決まり。並び（配列）は長さも順も同じこと。

| 書き方 | 意味 |
|---|---|
| `"fps": 30` | 等しい（数の 30 と 30.0 は同じ） |
| `{ "lt": 6000 }` `lte` `gt` `gte` | 数の大小。2つ書けば両方 |
| `{ "in": ["HOT", "WARM"] }` | どれか1つと等しい |

しきい値の決め方しだいで変わる値は幅で書き、仕様で決まっている値（下限・順序・60秒）は等号で書く。

## 置き場

| 場所 | 中身 | 流し方 |
|---|---|---|
| `control/` | `config`（省けば既定）と `steps`。各 `step` は `input`・`expect`、くり返すときは `repeat` | `input` を渡し、`repeat` があれば `atMs` を `everyMs` ずつ進めて合計 `times` 回渡し、最後の状態を `expect` と比べる |
| `control-trace/` | `config`・長い `inputs`・状態が変わった時点の一覧 `changes` | 全部の入力を流し、状態が前と違った入力の番号（0から）と状態が、`changes` と**1つ残らず**同じこと |
| `chat/api/` | YouTube の応答 `response` と、読んだ結果 `expect` | 応答を読み、`expect` の全部の欄が等しいこと |
| `chat/hub/` | 取得口を開くたびに返す `opens` と、窓口の結果 `expect` | 順に渡し、`pinAfterOpen` があればそこで固定し、数・渡した順・固定・画面を比べる |
| `scene/valid/` | 保存した場面そのもの | 読めること。書き出して読み直しても同じになること |
| `scene/invalid/` | 読んではいけない場面 | 失敗すること。失敗の文に URL が入らないこと |
| `profile/` | `profile`・`context` と、最初の画質の `expect` | 提案を作って比べる |
| `companion/` | リモコンの頼みの全種類 `commands.json` と、様子 `status.json` | 読んで書き出し、元と同じ JSON になること |
| `companion/handshake.json` | 合言葉と乱数、そこから作る鍵・証明・暗号にした中身（`docs/companion-protocol.md`） | 同じ値になること。`fromRemote` は、つなぐ側が送る順 |
| `metrics/` | `header`・`records` と、まとめの `expect` | 順に数えて、まとめを比べる |
| `insights/` | `startedAtEpochMs`・`steps` と、移り変わりの `expect` | 各 `step` の `atMs`（開始から）に、`events`・`texts`（その件数の普通のコメント）・`viewers`・`likes` を渡す。`times` と `everyMs` があれば、`atMs` を進めてくり返す |
| `remote/` | 届いた設定 `remote`（無ければ、届かなかった）・端末 `context` と、読んだ結果の `expect` | 設定を文字のまま読ませて比べる |
| `db/*.sql` | 端末の中のデータベースを作る文（`docs/data/database.md`） | 両 OS が作った表・列・外部キー・索引が、これと同じこと |
| `db/support/` | 投げ銭・加入の `steps`（届いた `events`、通知の順番が済んだ `shown`、落ちて開き直した `reopenAs`）と、`support_event` の行・合計・一覧・これから知らせるもの | 1つ渡すごとに書く。`sinceMs` より前のものは知らせない |
| `db/minutes/` | 1秒ごとの `samples` と、`session_minute` の行 | 順に渡して書く |
| `db/purge/` | 入れておく `rows` と、消し方 `action`（`EXPIRE`・`SIGN_OUT`・`FORGET_YOUTUBE`）、残る行 | 行を入れて消し、残りを主キーの順に比べる |
| `db/import/` | 前の版のファイル `files` と、取り込んだ行 | 2回取り込んでも同じで、ファイルが消えること |
| `db/studio/` | 素材の `rows`・場面 `scenes` と、保存した行 | `secrets` の字が、どのファイルにも残らないこと |
| `upgrade/` | 前の版が書いた保存ファイルそのもの。OS ごとに、版ごとの置き場 | 新しい版で開き、設定・場面・配信キー・素材・記録が残り、秘密が平文で残らないこと |
| `face/*.json` | 顔の補正の計算の、入力と答え。`looks`（用意した値）・`boxes`（枠）・`shapes`（形の場）・`faces`（点から描くまで）・`tracking`（追跡）・`colors`（フィルター）・`heat`（熱での落とし方） | 同じ計算をして、試験に書いた幅の中で同じこと |
| `face/drawn.json` | 試験の絵に補正を掛けて描いた、決めた場所の色（0〜255） | 本物のモデルと GPU で描いて比べる |
| `load/` | コメントの負荷の形 | 下の決まりで発生させる |

### `control-trace/` の直し方

`control/` は仕様で決まることを幅で確かめる。`control-trace/` は、両 OS の細かい食い違い（端数・同じ時刻の扱い）を見つけるためのもの。
判断を意図して変えたら、Kotlin の試験が書き出す `android/core/build/control-trace/` の中身を**読んで確かめてから** `changes` に写す。
`limits` は `THERMAL`・`NETWORK` の順、整数の割り算は切り捨て。

### `face/` の直し方

Android が元。計算や値を意図して変えたら、`./gradlew :media:testDebugUnitTest --tests '*FaceNumbersTest*'` が書き出す `android/media/build/face/` を**読んで確かめてから**写し、iPhone の側も同じ変更で直す。
計算で作る絵の画素は、赤・緑・青の順に k=0〜2 として `[205,160,140][k] + (x*7 + y*13) % 23 - y/8 - ((x/9 + y/11) % 5 == 0 ? 60 : 0)`（整数の割り算は切り捨て）。

### `upgrade/` の足し方

配った版（iPhone は、配る前の最初の形）の作りで、**その版のコード**を動かして書かせる。手で書かない・直さない。
場面・設定は既定と違う値にし、配信キー・URL・題は作り物を使う。暗号にしたファイルの鍵は、試験用の `0x01` を32個並べたもの。iPhone のキーチェーンの中身は `vault.json` に分けて置く。

### `load/` の発生の決まり（乱数を使わない）

- 出来事に 0 からの通し番号 n を付け、`phases` の順に、毎秒 `eventsPerSecond` 件ずつ出す
- `(n + 1) % supportEvery == 0` なら投げ銭、それ以外は普通のコメント
- 取得口は `reopenEverySeconds` 秒ごとに開き直され、そのとき直前の `redeliverOnReopen` 件が再び届く（重複）
- 合格は仕様6章: 取りこぼし0・重複0・処理の遅れの95パーセンタイル1秒以下・メモリが増え続けない
- `viewers-10k.json` が仕様6章の基準。`burst-1000.json` は、想定の2倍の山でも壊れないことを見るためのもの

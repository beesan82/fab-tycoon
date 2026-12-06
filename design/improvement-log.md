# 死亡レビュー対応 実装ログ（2026-12-06〜）

- 対象ツリー：fab-tycoon-trackIMP（本線 a95dc6a＝(25) のコピー）。本線・他クローンは無変更、push なし。
- 設計：`design/improvement-plan-2026-12-06.md`（Claude Code、モデル `claude-opus-5-5`、Claude Code 2.1.325、`unrecognized_model` 警告 0 件）。
- 実装モデル：全ステージ `claude-opus-5-5`（フル ID 固定）。

## ベースライン検証（コーディネーター実施）

- HeadlessCheck（Swift 6.1.2、`swiftc -O`、Models 全ファイル＋SaveManager＋HeadlessCheck/main.swift）をクローン素の状態でコンパイル・実行：**886 件全通過・HEADLESS CHECK PASSED**（`verify/run-baseline.log`）。設計書「前提の確認 2」はセッション側で実行できなかった旨の記述だが、コーディネーター側で実測済み。

## コーディネーター判断：既存チェックの期待値調整（K-1〜K-4）

設計書 §3.2 が挙げた衝突 4 件について、以下のとおり承認する。いずれも**数値の判定帯（範囲）を緩める変更ではなく**、本トラックで義務付けられたコンテンツ追加・不具合修正に伴い、件数・文言・真偽を固定で見るチェックの期待値を、新しい正しい状態に合わせるものである。調整したチェックは各ステージの記録に明記する。

- **K-1**（研究件数 10・効果 7・解放 3）：S1 後に 17・12・5、S3 後に 21・16・5 へ期待値を更新する。カタログの棚卸しチェックであり、設計書の研究総量表と一致することを併せて確認する。
- **K-2**（L3 は「準備中」）：S1 で L3 が研究で解放可能になるため前提が消える。「研究「EUV露光」が必要」の理由を確かめるチェックへ置き換える。
- **K-3**（段 4 は初期状態で true）：レビューが指摘した不具合そのものを期待値にしているチェック。段 4 の是正に合わせ、期待値を偽へ変更する。
- **K-4**（段 3 は律速でない購入でも true）：設計書の推す案（段 3 も「WPH が上がる」判定へ変更）を採用する。チェックは「律速の購入で真・律速でない購入で偽」の 2 本に分ける。

上記以外の既存チェックの判定帯・期待値は変更しない。新規チェックの追加は可（件数は上乗せして報告する）。

---

## S1a 寿命実測プローブとベースライン測定

- 実施：2026-12-06、Claude Code（`claude-opus-5-5`）。ゲーム本体（`FabTycoon/` 配下）と `HeadlessCheck/main.swift` は無変更。
- 作成ファイル：`HeadlessCheck/LifetimeProbe/main.swift`（新規）。設計書 §2.1.5 のスクリプトプレイヤー。
  - 仮想時計（epoch = 1_800_000_000 から自前で進める）、SplitMix64 のシード付き乱数を `Engine.excursionRandomUnit`・`Engine.eventRandomUnit` に差し替え、判断順序 1〜8、プレイ型 2 種（標準・放置寄り）、打ち切り仮想 30 日。
  - プレイ中は `Engine.tick(dtRealSeconds: 1.0)`、5 仮想秒ごとに判断 1 回。不在は研究・補助金を仮想時刻で精算してから `Engine.offlineProgress`（GameStore と同じ順）。
  - 天井の条件：`--phase baseline` は研究＝現行カタログ全件・ノード n14・学習飽和 n14・(d) なしに固定。それ以外の段階は、研究＝`Catalog.research` の全 id、ノード＝playable の最大順位、(d)＝n7 が playable のときだけ L3 稼働＋`canSelectProduct("highperf")` を動的に判定する（baseline で固定条件と動的判定が食い違えば警告を出す）。
  - 出力：`verify/lifetime/<段階>-<型>-<シード>.csv`、同 `.result`（1 本ごとの集計、key=value）、`verify/lifetime/summary-<段階>.md`。1 本ごとの実行時間を `.result` と summary に残す。
  - 仕様に書かれていない点の解釈（測定前に決めた。ファイル冒頭のコメントにも記載）：実行できなかった項目は次の項目へ進む／移行後に稼働台数 0 の工程の買い足しは毎回の判断で 4 の先頭に見る／倉庫に未配置の装置があるあいだは 4・6 の購入をしない／7 の増床は同じ装置について 1 回だけ／停滞の「行動」は研究開始・購入・増床・ノード移行要求（改良と製品切替は数えない）／不在中に満たされた天井条件は次のセッション開始の時刻で記録（全研究完了だけは研究期限の正確な値）。
- ビルドと測定：**このセッションでは未実施**。Claude Code のセッションから Swift ツールチェーンが見えず（`swiftc`・`swift` とも PATH に無く、作業ディレクトリの外は探索できない）、プローブのコンパイルも実行もできなかった。そのため T_ceil・補助時刻・停滞時刻・プローブ実行時間の測定値はまだ無く、`verify/lifetime/summary-baseline.md` も作っていない。コンパイルが通ることも未確認。
- コーディネーター側で行う手順（リポジトリのルートで）：

  ```
  swiftc -O FabTycoon/Models/*.swift FabTycoon/Persistence/SaveManager.swift \
      HeadlessCheck/LifetimeProbe/main.swift -o /tmp/fab-lifetime
  /tmp/fab-lifetime --phase baseline --type standard --seed 1   # まず 1 本で所要時間を見る
  /tmp/fab-lifetime --phase baseline                            # 2 型 × シード 1〜5、summary-baseline.md まで作る
  ```

  1 本だけ走らせた後に本数を減らす場合は `--types`・`--seeds` で指定し、`--summarize` で summary だけ作り直せる（理由と本数は summary に追記する）。測定値はこの節に追記する。

### S1a-2 詰まり回復ルールの追加（BRIEF-s1a2）

- 実施：2026-12-06、Claude Code（`claude-opus-5-5`）。変更ファイルは `HeadlessCheck/LifetimeProbe/main.swift` のみ。ゲーム本体（`FabTycoon/` 配下）と `HeadlessCheck/main.swift` は無変更。
- 理由（コーディネーターの診断の要約）：ベースライン初回ラン（標準・シード 1）で、スクリプトプレイヤーが開始 0.4 仮想時間で停滞し、30 日の天井に届かなかった。初期状態に律速増設で D1 を 1 台足し、プレイ 30 分 → オフライン 4.5 時間 → プレイ 30 分と進めると、オフライン後にロット完了が 0 のまま止まる（レール上のロットの循環デッドロック。装置を足さなければ再現しない。`verify/diag2/`）。凍結状態で足した D1 を `Engine.removePlacedToolToStorage` で倉庫へ外すと生産が再開する（30 分で 94 ロット完了。`verify/diag4/`）。実プレイヤーなら「ラインが止まったら足した装置を外す」で回復できる詰まりだが、スクリプトプレイヤーに対処が無く、測定がそこで終わっていた。
- 追加したルール：
  - プレイヤーが `Engine.buy` で購入・配置した装置の instance id を、購入順のスタックに積む（購入前後の `Engine.installedTools` の差分で特定。diag4 と同じ方法。倉庫行きになった購入は差分に現れないので積まない）。対象は判断 4a（移行後の買い足し）と 6（律速への増設）の購入。
  - 各プレイセッションの終了時、セッション中のロット完了（`state.stats.completedLots` の増分。起点は不在の精算後のセッション開始時点）が 0 で、`Engine.derived(state:).lineWPH > 0` なら、スタックの末尾から見てまだ配置されている装置を 1 台、`Engine.removePlacedToolToStorage` で倉庫へ外し、スタックから除く。
  - 行動回数に「詰まり回復:装置を外す」を数え、CSV に mode `jam_recovery` の行を 1 行出す（同時刻の `session_end` 行の直前）。
  - 停滞の定義（24 仮想時間）は変えない。回復は購入ではないが、プレイヤーの行動として lastProgress を更新する。summary の停滞の説明文にも「詰まり回復」を足した。
- ほかの判断ロジックは変えていない。外した装置は倉庫に入るので、従来の判断 7 がその後に倉庫から再配置しうるし、倉庫が空でないあいだは 4・6 の購入が止まる（従来の規則のまま）。`--days` は既存（既定 30）。
- ビルドと測定：このセッションでは未実施（Swift ツールチェーンなし）。ベースラインの数値はコーディネーターの測定後に追記する。

### S1a-3 置き直し防止（BRIEF-s1a3）

- `HeadlessCheck/LifetimeProbe/main.swift` のみ変更。詰まり回復で外した装置の id を記録し、判断 7 の倉庫からの配置（と増床）の対象から外した（倉庫にほかの装置があればそちらを試し、外した装置しか無ければ何もしない）。理由：従来の判断 7 だと外した装置が 5 仮想秒後に置き直されて再び詰まり、セッションごとに 1 つ前の購入が外れていく繰り返しで測定が壊れるため。外した装置を置き直さないのが実プレイヤーの行動としても自然。ビルドと測定は未実施（コーディネーター側で行う）。

### S1a-4 購入ガードの読み替え（BRIEF-s1a4、コーディネーター判断）

- `HeadlessCheck/LifetimeProbe/main.swift` のみ変更。判断 4a（移行後の買い足し）と判断 6（律速への増設）の購入ガード `storageEmpty` を、「倉庫が空」から「詰まり回復で外した装置（S1a-3 の集合）以外の倉庫装置が無い」に読み替えた。両判断は同じ定義（1 か所の `storageEmpty`）を使う。判断 7 の扱い（外した装置は置き直さない）は変えていない。
- 理由：外した装置は倉庫に残り続けるため、従来のガードでは回復が一度起きると以後ずっと装置を買えず、測定が止まる。ガードの本来の目的は「買ったのに置けていない装置がある間は次を買わない」ことで、意図的に外した装置は対象外。実プレイヤーも外した装置を倉庫に置いたまま別の装置を買う。
- ビルドと測定は未実施（コーディネーター側で行う）。

### コーディネーター診断：ライン拡張で起きる恒常デッドロック（ベースライン測定中に発見、2026-12-06）

寿命実測の前提として切り分けた結果、レビュー未記載の重大な既存欠陥を確認した。検証は verify/diag2〜diag6（使い捨て診断）。

- 再現：初期状態でゲーム自身が勧める律速増設（成膜 D1 を Engine.buy で自動配置）を行うと、プレイ開始から約60〜90分（30分セッション×2〜3回）でロット完了が恒常的に 0 になる。オフラインを挟まなくても起きる（diag5：セッション1=106、2=89、3以降=0）。
- 対照：何も買わなければ初期ラインは10セッション（プレイ5時間）安定して回る（diag6：毎セッション90前後）。
- 凍結状態の内訳（diag3）：ロット53個中48個がレール上・5個がポート。lastProgressGameMin が現在時刻から約72,000ゲーム分手前で止まる。`Engine.layoutProblems` は空で、画面に問題として出る材料が無い。
- 回復：追加した装置を `Engine.removePlacedToolToStorage` で外すと生産が再開する（diag4：30分で94完了）。レール配置を変える操作が経路の再計算を伴い、循環待ちが解けるためと見られる。
- 意味：(25) のクイックチップや購入導線に従ってラインを伸ばしたプレイヤーは、表示のないまま生産が死ぬ。寿命実測はこの欠陥込みの値になる。SimCore の搬送ロジック自体の修正は本トラックの範囲外（886件の判定帯と調整済み運転点に直結するため）とし、申し送りに記録する。実プレイヤー相当の対処として、測定プローブには S1a-2〜S1a-4 の詰まり回復ルールを入れた。

---

## S1 コンテンツの天井拡張

- 実施：2026-12-06、Claude Code（`claude-opus-5-5`）。指示書 `BRIEF-s1.md`、設計の正本は `design/improvement-plan-2026-12-06.md` §2.1。
- このセッションには Swift ツールチェーンが無く（`swiftc` が PATH に無い）、コンパイルも HeadlessCheck の実行もしていない。

### 実装内容

- `Catalog.playableNodeIds` を `["n28", "n14", "n7"]` に。NodeSpec 上のコメント「n7 以降は将来用」を「n5 以降は将来用」に直した。
- `Engine.nodeUnlockKeys` に `"n7": "node7"` を追加。
- 研究 7 件を `Catalog.research` に追加（数値は設計 §2.1.4 の表どおり）。系統の中で既存の研究の後ろに並べた。
  - 基盤：`unlock_7nm`（7nmプロセス、150億円・7,200秒・前提 unlock_14nm・`.unlock("node7")`）、`unlock_euv`（EUV露光、250億円・10,800秒・前提 unlock_7nm・`.unlock("L3")`）
  - 生産：`throughput_3`（スループット改善Ⅲ、80億円・3,600秒・前提 throughput_2・`.throughput(multiplier: 1.10)`）、`uptime_2`（稼働率向上Ⅱ、50億円・2,400秒・前提 uptime_1・`.uptime(addition: 0.02)`）、`ramp_up_1`（ランプアップ高速化、60億円・2,700秒・前提 throughput_2・`.learnWafers(multiplier: 0.8)`）
  - 品質：`spc`（統計的工程管理（SPC）、100億円・5,400秒・前提 cleaning・`.yieldDefect(multiplier: 0.95)`）、`defect_map`（欠陥マップ解析、300億円・10,800秒・前提 spc・`.yieldDefect(multiplier: 0.93)`）
  - 効果の表示文と学習テキストは設計に無いため、既存の研究と同じ形で新しく書いた。
- L3 に `unlockResearchId: "unlock_euv"` を付けた。
- `Catalog.isFutureModel(_:)` を新設した（対応ノードが稼働ノードに 1 つも無ければ真。S1 後は L4・D3・E3・Q3・P3）。`Engine.lockReasons` は、未来モデルに対して `["次のアップデートで追加"]` の 1 行だけを返す（設計 §2.1.3）。
- `nodeSwitchBlockReason` の未解放ノードの文言を「（ノード名）は次のアップデートで解放されます」に直した。
- マイルストーンの追加・schemaVersion の変更・新しいセーブ項目は無し。既存研究 10 件、NodeSpec、装置価格、製品・イベントは無変更。

### HeadlessCheck の変更

- K-1：研究件数のチェックを 17・効果 12・解放 5 に更新した。あわせて費用合計 1,143億円・所要時間合計 55,980秒（設計 §2.1.4 の総量表）、id の重複なし、前提がカタログにあること、のチェックを足した。
- K-2：「研究未実装の L3 は「準備中」のまま」を「研究前の L3 は「研究「EUV露光」が必要」と案内される」に置き換えた。
- 新規（末尾の「== S1. …」6 節）：
  - 稼働ノードと追加研究：n7 がプレイ可能・n5 が不可、5nm の移行理由の文言、研究 7 件の数値と効果、L3 の解放研究
  - 7nm への到達：unlock_immersion → unlock_14nm → 14nm 移行 → L2 購入 → 研究前は 7nm へ移行できず理由が「研究「7nmプロセス」が必要です」→ unlock_7nm 完了で移行可能。別の写しで、EUV 研究後・14nm 稼働中の L3 が「7nm で稼働」だけになること。7nm へ移行し、待機中の装置を外して D2・E2・Q2・P2 を購入（フロアに置かれたことも確認）、DUV だけで全工程が動き露光パス 70・ルート 279 ステップ
  - EUV の導入：7nm で研究前の L3 は「研究「EUV露光」が必要」だけ・購入不可、unlock_euv 後は理由なし・購入・配置でき、露光パス 35・ルート 244 ステップ
  - 高性能チップと AIブーム：L3＋Q2 稼働で `canSelectProduct("highperf")` が真・切替可、実際の移行後に AIブームが抽選対象に入りスマホ新機種は入らない、14nm に戻すと外れる
  - 次のアップデートの装置：未来モデルは L4・D3・E3・Q3・P3 だけ、使える装置 15 機種、各状態での理由が「次のアップデートで追加」の 1 行、「準備中」の理由が出る装置は無い
  - v4 セーブ互換（設計 §2.1.6）：fixture-v4 の completedIds が空・現ノード n28・7nm への移行理由
- 7nm 移行の収入比（直後 DUV・EUV 導入後・学習 2,000 枚）は、設計 §2.1.7 に従い判定帯を置かず print だけにした（寿命実測の後に帯を決める）。
- 上記以外の既存チェックの期待値・判定帯は変えていない。

### 変更ファイル

- `FabTycoon/Models/Catalog.swift`
- `FabTycoon/Models/Engine.swift`
- `HeadlessCheck/main.swift`
- `design/improvement-log.md`（この節）

### 指示書と設計書の食い違い（設計書を正とした）

- 研究 5 件の数値・効果・前提・系統が、指示書と設計 §2.1.4 で違った。指示書の効果 `.availability`・`.rampUp`・`.detection`・`.excursion` と前提 `metrology_1` は現行コードに存在しない（`ResearchEffect` は throughput・uptime・yieldDefect・learnWafers・offlineEfficiency・offlineCap・unlock の 7 種）。設計書の値で実装した。
  - throughput_3：指示書 +5%・5,400秒 → 設計 ×1.10・3,600秒
  - uptime_2：指示書 `.availability(0.01)`・3,600秒 → 設計 `.uptime(addition: 0.02)`・2,400秒
  - ramp_up_1：指示書 前提 cleaning・`.rampUp(0.25)` → 設計 前提 throughput_2・`.learnWafers(multiplier: 0.8)`・2,700秒
  - spc：指示書 前提 metrology_1・`.detection(0.10)` → 設計 前提 cleaning・`.yieldDefect(multiplier: 0.95)`
  - defect_map：指示書 7,200秒・`.excursion(0.85)` → 設計 10,800秒・`.yieldDefect(multiplier: 0.93)`
  - 系統：指示書「微細化・工程・歩留まり」→ 設計「基盤・生産・品質」（既存の `ResearchBranch` と同じ）
- 指示書の `Catalog.researchItems`・`Research.swift` は存在しない。実体は `Catalog.research`（Catalog.swift）。
- `lockReasons` の未来モデル：指示書は「既存の理由に加えて先頭に 1 行」、設計 §2.1.3・§2.1.7 は「次のアップデートで追加」の 1 行だけ。設計どおり 1 行だけにした。
- 指示書は新規チェック 5 項目だったが、設計 §2.1.7 の残り（isPlayable、研究総量、fixture-v4 互換）も入れた。

### 本ステージでやっていないこと

- 設計 §2.1.3 の表示側（建設ドロワーで未来モデルを末尾に回し時計アイコンを付ける、図鑑の「次のアップデートで登場」）は、指示書の範囲（Models と HeadlessCheck）に無いので手を付けていない。タップ時のバナーは `lockReasons` を出すので、文言は「次のアップデートで追加」になる。

### 検証結果

### 寿命実測（S1 後）

### S1 検証結果（コーディネーター記入、2026-12-06）

- HeadlessCheck：コンパイル通過（verify/headless-s1）。実行結果は **977 件 OK・0 FAIL・HEADLESS CHECK PASSED**（verify/run-s1.log）。ベースライン 886 件から +91 件（K-1・K-2 の期待値更新を含む S1 新規チェック 6 節）。
- S1 新規チェックの内訳（全て通過）：稼働ノードと追加研究（研究 7 件の費用・所要・前提・効果が設計 §2.1.4 の値と一致、L3 の解放研究は unlock_euv）、7nm への到達（unlock_14nm → unlock_7nm → 移行の一連、14nm での収入、AI ブームが 14nm では発生しないこと）、EUV の導入（研究前は L3 購入不可・理由は「研究「EUV露光」が必要」のみ）、高性能チップと AI ブーム、未来モデル（L4・D3・E3・Q3・P3 は isFutureModel で理由が「次のアップデートで追加」の 1 行、5nm の移行理由は「5nmは次のアップデートで解放されます」）、v4 セーブ互換（fixture-v4 が読め、7nm への移行理由が正しく出る）。
- 7nm の収入比は設計どおり合否を付けず print のみ（寿命実測後に帯を決める）。
- View 層の変更は無いためメンバー参照スイープは最終段でまとめて実施する。pbxproj の変更も無い。

---

## S2 新規プレイヤー導入

- 実施：2026-12-06、Claude Code（`claude-opus-5-5`）。指示書 `BRIEF-s2.md`、設計の正本は `design/improvement-plan-2026-12-06.md` §2.2。
- このセッションでは Swift ツールチェーンが使えず（`swiftc` が PATH に無い）、コンパイルも HeadlessCheck の実行もしていない。

### 実装内容

- ようこそカードの出し分け（設計 §2.2.1）
  - `GameState` に `needsMapRebuildNotice`・`didShowIntroCard`（memberwise 既定はどちらも false）を追加し、CodingKeys に足した。`init(from:)` では、`needsMapRebuildNotice` はキーがあればその値、無ければ `!container.contains(.didShowMapRebuildNotice)`。`didShowIntroCard` はキーが無ければ true。schemaVersion は 4 のまま。`didShowMapRebuildNotice` は残した。
  - `GameStore.shouldShowWelcomeCard` を `state.needsMapRebuildNotice && !state.didShowMapRebuildNotice` に替えた（`loadedOriginalVersion` は `shouldShowScaleNotice` にだけ残る）。`dismissWelcomeCard()` は `didShowMapRebuildNotice = true` と `needsMapRebuildNotice = false` を立てる。`shouldShowIntroCard`（`!didShowIntroCard`）と `dismissIntroCard()`（`didShowIntroCard = true`）を新設した。どちらの dismiss も、もう一方のカードのフラグには触らない。
  - View：`WelcomeCardKind`（`.intro`／`.mapRebuild`）を新設し、`WelcomeCardView` に `kind` を渡すようにした（既定は `.mapRebuild`）。導入カードの文言は設計どおり（タイトル「第1ファブへようこそ」、3 行「赤枠の装置がラインの速さを決める」「建設で装置を置いて流れを増やす」「異常が出たら欠陥分析で原因を探す」、ボタン「始める」、句点なし）。移行告知の文言は変えていない。ContentView は `welcomePresented: Bool` を `welcomeKind: WelcomeCardKind?` に替えて `.sheet(item:onDismiss:)` で出し、`presentWelcomeIfNeeded()` が導入カード → 移行告知の順に 1 枚ずつ出す。
- ミッション段 3・4（設計 §2.2.2）
  - `Engine.tutorialStepSatisfied`：段 3 は「基準からライン WPH が 0.05 以上上がり、かつ設備投資額が基準より増えた」、段 4 は「`railCellsBuilt` が基準から 1 以上増え、`layoutProblems` に寸断・未接続（`.lineBreak`／`.unconnectedInput`／`.unconnectedOutput`）が無く、ライン WPH > 0」。基準値が無ければどちらも偽。
  - 基準値は `Stats.noteTriggerMemo` の `tut.base.wph`・`tut.base.invest`・`tut.base.rail`。記録の関数 `Engine.recordTutorialBaseline(state:)` を足し、呼ぶのは `GameStore.advanceTutorial`（段 2 → 3 に進めた直後）だけ。`tutorialStepSatisfied` は読むだけ。
  - 既存セーブの基準取り直し：`Engine.ensureTutorialBaselineForLoadedSave(state:)`（段 3・4 で基準値が無いときだけ現在値で記録）を足し、`GameStore.init` で `state` に入れる直前に呼ぶ。段 0〜2・5 以後と、記録済みのセーブには触らない。
  - 文言：`MissionText.steps` の段 3 を「律速に装置を置く」、段 4 を「レールを延ばす」に替えた。GoalCard のミッション一覧に、段 3・4 のあいだだけ「空き地に置くとレールも引かれる」の 1 行を足した。
- 完成ラインで始める仕様、S1 の変更（Catalog の研究・ノード、Engine の nodeUnlockKeys・ロック理由）は変えていない。

### HeadlessCheck の変更

- K-3：「段 4 は初期状態（ライン成立）で true」を「段 4 は初期状態（新しいレールなし）で false」に改めた。
- K-4：「段 3 は buyAndPlace 後に true」を 2 本に分けた。基準を記録した初期状態から、律速工程の最安機種を `Engine.buy`（自動配置）して true、律速でない `r2OtherModel` を従来と同じ位置へ `buyAndPlace` して false。分割に伴って前提のチェックを 2 本足した（律速機種を購入し自動配置される、律速以外を buyAndPlace できる）。
- 「段 3 は初期状態（totalInvestedYen 0）で false」は期待値・文言とも変えていない（新判定でも基準値が無いので偽）。
- 新規（末尾の「== S2. …」4 節）：
  - ようこそカード：新規（初回は導入カードだけ、encode → decode 後も両方 false で移行告知なし、導入カードを閉じた後は何も出ない）／R1 より前（fixture-v4 で needs true・intro true・didShow false、移行告知だけ、閉じた後は何も出ない）／R1〜(25)（initial を encode して S2 の 2 キーを外したセーブ。didShowMapRebuildNotice が false・true の両方で何も出ない）／告知表示済み（didShowMapRebuildNotice: true で needs キーなし → needs false）。閉じる操作がもう一方のフラグを変えないことも見る。カードの条件と閉じる操作は GameStore と同じ式をチェック側に書いた（GameStore は SwiftUI を読むので動かせない）。
  - 段 3・4：基準値の記録（3 キーに現在値）、基準なしでは偽、記録直後は段 3・4 とも偽、基準値がセーブの往復で残る、WPH だけ上がって投資が増えていなければ段 3 は偽、律速の購入で段 3 が真・レールが増えないので段 4 は偽、問題を出さない空きセルへ `Engine.setRail` で 1 セル敷くと段 4 が真、未接続の装置が残っていれば 1 セル敷いても段 4 は偽。
  - 基準取り直し：段 3・4 で基準のないセーブ（律速購入済み＝旧判定なら段 3 を満たしていた状態）は取り直し、値は起動時点、取り直し直後はその段が偽、記録済みなら取り直さない。段 0・2・5 と fixture-v4 には触らない。
  - LinePlanner（設計 §2.2.5）：初期床で、律速の最安機種を空き地に置いて `LinePlanner.plan` が新設セルを含む計画を返す場所が 1 か所以上あること。その計画レールを buildAndConnect と同じ手順で敷いて `buyAndPlace` すると、段 3・段 4 が両方真になること。
- **コンパイル対象に `FabTycoon/ViewModels/LinePlanner.swift` の追加が必要**（Foundation だけで書かれ、ViewModels の他の型は参照していない）。LinePlanner の節は、失敗で止まっても他の S2 チェックを隠さないよう最後に置いた。
- 上記以外の既存チェックの期待値・判定帯は変えていない。

### 変更ファイル

- `FabTycoon/Models/GameState.swift`
- `FabTycoon/Models/Engine.swift`
- `FabTycoon/ViewModels/GameStore.swift`
- `FabTycoon/Views/ContentView.swift`
- `FabTycoon/Views/FacilitySheets.swift`
- `FabTycoon/Views/GoalStrip.swift`
- `HeadlessCheck/main.swift`
- `design/improvement-log.md`（この節）

### 設計・指示書からの逸脱と判断

- 指示書の節番号が設計書とずれている：指示書の「§2.2.2 の表」「§2.2.2 の 3・4 項」「§2.2.2 の 5 項」（カード）は設計では §2.2.1、指示書の「§2.2.3 の表」（段 3・4）は設計では §2.2.2、設計の §2.2.3 は既存セーブ互換。内容は設計書に従った。
- 設定シートに `onDismiss: presentWelcomeIfNeeded` を足した（ContentView）。設計は「呼び出し元はそのまま」だが、設計 §2.2.1 の表「設定から新規開始 → 導入カード」を満たすには、新規開始で設定シートが閉じたときに出す必要がある。足さなければ次の起動まで出ない。
- `presentWelcomeIfNeeded` の遅延表示に「表示中のカードが無く、おかえりシートも出ていない」条件を足した（2 枚が重ならないため）。
- 基準取り直しは設計では「GameStore の init の末尾」。HeadlessCheck で同じコードを確かめられるよう、本体を Engine の関数にし、GameStore.init は `state` に入れる直前にそれを呼ぶ形にした（動作は同じ）。
- GoalCard の案内 1 行は、出す時期の指定が無いので段 3・4 のあいだだけにした。導入カードの各行のアイコン（`exclamationmark.triangle.fill`・`hammer.fill`・`magnifyingglass`）と見出しのアイコン（`building.2.fill`）は設計に無いので選んだ。文言と合わせて本人の実機判定が要る（設計 §2.2.5）。
- 気づいた点（未対応）：(25) の「戻す」（`undoLastBuild`）はレールを撤去しても `railCellsBuilt` を減らさない。段 3・4 は建設の確定と同じ tick で通るので、通った後に戻しても段は戻らない。ミッションの趣旨からは小さい穴と見て、手を付けていない。

### 検証結果

### S2 検証結果（コーディネーター記入、2026-12-06）

- HeadlessCheck：コンパイル通過（verify/headless-s2。コンパイル対象に FabTycoon/ViewModels/LinePlanner.swift を追加——Foundation のみのファイルで、設計 §2.2.5 の確認に必要）。実行結果は **1028 件 OK・0 FAIL・HEADLESS CHECK PASSED**（verify/run-s2.log）。S1 後 977 件から +51 件（K-3・K-4 の更新を含む S2 新規チェック 4 節）。
- 設計 §2.2.5 の確認が取れた：初期床で律速 D1 を空き地に置く計画（LinePlanner.plan）が存在し、計画レールを敷いた後に D1 を置け、ライン WPH 8.50→10.20・敷設セル 0→2、その 1 回の建設で段3・段4 が両方 true になる。
- View 層の変更（GameStore・ContentView のカード出し分け等）の実コンパイルはこの環境では行えないため、メンバー参照スイープと parse は最終段でまとめて実施する。実機でのカード表示は未判定。

---

## S3 リテンション最低限

- 実施：2026-12-06、Claude Code（`claude-opus-5-5`）。指示書 `BRIEF-s3.md`、設計の正本は `design/improvement-plan-2026-12-06.md` §2.3。
- このセッションでは Swift ツールチェーンが使えず（`swiftc` が PATH に無い）、コンパイルも HeadlessCheck の実行もしていない。

### 実装内容

- ローカル通知（設計 §2.3.1）
  - 新規 `FabTycoon/ViewModels/NotificationScheduler.swift`（`import UserNotifications`、enum の static 関数）。関数は設計どおり `requestAuthorization(completion:)`・`scheduleResearchCompletion(name:at:)`・`cancelResearchCompletion()`・`scheduleOfflineCap(at:)`・`cancelOfflineCap()`・`cancelAll()`。識別子は `research.complete` と `offline.cap`。予約は `UNTimeIntervalNotificationTrigger`（発火時刻 − 現在。0 以下なら予約しない）。取り消しは予約中・配信済みの両方を消す。delegate は置かない。設定の読み出し `isEnabled`（`UserDefaults.standard.bool(forKey: "notificationsEnabled")`）も持つ。
  - 文言は設計の【案】どおり：「研究「◯◯」が完了しました」「放置で進む時間の上限（◯時間）に達しました」。時間数は `scheduleOfflineCap(at:)` の発火時刻までの秒数から出す（呼び出し側は `Date() + offlineCapSeconds` を渡すので上限の時間と一致する）。
  - GameStore の接続：`startResearch` 成功時と `init` の末尾で `rescheduleResearchNotification()`（進行中の研究の `inProgressStartedAt + durationSeconds` で予約。設定がオフなら何もしない）。`settleResearchIfDue` が id を返したら（`init`・`step`・`handleScenePhase(.active)` の 3 か所）`cancelResearchCompletion()`。`.background` で `derived.lineWPH > 0` かつ設定オンなら `scheduleOfflineCap(at: Date() + Engine.offlineCapSeconds(state:))`。`.active` と `init` で `cancelOfflineCap()`。`resetGame` で `cancelAll()`。
  - 設定画面（`SettingsView`）に「通知」セクションとトグル「研究完了・放置上限を知らせる」（`@AppStorage("notificationsEnabled")`、既定 false）。オンにした時だけ許可を求め、断られたらオフに戻して脚注「iOS の設定アプリで通知を許可してください」を出す。許可されたら進行中の研究を予約する。オフで `cancelAll()`。
  - pbxproj：`A10000000000000000000030`（PBXFileReference）・`B10000000000000000000030`（PBXBuildFile、Sources）を、ViewModels グループと Sources ビルドフェーズに LinePlanner.swift の直後で足した。Frameworks フェーズと Info.plist は変えていない。
- おかえりシートの拡張（設計 §2.3.2）
  - `OfflineReport` に `lineJammed: Bool = false`・`yieldBefore: Double = 0`・`yieldAfter: Double = 0`・`completedResearchId: String? = nil` を足した。
  - `Engine.offlineProgress` が advance の前後で `derived(state:).lineYield` を取り、`lineJammed` を渡す。`GameStore.advanceOffline` は `Engine.offlineProgress` を呼ぶだけにした（詰め替えは 1 か所）。
  - GameStore の `init`・`handleScenePhase(.active)` で、`settleResearchIfDue` の戻り値を報告の `completedResearchId` に入れる。
  - ContentView のおかえりシートに、赤い行「不在中にラインが止まっていた」、「歩留まり ◯% → ◯%」（差 0.1pt 未満は出さない）、「研究「◯◯」が完了」の 3 行を足した。復帰時点の問題の赤い行（見る）は残した。576 行のコメントを直した。
- オフライン研究 4 件（設計 §2.3.3）：`night_shift`・`lights_out`・`offline_cap_2`・`offline_cap_3` を系統「運用」の `offline_cap_1` の後に足した。数値は設計の表どおり。効果文は「オフライン効率 +20%」「オフライン上限 +3時間」、学習テキストは新しく書いた。既存 2 件と `baseOfflineCapSeconds`・`baseOfflineEfficiency` は変えていない。
- M-3（設計 §2.3.4）：`OfflineProgress.advance` の SimCore 準備部に、tick と同じく発生中の異常（`excursionToolId`・`excursionDefectMultiplier`、無ければ nil・1）と排出モード（`releasesEnabled = pendingNodeId == nil`）を入れた。`!sim.releasesEnabled && sim.lots.isEmpty` なら `jammed = false`、外挿の条件に `sim.releasesEnabled` を足した。冒頭と末尾のコメントを「新規の異常は発生しない。発生中の異常は反映する」に直した。`activeExcursion` は書き換えない。
- M-4（設計 §2.3.5）：`Engine.completeNodeSwitch` の末尾と `Engine.switchProduct` の `currentProductId` 代入の後に `state.market.recentAvgPriceYen = derived(state: state).currentPriceYen` を足した。
- PrivacyInfo.xcprivacy（設計 §2.3.6）：`FabTycoon/PrivacyInfo.xcprivacy` を設計の内容どおりに新規作成した。pbxproj に `A10000000000000000000031`（`lastKnownFileType = text.xml`）・`B10000000000000000000031`（in Resources）を足し、FabTycoon グループ（Assets.xcassets の後）と Resources ビルドフェーズ `F10000000000000000000003` に入れた。
- C-1 参考計測（設計 §2.3.7）：`HeadlessCheck/LifetimeProbe/main.swift` に `--offline-timing` を足した。①新規ゲーム＋全研究、②R3 の性能用レイアウト（main.swift の組み立てを写し、ウォームアップ 400 tick）＋全研究で、`OfflineProgress.advance(43_200 秒)` を 3 回ずつ `ContinuousClock` で測り、最小・中央値・各回を出す。結果は `--out`（既定 `verify/lifetime`）の `offline-timing.md` にも書き、「この VM（Linux）の値で、実機の値ではない」と明記する。ウォームアップ中の異常・市場イベントは乱数を 0.999999 に固定して止めた。

### HeadlessCheck の変更

- K-1（S3 分）：「研究は17項目」「効果系の研究は12項目」を 21・16 に、解放 5 はそのまま。同じ棚卸しの費用・所要時間の合計（S1 が K-1 として足したチェック）も、設計 §2.3.3 の表の 1,653億円・84,780秒に更新した。
- 新規（末尾の「== S3. …」6 節）：
  - オフライン研究 4 件：費用・所要時間・前提・効果・系統が設計の表どおり。基礎値と既存 2 件の数値が変わっていない。
  - 段階値：既存 2 件で 0.6・21,600、night_shift・offline_cap_2 まで 0.8・32,400、6 件全部で 1.0・43,200（効率は浮動小数の足し算なので 1e-9 の誤差を許す）。50,000 秒の不在は 43,200 秒で頭打ち、効率適用後も 43,200 秒。
  - おかえり報告：定常ライン（P3 の base）で `lineJammed` が false、寸断ライン（P3 と同じ作り方）で true、どちらも `SimOfflineReport` と一致。投入・純収入も一致。`completedResearchId` は Engine 側では nil。新規ゲームで `yieldBefore`／`yieldAfter` が前後の `derived.lineYield` と一致し、後 ≥ 前。
  - M-3 排出：排出予約中のオフラインで投入 0、仕掛かりが流し切られ、`lineJammed == false`、外挿 0（予算 30,000 で外挿区間がある条件にして確かめる）。オフライン中は切替を確定せず、復帰後の 1 tick で 14nm に確定する。
  - M-3 異常：異常発生中は異常なしの同じ状態より純収入・良品チップが少ない。`activeExcursion` は前後で同じ、異常なしの状態では新規に発生しない。
  - M-4：14nm への即時切替・製品切替・排出完了による切替の直後に、`recentAvgPriceYen == derived.currentPriceYen`。
  - 未来モデル：21 件の研究を全部終えても、未来モデルは L4・D3・E3・Q3・P3 のままで理由は「次のアップデートで追加」の 1 行。5nm はプレイできない。
- 上記以外の既存チェックの期待値・判定帯は変えていない。

### 変更ファイル

- `FabTycoon/ViewModels/NotificationScheduler.swift`（新規）
- `FabTycoon/PrivacyInfo.xcprivacy`（新規）
- `FabTycoon.xcodeproj/project.pbxproj`
- `FabTycoon/Models/Engine.swift`
- `FabTycoon/Models/OfflineProgress.swift`
- `FabTycoon/Models/Catalog.swift`
- `FabTycoon/ViewModels/GameStore.swift`
- `FabTycoon/Views/ContentView.swift`
- `HeadlessCheck/main.swift`
- `HeadlessCheck/LifetimeProbe/main.swift`
- `design/improvement-log.md`（この節）

### 設計・指示書からの逸脱と判断

- 指示書の節番号が設計書と 1 つずれている（指示書の §2.3.2 API＝設計 §2.3.1、§2.3.4 おかえり＝設計 §2.3.2、§2.3.5 研究表＝設計 §2.3.3、§2.3.6 M-3／M-4＝設計 §2.3.4・§2.3.5、§2.3.7 PrivacyInfo＝設計 §2.3.6、§2.3.8 C-1＝設計 §2.3.7）。内容は設計書に従った。
- 指示書は `yieldBefore: Double?`・`yieldAfter: Double?`（Optional）だが、設計書の `Double = 0` に従った。
- K-1 の範囲：指示書・設計書の K-1 は件数 3 本だが、S1 で K-1 として足した費用・所要時間の合計 2 本も研究追加で必ず値が変わるため、同じ K-1 の扱いで更新した（コーディネーター判断の K-1「設計書の研究総量表と一致することを併せて確認する」に基づく）。
- 放置上限の通知の取り消しを、設計の `.active` に加えて `GameStore.init` でも行う。アプリが終了されていた場合、起動時には `onChange(of: scenePhase)` が `.active` を送らないため。研究完了通知の取り消しも、精算の 3 か所すべてで行う。
- おかえりシートの詰まりの行は、設計の「不在中にラインが止まっていた」だけを文言にした（設計の「（後半は売上なし）」は意味の説明と読んだ）。行のアイコン（`exclamationmark.octagon.fill`・`chart.line.uptrend.xyaxis`・`flask.fill`）は設計に無いので選んだ。シートは `.presentationDetents([.medium])` のままで、3 行が全部出た時に収まるかは実機で見る必要がある。
- 設定のトグルは、オンにした時点でいったんオンにし、許可されなければオフに戻す。設定画面の「通知」セクションには見出し「通知」を付けた（既存のセクションは見出しなし）。
- 新しい研究 4 件の学習テキストと効果文は設計に無いので書いた。文言は本人の確認が要る。

### 検証結果

### S3 検証結果（コーディネーター記入、2026-12-06）

- HeadlessCheck：コンパイル通過（verify/headless-s3）。実行結果は **1144 件 OK・0 FAIL・HEADLESS CHECK PASSED**（verify/run-s3.log）。S2 後 1028 件から +116 件。
- K-1（S3 分）の適用：研究件数 21・効果つき 16・解放 5 へ更新。あわせて S1 で追加した研究総量チェック（費用合計・所要時間合計）も 1,653 億円・84,780 秒へ更新した。これは研究追加に必然的に伴う総量の追随であり、判定帯の緩和ではない（セッション側の判断根拠も妥当と確認）。
- 測定バッチの打ち切り（コーディネーター判断）：ベースライン測定は標準型シード 1・2 の 2 本で確定とする（当初計画は 2 型×3 シード）。理由は、2 本とも結論が同じ（天井未到達・詰まりと移行滞留による停滞）で、追加のシードは結論を変えないことと、実行時間の制約。S1 段階だけの寿命実測は、S2・S3 の変更が同じファイルに入った後では単独で再現できないため行わず、改善後の測定は全ステージ完了後に標準型で実施し、S1 の到達可能性は HeadlessCheck の S1 節（7nm 到達・EUV 導入・高性能チップ解禁の実証）で担保する。

### 運用メモ（コーディネーター記入、2026-12-06 19:06 JST）

- S4 実装セッションの初回起動が Claude Code の 5 時間枠上限で失敗した（"You've hit your 5-hour limit · resets 11:40am (UTC)"＝20:40 JST）。上限は失敗ではないため、リセット後に同じ BRIEF-s4.md で再実行する。S1〜S3 のセッションは上限前に完了している。

### C-1 参考計測（コーディネーター記入、2026-12-06、S3 時点のコード）

プローブの `--offline-timing` で計測（verify/lifetime/offline-timing-s3.log、詳細は verify/lifetime/offline-timing.md）。**この VM（Linux）の参考値で、実機の値ではない。**

- 新規ゲーム＋全研究完了の状態で `OfflineProgress.advance(43,200 秒)`（上限 12 時間・効率 100%）：中央値 **16.2 秒**（最小 13.4 秒）。
- R3 性能レイアウト（区画 9・レール 404 セル・配置 60 台・ロット 82）＋全研究：中央値 **88.9 秒**（最小 84.0 秒）。
- 本シミュレーション区間は 120,000 分（上限ステップ）で頭打ちになり、残りは外挿。終盤レイアウトではオフライン精算 1 回の計算量が大きい。実機での計測は申し送り（この値をもって実機が同程度とは言えないが、無視できる小ささではない）。

## S4 歩留まりの戦いを遊びに

- 実施：2026-12-06、Claude Code（`claude-opus-5-5`）。指示書 `BRIEF-s4.md`、設計の正本は `design/improvement-plan-2026-12-06.md` §2.4。
- このセッションでも Swift ツールチェーンが使えず（`swiftc` が PATH に無い）、コンパイルも HeadlessCheck の実行もしていない。M-2 の実測値は未取得（下の「M-2 の許容幅」）。

### 実装内容

- 異常の頻度（設計 §2.4.1）：`Engine.excursionMeanIntervalGameHours` 1,500 → 900、`excursionCooldownGameHours` 900 → 600。`excursionGraceGameHours` は 240 のまま。新設の定数 `guidedExcursionEarliestGameHours = 60`・`guidedExcursionFallbackGameHours = 200`。
- 導入の異常（設計 §2.4.2）
  - `Stats.guidedExcursionDone: Bool`（既定 false）。`Stats.init(from:)` でキーが無ければ **true**（`tutorialStep ?? 5` と同じ番兵の作法）。`GameState.initial()` は `Stats()` なので false。
  - `Engine.maybeStartExcursion` の先頭で `startGuidedExcursionIfDue` を呼ぶ。条件は `!guidedExcursionDone`・`activeExcursion == nil`・`derived.lineWPH > 0`、かつ（`tutorialStep >= 5` で `gameHoursElapsed >= 60`、または `tutorialStep >= 1` で `>= 200`）。抽選（`p` との比較）とグレースは見ない。原因工程・原因装置の選び方は通常の抽選と共通の `startExcursionUniformly` に切り出した（乱数の消費順は従来どおり：工程 → 装置）。候補が無ければ発生させず、`guidedExcursionDone` も立てない（次の tick で再挑戦）。
  - 呼び出し位置は従来の `maybeStartExcursion` と同じ（プレイ中の tick だけ。frozenPrice の tick・オフラインでは呼ばない）。
  - 既存チェックへの影響：`GameState.initial()` は `tutorialStep == 0` なので確定発生の条件に入らない。fixture-v4 などキーの無いセーブは true なので起きない。
- L-4 候補の窓（設計 §2.4.3）：`Engine.excursionCandidates` を、工程順に並べた母集団で原因を含む連続窓を選ぶ方式に変えた。シードは新設の `Engine.excursionCandidateSeed`（`Int(startedAtGameHours.rounded())` ＋ `causeToolId?.uuid.0`。`hashValue` は使わない）。段ごとに `lo' = max(s, ci − count' + 1)`・`hi' = min(ci, s + count − count')`、`s' = lo' + seed % (hi' − lo' + 1)` で前の窓の内側に絞る。ヒント 0 段は全工程、件数は従来どおり（Q1：3→2→1、Q2：2→1→1、Q3：1）。件数が母集団より大きい時は母集団の数で頭打ち。
- L-5（設計 §2.4.4）：`Engine.bestInspectionGrade` で `unconnectedToolIds` の装置を除いた。
- M-2（設計 §2.4.5）
  - `Lot.excursionGoodFraction: Double = 1.0` を追加。`extension Lot` に `init(from:)` を置き、キーが無ければ 1.0。
  - Simulation の処理完了時：`fBase`（通常の欠陥）を `goodFraction` に、異常の装置なら `fExc / fBase` を `excursionGoodFraction` に、それぞれ `pow(…, 1/passes)` で積む。両者の積は従来の `goodFraction` と同じ値。
  - 精算：`rawYield = 1 − ((1 − g) × scale + g × (1 − e))`。e = 1 なら `1 − (1 − g) × scale` と同値。
  - `Engine.lotInspectionDefectRate`：`(1 − goodFraction × excursionGoodFraction) × 検出率`。
  - 対策費の式・異常の効果量・grace・schemaVersion は変えていない。

### HeadlessCheck の変更

- 既存チェックの期待値・判定帯は変えていない。
- 新規（末尾の「== S4. …」6 節）。節の頭で `excursionRandomUnit`・`eventRandomUnit` を 0.999999 に固定し、節の終わりで戻す。
  - 頻度の定数：900・600・240、導入の異常 60・200。
  - 導入の異常：新規は false（往復しても false）、fixture-v4 は true でロットの e は 1。段 5 で 59 ゲーム時間は起きず、60 を過ぎると起きる（発生時刻 60、原因装置あり、グレース 240 を待たない）。解消後 100 ゲーム時間でも再発しない。段 1 で 199 は起きず、200 を過ぎると起きる。段 0 は 300 ゲーム時間でも起きない。キーを外したセーブは true で読まれ、段 5・100 ゲーム時間でも起きない。
  - L-4：7 工程 × 発生時刻 12 通りで、候補が 7→3→2→1、どの段も前の段の部分集合で原因を含む。3 候補で原因が左端・右端にもなる、2 候補で上流側・下流側の両方になる。ヒント 1 段の候補とシードがセーブ往復で一致し、シードが「発生時刻（四捨五入）＋原因装置 id の先頭バイト」。
  - L-5：14nm で未接続の位置に置いた Q2 だけならグレード 1、`Engine.buy`（接続済み）の Q2 ならグレード 2。未接続になる置き場所が見つからない時はチェックを省いて出力する（R2 の fn.unconnected と同じ扱い）。
  - M-2：n28 を W = 30,000（学習スケール約 0.17）にして成膜に異常を起こし、対照と 100 tick 流してから 160 tick（48,000 ゲーム分）の完了ロットの平均歩留まりを比べる。実損（対照 − 異常あり）÷ 派生値 `excursionYieldLoss` の比を **暫定帯 0.75〜1.25** で判定し、実測値・派生値・学習スケールを出力する。異常なしのラインの仕掛かりロットは e が全部 1、原因装置を通ったロットだけ e < 1、LotProgress の良品率と推定不良率が g × e で出ること。
  - Lot の decode：e = 0.8 の往復が一致、`excursionGoodFraction` キーを外したロットは 1.0 で読める。

### 変更ファイル

- `FabTycoon/Models/Engine.swift`
- `FabTycoon/Models/Simulation.swift`
- `FabTycoon/Models/GameState.swift`
- `HeadlessCheck/main.swift`
- `design/improvement-log.md`（この節）

### 設計・指示書からの逸脱と判断

- 指示書の節番号が設計書と 1 つずれている（指示書の「設計 §2.4.3（導入の異常）」＝設計 §2.4.2、「§2.4.4（候補のランダム化）」＝設計 §2.4.3）。内容は設計書に従った。
- `Lot.init(from:)`：設計・指示書は「全キーを decodeIfPresent」だが、既定値の無いキー（id・nodeId・productId・lithoClass・location・releasedAtGameMin・learningWafersAtRelease）は値を作れないので `decode` のままにした。既定値のあるキーは decodeIfPresent（従来の synthesized より受け入れが広いだけで、既存セーブの読み方は変わらない）。
- `LotProgress.expectedGoodFraction`（ロットカードの「良品率」）も `goodFraction × excursionGoodFraction` にした。設計の変更表には無いが、分離後に `goodFraction` だけを出すと異常の悪化がカードから消えるため、分離前と同じ値を保った。
- M-2 の許容幅：指示書は「実測を見て決める」だが、このセッションでは実行できないため暫定帯 0.75〜1.25 を置いた。根拠は、異常の装置が 1 台（容量シェア 1）なら比はほぼ 1 になる見込みで、旧精算式なら学習スケール（約 0.17）近くまで下がるので区別できること。コーディネーターの初回実行の値を見て帯を決め直してほしい。
- 設計 §3.1 の View スイープにある「導入の異常のチップ」は、§2.4 に UI の変更が無いので新しい View は作っていない（通常の異常と同じ表示で出る）。
- K-14（`Stats` の decode を `Stats()` と比べるチェック）は grep で見つからなかった。

### 検証結果

### S4 検証結果（コーディネーター記入、2026-12-06）

- HeadlessCheck：コンパイル通過（verify/headless-s4）。実行結果は **1190 件 OK・0 FAIL・HEADLESS CHECK PASSED**（verify/run-s4.log）。S3 後 1144 件から +46 件（S4 新規チェック 6 節）。既存チェックの期待値・判定帯の変更は無し。
- M-2 の実測（S4 節の print）：異常ありの平均歩留まり 0.8781・対照 0.9490、実損 7.098pt に対し派生値 excursionYieldLoss は 7.351pt、**実損／派生値 = 0.966**（学習スケール 0.168 の条件。旧精算式なら比は約 0.17 まで下がる）。影響表示と精算がほぼ一致するようになった。
- コーディネーター判断 K-7：M-2 整合チェックの許容帯は暫定の **0.75〜1.25 を正式値とする**。根拠：実測 0.966 が帯の中央寄りにあり、旧式の値（約 0.17）は帯の外にあるため、新旧の区別というチェックの目的を満たす。帯を実測に合わせて狭めることはしない（将来の正当なバランス変更を縛るため）。
- L-4 の実測：84 通りの組み合わせで、3 候補での原因の位置は [0, 1, 2] の全てに分布し、2 候補では [0, 1]。固定位置ではなくなった。
- 導入の異常：段 5 では 59 ゲーム時間時点で発生せず（境界 60 の内側）、段 0 では 300 ゲーム時間でも発生しないことを確認（既存チェック・既存セーブへの非干渉）。

## 最終検証（コーディネーター記入、2026-12-06）

- 全 Swift ファイル parse：38 ファイル・失敗 0（FabTycoon/ と HeadlessCheck/ の全 .swift）。
- pbxproj 全数照合：ファイル参照 37 件のうち実在しないものは製品参照 FabTycoon.app のみ（正常）。S3 で追加した NotificationScheduler.swift（...30）と PrivacyInfo.xcprivacy（...31）は、ファイル参照・ビルドファイル・グループ・フェーズ（Sources／Resources）すべてに正しく登録されている。
- メンバー参照スイープ（View 層→GameStore／NotificationScheduler／GameState の新規フィールド）：ビルド対象ファイルでは不一致 0。負テスト（存在しないメンバー名）で検出できることも確認した。唯一の不一致は FieldNoteToast.swift／MarketEventToast.swift 内の参照だが、この 2 ファイルは本線（25）時点から pbxproj 未登録でビルド対象外の残置ファイルであり、本トラックの変更ではない（申し送りに記載）。
- 既存セーブ互換：fixture-v4 が S1〜S4 の全変更後も読めることを HeadlessCheck の S1 節で確認済み。Lot の decode 互換（excursionGoodFraction キー無し→1.0）も S4 節で確認済み。

### 寿命実測：改善後（全ステージ完了後、コーディネーター記入）

- 測定：probe-final-bin（S1〜S4 適用後の Models でビルド）、標準型・シード 1・14 日。結果ファイルは verify/lifetime/final-standard-1.result。
- 結果：**14nm 到達 35.7 時間**（ベースラインのシード 2 は 59.7 時間、シード 1 は未到達）。しかしその後は詰まりの繰り返しで資金が貯まらず、unlock_7nm（150 億円）に届かないまま **63.3 時間で停滞**（最後の前進 39.3 時間）。研究は 3/21、7nm・L3 には未到達、天井未到達。
- 解釈：コンテンツの天井は S1 で正しく伸びた（到達可能性は HeadlessCheck の S1 節で実証済み）。しかしスクリプトプレイヤーの実測では、**寿命を決めているのはコンテンツ量ではなく、ライン拡張で起きる恒常デッドロック**である。詰まり回復（買った装置を外す）を使い果たすと生産が恒常的に止まり、研究費が貯まらない。ベースライン（研究 10 件）でも同じ構造で、天井到達は 2 本とも未達だった。
- つまり「新規ゲームから天井までの想定プレイ時間」は、現行の搬送仕様のままでは有限の値として測れない（天井の手前でラインが死ぬ）。天井までの設計上の所要量は、研究総量 21 件・1,653 億円・直列 84,780 秒（23 時間 33 分）＋ノード移行 2 回＋学習飽和であり、デッドロックが解消されれば放置込み 1 週間以上の物差し（設計 §2.1.6）に届く見込みだが、これは実測ではなく設計値である。デッドロックの修正は本トラックの範囲外として申し送る（下記）。

## 申し送り（本トラックで扱わなかったこと・残課題）

1. **ライン拡張で起きる恒常デッドロック（最重要）**：ゲーム自身が勧める律速増設（自動配置）でラインを伸ばすと、約60〜90分のプレイでロット完了が恒常的に0になり、画面には問題として出ない（layoutProblems は空）。装置を外すと回復する。寿命実測の前後とも、天井到達を阻んだ主因はこれ。SimCore の搬送・経路まわりの修正は、886件の判定帯と調整済みの運転点（WIP上限）に直結するため本トラックでは手を付けていない。専用トラックでの対応を推奨する（再現手順は verify/diag2〜diag6、診断の記録は本ログの S1a 節）。
2. **ノード移行の滞留**：移行要求後の排出（drain）中にラインが詰まると、移行が完了せず生産が止まったままになるケースが測定で見られた（ベースライン シード1）。デッドロックと同根の可能性が高い。
3. **C-1（オフライン精算の計算量）**：VM 参考値で最大 88.9 秒（R3 レイアウト・全研究・12 時間分）。実機計測は未実施。実機でメインスレッド同期実行のままなら、終盤セーブの復帰時に体感できる重さになりうる。
4. **View 層の実コンパイルと実機確認は未実施**：NotificationScheduler.swift（UserNotifications）はこの環境で型コンパイルできず、parse とメンバー参照スイープまでの確認。通知の発火・許可ダイアログ・おかえりシートの3行表示（.medium で収まるか）・導入カードの表示は実機未判定。Codemagic ビルドでの確認が必要。
5. **文言の本人確認**：S1〜S4 で新規に書いた研究の効果文・学習テキスト、導入カードの文言、段3・4 の案内文は実装セッションが既存の書き方に倣って作成したもので、本人の確認待ち。
6. **残置ファイル**：FieldNoteToast.swift／MarketEventToast.swift は本線時点から pbxproj 未登録のまま残っている（ビルド対象外）。本トラックでは触れていない。
7. **寿命実測の本数**：当初計画（2型×5シード等）から削減し、ベースライン標準2本・改善後標準1本で確定した（理由は各節に記録）。放置型の改善前後比較は未実施。
8. 収益化の意思決定3件と 1.0 の範囲決定は本人の判断事項として未決のまま（条件9）。

## 擬似佐事レビュー（シボ）の判定と対応（2026-12-06）

- 予測ファイル：~/workspace/projects/persona-review/predictions/2026-12-06-fab-tycoon-trackimp.md（事前登録済み）。レビュアーは独立セッション、モデル実 ID は `claude-opus-5-5`（PERSONA.md §5 の運用どおり、現行の本人指示で Opus 優先）。
- **予測 verdict：却下**（(26) 候補として。確度は中。見込みの割れ：合格 1：条件付き 4：却下 5）。本人が言いそうな一言：「いや、ライン伸ばしたら止まるって一番あかんやつやん。7nm 足したって、そこまで行かれへんのやったら意味ないで」
- 却下の主因：(1) A4——ライン拡張で起きる恒常デッドロックが見つかったのに直っていない（しかも画面に何も出ない）。(2) その欠陥のせいで、看板である 7nm 拡張が実際のプレイでは届かず、寿命が「測れない」で終わっている。(3) A1・弱点 7——導入カード・通知・おかえりシートは View 層が未コンパイルで画面が 1 枚もなく、数値の改善を体感の改善に読み替えられない。
- 通る側の評価：条件 3（導入）・4（リテンション、特に通知がオプトイン式であること）・5（歩留まりの遊び）は筋が良い。未達を隠さず書いたログ自体も信頼材料として挙げられた。
- 直し案の中心：デッドロック専用トラックを最優先にし、方式は本人に選んでもらう——案 A：循環待ちの検出と解消（886 件の判定帯に触れるため事前の許可が要る）。案 B：自由なレール搬送をやめて方式ごと置き換える。直したら寿命を測り直して 7nm 到達を実測で確かめる。つなぎとして詰まりを画面に出す。あわせて、本人に渡す前に View 層のコンパイルを通して画面 3 枚を撮ること、C-1 の実機計測。
- **コーディネーターの対応**：却下の理由箇所（デッドロックの修正）は、本トラックの範囲外として設計段階から切り分け・申し送り済みの事項であり、修正には本人の方式判断（案 A／案 B）と判定帯変更の許可が要るため、本トラックでは直さず、親へ上げる。S1〜S4 の実装と検証は完了しており、この判定は「(26) として今出すな」という出荷可否の予測として受け取る。

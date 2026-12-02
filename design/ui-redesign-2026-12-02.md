# Fab Tycoon UI 再設計書（2026-12-02）

- 対象：`FabTycoon/Views/` 全ファイルと `FabTycoon/ViewModels/GameStore.swift`。
- 発端：ビルド (22) の実機判定「UIがクソすぎるな。文字めっちゃ多いし。スマホで到底できるゲームじゃない」。
- 性質：設計のみ。コードは変更していない。この文書だけで実装できる粒度で書く。
- 前提：Models（シミュレーション・バランス・セーブ形式、schemaVersion 4）は 1 行も変えない。本設計で Models に足す必要があるプロパティは 0 件（§7.4）。
- 根拠の書き方：【コード】は実コードで確認した事実（ファイル:行）、【未判定】は実機でしか決まらない点。

---

## 0. 結論

判定の中身は 3 つに分かれる。それぞれに 1 つずつ構造で答える。

| 判定 | 原因（コード） | 答え |
|---|---|---|
| 文字が多い | 文で説明している。Views に句点つきの文を含む行が 40 行ある（BuildDrawer 5、ContentView 4、FacilitySheets 12、ToolCard 7、StatsView 5、MapScene 3、LotCard 2、RailCard 2） | ゲーム画面から文をなくす。残すのはラベル・数値・アイコン。文字数 −66%（§2） |
| スマホでできない | 研究・製品・ノード・販売・補助金・ミッションがすべて List 形式のシートの中。ボタンは `controlSize(.small)` と 36pt 高。HUD のボタンは画面上端 | 主要操作をマップ下部のカードとチップへ移す。操作部品はすべて 44pt 以上、画面下部に置く（§1・§3） |
| 何をすればいいか見えない | 歩留まり・在庫は HUD に無い。ミッションと目標は事務所シートの中だけ | HUD を 2 段にして歩留まり・在庫・問題を常時表示。目標は HUD 直下に常時表示。次にできる操作はドック上のチップで出す（§3.1〜§3.4） |

---

## 1. 全体方針（情報設計の骨格）

### 1.1 三層に分ける

| 層 | 何を置くか | 出し方 |
|---|---|---|
| A 常時表示 | 所持金、収入/分、WPH、歩留まり、在庫、問題の件数、いまの目標、ドック | HUD（上）、目標ストリップ（HUD 直下）、ドック（下） |
| B タップで出す | 対象ごとの数値と操作（装置、FOUP、レール、ストッカー、投入口、出荷口、研究棟、補助金、問題、建設） | 下部カード（自前オーバーレイ）。同時に 1 枚 |
| C 詳細に沈める | 統計、内訳、損益、目標一覧、製品比較、図鑑、現場ノート、設定 | シート（事務所・資料室・設定）。開かなくてもゲームは回る |

操作の置き場所の原則：**B 層で完結させる**。C 層に残る操作は「設定の新規開始」だけにする。

### 1.2 画面レイアウト（iPhone 縦）

```
┌────────────────────────────────────┐
│ HUD 1段目  12.3億円  +85万円/分   📣12  ⚠2 │ 64pt（2段）
│ HUD 2段目  ⏱8.3    ✓92.4%    📦▮▮▯ 61% │
├────────────────────────────────────┤
│ 🚩 赤い装置をタップ  ●●○○○            │ 目標ストリップ 40pt（常時）
│ 📝 増やしても速くならない工程がある        │ バナー 36pt（出ている間だけ）
│                                    │
│            マップ（全面）               │
│                                    │
│                    [📦+320万] [¥] [🧪] │ クイックチップ 44pt（最大3、右寄せ）
│ ┌──── 下部カード（B層。出ている間だけ） ────┐ │
│ └────────────────────────────────┘ │
├────────────────────────────────────┤
│  🔨建設    ⚠問題    💼経営    📚資料    │ ドック 64pt
└────────────────────────────────────┘
```

- 上半分（HUD・目標・バナー）は**見るだけ**の領域。タップできる物もあるが、どれもタップしなくてゲームが進む。
- 下半分（チップ・カード・ドック）が**操作**の領域。主要操作の最初のタップから確定まで、指は画面下 45% から出ない。
- 配置中（ゴースト表示中）とレールモード中は、ドックの位置を専用バーに置き換える（§3.10）。

### 1.3 文言の規則（全画面共通）

1. ゲーム画面（§2.2 の区分 G）のリテラルに句点「。」を含めない。文で説明したくなったら、数値の前後（`8.3→10.1`）、色、アイコン、マップ上の現象に置き換える。
2. 画面に出るラベルは 1 件 12 字以内。ボタンは 6 字以内。
3. 押せない理由は、押せない部品をタップした時だけ 1 行で出す（常時は鍵アイコンか赤い価格だけ）。Engine が返す理由の文字列（`researchBlockReason`、`productBlockReasons`、`lockReasons`、`subsidyBlockReason`、`nodeSwitchWarnings`、`toolPlacementError`）はそのまま使ってよいが、`lineLimit(2)` で出す。
4. 単位は数値の後ろに付ける（`8.3`＋アイコン、`92.4%`、`12.3億円`）。「〜です」「〜しましょう」は書かない。
5. アイコンだけの部品には必ず `accessibilityLabel` を付ける（これは削減対象に数えるが、削らない。§2.3）。
6. `Engine.advisorMessage` と `LayoutProblem.message` は画面に出さない（どちらも文。役割は §3.3 のチップと §3.7 の行が引き継ぐ）。関数自体は Models に残す。

---

## 2. 文字量の削減目標

### 2.1 ベースライン（機械計測、変更前）

Views 内の日本語文字列リテラル：543 件／延べ 11,370 字。
FacilitySheets 126 件/2,360 字、StatsView 122/2,389、ToolCard 90/2,142、MapScene 49/1,084、ContentView 44/956、BuildDrawer 35/811。残り 7 ファイル（HUD・Dock・ProblemsPopover・LotCard・RailCard・FieldNoteToast・MarketEventToast）は差し引きで 77 件/1,628 字。

### 2.2 目標

| 区分 | 対象ファイル | 目標 |
|---|---|---|
| 全体 | Views 全部 | **350 件以下／3,800 字以下**（件数 −35%、文字数 −66%） |
| G ゲーム画面 | HUD、Dock、GoalStrip、QuickActionChips、BannerView、MapCard、ManageCard、EntryCard、ShippingCard、ResearchCard、SubsidyCard、DefectCard、BuildDrawer、ToolCard、ProblemsPopover、LotCard、RailCard、MapScene、ContentView | 230 件以下／1,750 字以下。句点を含むリテラル 0 件（SubsidyCard の解説 1 件だけ例外、§2.3） |
| D 詳細・資料 | StatsView（事務所・製品・図鑑）、FacilitySheets（資料室・ようこそ） | 125 件以下／2,050 字以下 |

件数より文字数の減りが大きいのは、消すのが文（1 件 40〜170 字）で、残るのがラベル（1 件 2〜8 字）だからである。

### 2.3 線引き（減らす物・減らさない物）

- **減らす**：UI 側の説明文、案内文、重複ラベル、同じ数値の言い換え、シート内の脚注。
- **減らさない（Models 側）**：現場ノート 16 件、図鑑 68 件、マイルストーンの学習ノート 21 件、研究の `learningText`、製品の `description`、歩留まり異常の症状・ヒント・学習ノート。もともと Views のリテラルではないので計測にも入っていない。
- **減らさない（Views 内にある学習本文）**：次の 5 件は UI リテラルだが中身は学習コンテンツなので、文面を変えずに置き場所だけ移す。計測では区分 D に入れる（補助金の解説だけ G の SubsidyCard に置く）。

| 学習本文 | いまの場所 | 移す先 |
|---|---|---|
| 国庫補助金の解説（JASM・Rapidus） | StatsView.swift:278 | SubsidyCard の `book` ボタンで開く折りたたみ |
| リトルの法則の読み方 2 文 | FacilitySheets.swift:478・483 | 資料室「いまのライン」節 |
| 歩留まりの学習の脚注 | FacilitySheets.swift:582 | 事務所「歩留まり」節の脚注 |
| ノード移行時の学習の説明 2 文 | FacilitySheets.swift:793-797 | 事務所「歩留まり」節の脚注（移行カードには数値だけ出す） |
| 装置解説の見出し（概要・しくみ・豆知識・代表メーカー） | ToolCard.swift:872-895 | ToolCard の「学ぶ」面（そのまま） |

- **アクセシビリティ用ラベル**：アイコン化で増える。計測に含まれるので、目標値はこれを見込んである（G の 230 件のうち約 60 件と見積もった。実数は実装後の計測で確かめる）。

### 2.4 ファイル別の対応

件/字。新規ファイルは「—」から始まる。右端が、その画面に残す日本語リテラルの上限である。

| ファイル | 現状 | 何を減らすか | 上限 |
|---|---|---|---|
| HUDView | 約 6 行 | 表示文字は「/分」だけにする。ほかは a11y ラベル | 10 件/80 字 |
| DockView | 約 4 行 | ラベル 4 つ（各 2 字） | 6/24 |
| GoalStrip（新） | — | ミッション 5 段の短文（各 9 字以内）。StatsView の見出し＋案内 10 件/約 230 字の置き換え | 10/80 |
| QuickActionChips（新） | — | 表示は数値とアイコンだけ。a11y ラベル 7 種 | 9/50 |
| BannerView（新） | トースト 2 ファイルで約 5 行 | 種別ラベルを廃止（アイコンで区別）。「終了」だけ残す | 6/40 |
| ManageCard（新） | — | タイル名 4 つ＋下段 3 つ | 8/30 |
| EntryCard（新） | FacilitySheets 内 | 排出中の文、ロックの文 2 種、切替ボタンの文、移行方式の脚注 2 文を数値とアイコンへ | 16/110 |
| ShippingCard（新） | FacilitySheets 内 | 歩留まり 4 行と脚注を削除（HUD と事務所にある） | 6/30 |
| ResearchCard（新） | ContentView 内 | 脚注 1 文を削除。「研究を開始する」→「開始」 | 8/40 |
| SubsidyCard（新） | StatsView 内 | 緊急枠の説明 約 100 字 → 9 字。状態文 → アイコン＋数値。解説 1 件は保持 | 7/220（うち解説 約 170） |
| DefectCard（新） | FacilitySheets 内 | 説明 2 文 → 9 字 1 件。見出しを 2〜3 字へ | 12/110 |
| BuildDrawer | 35/811 | レールの説明 4 文、撤去タブ 3 文、案内 3 文、ロック中の文を全廃 | 12/70 |
| ToolCard | 90/2,142 | 展開面の文 6 件、売却確認の長文、全画面段、座標行、注釈つき数値を削除 | 34/260 |
| ProblemsPopover | 約 14 行 | 行の文を「アイコン＋4 字以内＋数値」へ。アドバイザー行を削除 | 10/50 |
| LotCard（MapCardText 含む） | 約 28 行 | 完成の文、赤 FOUP の文、ボタン 2 つの文を削除 | 12/70 |
| RailCard・StockerCard | 約 15 行 | 助言 2 文、空の時の文を削除 | 6/30 |
| MapScene | 49/1,084 | レールバーの説明 2 文、区画アラートの文、エラー文 12 種を短縮 | 26/200 |
| ContentView | 44/956 | 研究（移設）、おかえりの文、アドバイザー吹き出し、施設ショートカット列を削除 | 22/250 |
| StatsView | 122/2,389 | ミッション節・補助金節・異常の案内 2 文を移設。期間損益を 2 列表にして「前期間の〜」4 行を削除 | 95/1,450 |
| FacilitySheets | 126/2,360 | 投入口・出荷口・ノード移行・欠陥分析を移設。ようこその 3 行を短縮 | 30/600 |
| 合計 | 543/11,370 | | 345/3,794（うち G 220/1,744、D 125/2,050） |

---

## 3. 画面・コンポーネントごとの設計

共通部品を先に決める（新規 `MapCard.swift`）。

- `MapCardContainer`：下部カードの外枠。上端に幅 40pt のグラバー、右上に `xmark`（44×44pt）。下スワイプ、またはマップの空いた場所のタップで閉じる。「閉じる」の文字ボタンは使わない。背景は現行 `mapCardBackground()`（LotCard.swift:267）を移す。
- `MetricCell`：アイコン（SF Symbol、`.caption`）＋数値（`.subheadline.bold().monospacedDigit()`）。ラベル文字は出さず `accessibilityLabel` に入れる。
- `IconButton44`：44×44pt のアイコンボタン。下に `.caption2` の数値を 1 行だけ置ける（価格など）。
- `FromTo`：`8.3→10.1`。上がる時は緑、下がる時は赤、変わらない時は `.secondary`。ラベルは前にアイコンで付ける。
- 操作部品は `controlSize(.small)` を使わない。高さ 44pt 以上、隣との間隔 8pt 以上。

### 3.1 HUD（`HUDView.swift`、書き直し）

**現状**
- 1 行に 資金／収入/分／時計／WPH／市場イベント最大 2／「123」／歯車【コード：HUDView.swift:18-67】。歩留まりと在庫は無い。
- 「123」と歯車は画面上端にあり、片手では届きにくい。「123」の当たり判定は文字＋余白 4〜6pt【コード：HUDView.swift:46-49】。
- 市場イベントのチップは「名前＋あと12分」の文字で、2 件出ると幅を食う【コード：HUDView.swift:83】。

**変えること**
高さ 64pt の 2 段にする。`MapScene.hudHeight`（MapScene.swift:413）も 64 に合わせる。

| 段 | 左から | 出典（既存 state の読み取りのみ） | 表示 |
|---|---|---|---|
| 1 | 所持金 | `state.cashYen` | `MoneyFormat.yen`、`.headline.bold()` |
| 1 | 収入/分 | `derived.incomePerMinuteYen` | `signedYen`＋「/分」、緑／赤 |
| 1 | 市場イベント（最大 2） | `state.market.activeEvents` | `megaphone.fill`＋残り分の数字だけ。`kind == .yieldPenalty` は赤。名前は出さない |
| 1 右端 | 問題 | `ContentView.problemSummary`（既存） | `exclamationmark.triangle.fill`＋件数。critical は赤、ほかは橙。0 件なら `checkmark.circle.fill` を緑で小さく |
| 2 | WPH | `state.fab.sim?.throughputEMA` | `speedometer`＋小数 1 桁 |
| 2 | 歩留まり（新規） | `derived.lineYield` | `checkmark.seal.fill`＋`percent(digits: 1)` |
| 2 | 在庫（新規） | `state.fab.inventoryChips`／`Engine.inventoryCap`、`state.fab.autoSellEnabled` | `shippingbox.fill`＋幅 36pt のバー＋%。自動販売中はバーの代わりに `arrow.triangle.2.circlepath`（緑） |

- 歩留まりの色：`state.activeExcursion != nil` なら赤＋`arrow.down`。`derived.isLearning` なら橙＋`arrow.up.right`。それ以外は `.primary`。`lineYield` には異常の低下分が入っていると読める（StatsView.swift:64-67 の内訳の並びから）。実装時に `Engine.derived` で確かめること。
- 在庫の色：90% 以上は橙、100% は赤（出荷口シートの現行しきい値 0.9 と同じ【コード：FacilitySheets.swift:615】）。
- 2 段目は 3 等分の `MetricCell`。幅 375pt なら 1 セル約 117pt で、最長の「📦▮▮▮ 100%」が収まる計算。
- 時計（Day/時刻）は HUD から外し、事務所「現在」節の 1 行にする。研究と補助金の残り時間は実時間で、ゲーム内時計を見て判断する操作が無いため。
- 「123」と歯車は HUD から外し、経営カードの下段へ移す（§3.5）。
- タップは任意の近道だけ：WPH → バナーに「実測 8.3／上限 8.5」＋律速工程のアイコン、歩留まり → 事務所シート、在庫 → ShippingCard、問題 → ProblemsCard。どれもドック側に同じ入口がある。

**残す文字の上限**：10 件/80 字（画面に出るのは「/分」のみ。残りは a11y ラベル：所持金、収入、スループット、歩留まり、在庫、自動販売中、問題 n 件、市場イベント）。

### 3.2 目標ストリップ（新規 `GoalStrip.swift`）

**現状**
- ミッションは事務所シートの List の先頭にしか出ない【コード：StatsView.swift:11-14・183-232】。段 0・1 はズームと装置タップで自動的に進む【コード：MapScene.swift:513-521、ContentView.swift:412-422】ので、存在に気づかないまま消化される。
- 次の目標（マイルストーン）も事務所の「目標」節だけ【コード：StatsView.swift:15-19】。

**変えること**
HUD 直下に高さ 40pt の 1 行を常時表示する。左右 12pt の余白を空けたカプセル（`.ultraThinMaterial`）。

- 表示内容は `GameStore.goal`（§5.1）で決まる。
  - `stats.tutorialStep` が 0〜4：`flag.fill`（橙）＋短文＋進みのドット 5 個（済＝塗り、今＝橙、先＝枠）。
  - 5 以上：`Engine.nextMilestone(state:)` の `spec.title`（1 行、末尾省略）＋幅 60pt の進捗バー（`Engine.milestoneProgress`）＋%。
  - 全達成：`flag.checkered`（緑）だけ。
- ミッションの短文（View 側に持つ。旧 `StatsView.missionTexts` を置き換える）：

| 段 | 短文 | マップ側の合図 |
|---|---|---|
| 0 | ピンチで全体を見る | なし |
| 1 | 装置をタップ | なし（どの装置でもよい） |
| 2 | 赤い装置をタップ | 律速の赤い脈動（既存） |
| 3 | ＋で装置を置く | ドック「建設」が橙に脈動 |
| 4 | レールでつなぐ | ドック「建設」が橙に脈動、ドロワーのレール区分に橙の点 |

- タップすると GoalCard（下部カード）が開く。ミッション中は 5 段の一覧（アイコン＋短文）。それ以降は未達の目標を先頭から 3 件（題＋バー＋`milestoneProgressTexts` の「現在/目標」）と、直近に達成した 1 件の `learningNote`、`chart.bar.doc.horizontal`（事務所で全件を見る）。
- 配置中・レールモード中も消さない。

**残す文字の上限**：10 件/80 字（短文 5、a11y 3、GoalCard の「現在」「目標」）。

### 3.3 クイックチップ（新規 `QuickActionChips.swift`）

**現状**
- 「いまできること」は 1 行のアドバイザー吹き出しで出る。文で、12 秒で消え、タップしても問題一覧が開くだけ【コード：ContentView.swift:265-281、Engine.swift:2451-2512】。
- 補助金が申請できることは施設バッジの数字に混ざる【コード：ContentView.swift:436-441】。

**変えること**
ドックのすぐ上、右寄せで最大 3 個のカプセル（高さ 44pt、アイコン＋数値）。`GameStore.quickActions`（§5.1）を優先順に並べ、先頭 3 件を出す。下部カード・ドロワー・配置中・レールモード中は隠す。

| 優先 | 条件（既存 API） | アイコン／数値 | タップ先 |
|---|---|---|---|
| 1 | `Engine.emergencyGrantYen(state:) != nil` | `cross.case.fill`（赤）＋金額 | SubsidyCard（緊急） |
| 2 | `store.simDeadlocked` | `exclamationmark.octagon.fill`（赤） | ProblemsCard |
| 3 | `state.activeExcursion != nil` | `waveform.path.ecg`（橙）＋`−2.3pt`（`derived.excursionYieldLoss`） | DefectCard |
| 4 | `!autoSellEnabled && inventoryChips >= 1` | `shippingbox.fill`＋`+320万円`（`Engine.inventorySaleValueYen`）。90% 以上で橙 | ShippingCard |
| 5 | `Engine.canApplySubsidy(state:)` | `yensign.circle.fill`（緑）＋`Engine.subsidyCapYen` | SubsidyCard |
| 6 | `research.hasUnseenCompletion`、または `inProgressId == nil` で `Engine.canStartResearch` が真の研究が 1 件以上 | `flask.fill`（完了未読は緑のチェックつき） | ResearchCard |
| 7 | `derived.bottleneck` の工程に、`Engine.buyBlockReason(state:modelId:) == nil` かつ `lineWPHAfterAdding > lineWPH` の機種がある（最安を採る） | `plus.circle.fill`＋工程の `symbolName`＋価格 | BuildDrawer（その工程で絞り込み） |

- チップは「カードを開く」だけで、お金が動く操作は必ずカード側のボタンで確定する（誤タップで売却・申請しない）。
- マップ側にも同じ合図を出す：条件 4 は出荷口、5 は事務所、6 は研究棟の上に、同じアイコンの吹き出しを描く（§3.11）。チップとマップの対象が同じ絵で結びつく。
- アドバイザー吹き出し（`bubbleArea` の後半、`advisorVisible`、`advisorDisplaySeconds`）は削除する。優先 1〜4 は上の表、5 番「ボトルネックに足す」はチップ 7、7 番「次の目標」は目標ストリップが引き継ぐ。6 番「検出率が低い」は常時の合図にしない（事務所で見る）。

**残す文字の上限**：9 件/50 字（すべて a11y ラベル）。

### 3.4 ドック（`DockView.swift`、書き直し）

**現状**
3 ボタン（建設／問題／施設）。「施設」は 5 つのショートカット列を出し、どれもシートを開く【コード：DockView.swift:20-24、ContentView.swift:286-297】。

**変えること**
4 ボタン、高さ 64pt のまま。各ボタンは幅 1/4（375pt で約 94pt）。

| ボタン | SF Symbol | 開く物 | バッジ |
|---|---|---|---|
| 建設 | `hammer.fill` | BuildDrawer | 倉庫の台数（橙） |
| 問題 | `exclamationmark.triangle.fill` | ProblemsCard | 件数（critical は赤） |
| 経営 | `briefcase.fill` | ManageCard（§3.5） | 研究完了未読＋補助金申請可（橙） |
| 資料 | `books.vertical.fill` | 資料室シート | 図鑑の NEW＋このセッションで出た未読の現場ノート（橙） |

- 同じボタンをもう一度押すと閉じる。
- `facilityRow`・`facilityShortcut`・`facilityRowPresented` は削除する。
- ミッション段 3・4 の間は「建設」を橙に脈動させる（`GameStore.goal` を見る）。

**残す文字の上限**：6 件/24 字。

### 3.5 経営カード（新規 `ManageCard.swift`）

**現状**：無い。研究・投入口・出荷口・事務所はマップの建物かショートカット列から別々のシートで開く。初期ズーム約 0.65 では 1 セル約 15.6pt【乖離分析 §4】で、数セル分しかない投入口・出荷口は 44pt を下回りうる（セル数は Layout の `entrySize`／`shippingSize`。画面上の実寸は未確認）。

**変えること**
ドック「経営」で開く下部カード（高さ約 220pt）。2×2 のタイル（各 72pt 高）と下段のアイコン 3 つ。マップで対象を直接タップしても同じカードが開く。こちらは「必ず 44pt 以上で押せる入口」である。

| タイル | アイコン | タイル上の表示 | タップ先 |
|---|---|---|---|
| 研究 | `flask.fill` | 研究中：名前 1 行＋進捗バー＋残り時間。空き：`plus.circle`。完了未読：緑のチェック | ResearchCard |
| 製品 | `cpu` | 現ノード名（`28nm`）＋製品の `shortName`。排出中は `hourglass`＋残り WIP | EntryCard |
| 販売 | `shippingbox.fill` | 在庫 %、単価、市況の矢印（`marketCondition.symbolName`／`.color`） | ShippingCard |
| 補助金 | `yensign.circle.fill` | 申請可：金額（緑）。審査中：`hourglass`＋残り。待ち：`clock`＋残り | SubsidyCard |

下段（各 44pt）：`chart.bar.doc.horizontal` 事務所シート／`textformat.123` 数字オーバーレイの切替（現行 `showNumbers`）／`gearshape` 設定シート。

タイルを押すと、カメラを対象の建物へ寄せてからカードを差し替える（現行 `openFacilityShortcut` のパンを流用【コード：ContentView.swift:315-321】）。

**残す文字の上限**：8 件/30 字（研究、製品、販売、補助金、事務所、数字、設定＋a11y 1）。

### 3.6 シートからカードへ移す 5 つ

どれも `MapCardContainer` に入れる。List・NavigationStack・Section は使わない。

#### (a) EntryCard（新規 `EntryCard.swift`。旧 EntrySheet・NodeSwitchSheet）

**現状**
- 投入口シートは List 4 節（ノード／製品／リトルの法則ライブ／歩留まりの学習）【コード：FacilitySheets.swift:288-293】。
- ノード移行は入れ子のシートで、List 6 節、文が 7 件ある【コード：FacilitySheets.swift:743-850】。製品切替は行ごとに「この製品に切り替える」ボタン【コード：FacilitySheets.swift:425-432】。

**変えること**（高さ約 250pt、2 面）
- 面 1・上段（ノード）：`[28nm] → [14nm]`。右側のボタンは 3 状態。
  - 移行できる（`Engine.canSwitchNode`）：`arrow.up.forward.circle.fill` の prominent ボタン → 面 2 へ。
  - 研究が要る（`Catalog.isPlayable` かつ未解放）：`lock.fill`＋`flask.fill`。タップで ResearchCard を開き、`Engine.nodeUnlockResearch` の研究行へスクロール。
  - 未実装ノード：`lock.fill` のみ（無効）。
  - 戻せる時は左側に `arrow.uturn.backward.circle`（44pt）。
  - 排出中（`nodeSwitch.pendingNodeId != nil`）：`hourglass`＋移行先名＋残り WIP 数＋`xmark.circle`（中止、`store.cancelNodeSwitch()`）。
- 面 1・中段（学習の進み）：1 行のバー「`graduationcap.fill` 3,200/6,000」（`state.learningWafers[node.id]`／`node.learnWafers`）。文は出さない。
- 面 1・下段（製品）：横スクロールのタイル（幅 132pt、高さ 88pt）。`shortName`、ダイ単価（`Engine.diePriceYen`）、切替後の収入/分の `FromTo`（`Engine.derived(state:asProduct:)`）。製造中は `checkmark.circle.fill`（紫）。作れない製品は `lock.fill`。タイルをタップで選択し、カード最下段の「切替」（44pt、prominent）で `store.switchProduct`。作れないタイルを選んだ時だけ `productBlockReasons` を 2 行で出す。
- 面 2（移行の確認。同じカードの中で切り替える）：
  - 2×2 の `FromTo`：`speedometer` WPH、`checkmark.seal.fill` 歩留まり、`yensign.circle` 収入/分、`magnifyingglass` 検出率（`Engine.derived(state:asNode:)`）。
  - 学習：`graduationcap.fill`＋移行先の `learningWafers`/`learnWafers`。0 枚なら `yieldInit` を % で添える。
  - 止まる場合（`Engine.stoppedProcesses` が空でない）：`exclamationmark.octagon.fill`（赤）＋「停止」＋止まる工程のアイコン。`nodeSwitchWarnings` は 2 行まで。
  - 方式：2 択のセグメント。`hourglass`「排出 n」（n＝ライン上のロット数）／`trash`「廃棄 n」。
  - 最下段：`chevron.left`（戻る、44pt）と「移行」（prominent、高さ 50pt）。`nodeSwitchBlockReason` があれば無効にして理由を 1 行。
- リトルの法則ライブは資料室へ、学習の脚注は事務所へ移す（§2.3）。`ProductsView`（製品の説明つき比較）は事務所シートの「製品」行から開く。

**残す文字の上限**：16 件/110 字（切替、移行、排出、廃棄、停止、製造中＋a11y）。

#### (b) ShippingCard（新規 `ShippingCard.swift`。旧 ShippingSheet）

**現状**：List 3 節。操作は自動販売トグルと一括売却の 2 つだけで、ほかに単価・市況・歩留まり 4 行・脚注がある【コード：FacilitySheets.swift:608-654】。

**変えること**（高さ約 170pt）
- 1 行目：在庫バー（全幅）＋「12,400/200,000」。
- 2 行目：`MetricCell` 2 つ。単価（`derived.currentPriceYen`）、市況（矢印アイコン＋`marketIndex` 小数 2 桁）。
- 3 行目：左に自動販売の `Toggle`（ラベルは `arrow.triangle.2.circlepath`＋「自動」）、右に「売却 +320万円」（prominent、高さ 50pt、在庫 1 未満で無効）。
- 歩留まり 4 行と脚注は削除（HUD と事務所にある）。

**残す文字の上限**：6 件/30 字（自動、売却＋a11y）。

#### (c) ResearchCard（新規 `ResearchCard.swift`。旧 ResearchView）

**現状**：List。行ごとに 名前／状態／効果／前提／費用と時間／`learningText`（2〜3 文）／「研究を開始する」／不可理由が縦に並ぶ【コード：ContentView.swift:492-533】。学習文が全行に常時出ているのが文字量の主因。

**変えること**（高さは画面の 56% まで、行はスクロール）
- 上端：研究中なら 名前＋進捗バー＋残り時間（`Engine.researchRemainingSeconds`）。
- 系統：4 択のセグメント（`ResearchBranch.displayName` の 2 字をそのまま使う）。
- 行（高さ 60pt）：左に状態アイコン（完了 `checkmark.circle.fill` 緑／研究中 `hourglass` 橙／前提不足 `lock.fill`／着手可は無し）。中央に `spec.name`（1 行）と `spec.effectText`（1 行、`.caption`）。右に「費用／時間」と「開始」ボタン（44pt、`canStartResearch` が偽なら無効。無効の行をタップした時だけ `researchBlockReason` を出す）。
- `learningText` は行の `book`（44pt）で、その行の下に開く。件数も文面も減らさない。
- 開いた時に `store.markResearchCompletionSeen()` を呼ぶ（現行と同じ）。

**残す文字の上限**：8 件/40 字（開始、あと、完了、研究中＋a11y）。

#### (d) SubsidyCard（新規 `SubsidyCard.swift`。旧 StatsView の国庫補助金節）

**現状**：事務所シートの 2 節目。約 170 字の解説が常時出ており、その下に緊急枠の説明 約 100 字、数値 3 行、状態の文かボタン【コード：StatsView.swift:276-337】。

**変えること**（高さ約 150pt）
- 1 行目：`MetricCell` 3 つ。累計投資（`subsidy.totalInvestedYen`）、受給累計（`totalReceivedYen`）、申請可能額（`Engine.subsidyCapYen`）。
- 2 行目は状態で 1 つだけ出す。
  - 緊急（`emergencyGrantYen != nil`）：赤の prominent「受け取る +◯円」＋キャプション「審査なしで即時交付」。
  - 申請可：prominent「申請 +◯円」（高さ 50pt）。
  - 審査中：`hourglass`＋交付予定額＋残り時間。
  - 待ち：`clock`＋残り時間。
  - その他：`subsidyBlockReason` を 2 行。
- 右上に `book`（44pt）。タップで解説（§2.3 の 1 件）をカード内に開く。

**残す文字の上限**：7 件/220 字（解説 約 170 字を含む。解説を除けば 6 件/50 字）。

#### (e) DefectCard（新規 `DefectCard.swift`。旧 DefectAnalysisSheet）

**現状**：シート。開くとマップが隠れる。ヒント 3 段目で原因装置がマップ上で赤くなる【コード：ToolCard.swift:814-822】のに、分析中はそれが見えない。説明文が 2 件ある【コード：FacilitySheets.swift:991・1031】。

**変えること**（高さは画面の 56% まで。マップは上半分に見えたまま）
- 入口は 3 つ：クイックチップ 3、ProblemsCard の異常行、検査装置の ToolCard の `waveform.path.ecg`。
- 1 行目：`spec.symptom`（Models の文。そのまま）と影響 `−2.3pt`、外した回数（`xmark`＋n、0 回なら出さない）。
- ヒント：開示済みを番号つきで（Models の文。そのまま）。未開示が残っていれば「分析 ◯円」（44pt、資金不足で無効）。
- 候補：`Engine.excursionCandidates` を工程アイコン＋`shortName` のチップ（高さ 44pt、選択式）で横に並べる。
- 最下段：「対策 ◯円」（prominent、高さ 50pt）とキャプション「外すと費用だけ失う」。
- 結果：外れは候補チップを赤く振る＋「解消せず」。当たりは `checkmark.seal.fill`（緑）＋原因名＋対策名＋`learningNote`（Models。そのまま）。
- ヒント 3 段目かつ Q3 稼働時の原因装置の名指し（現行 FacilitySheets.swift:974-980）は、`scope`＋装置名だけにする。
- 検査グレードの説明文は削除し、右上に「Q1〜Q3」のバッジだけ出す。

**残す文字の上限**：12 件/110 字。

### 3.7 ProblemsCard（`ProblemsPopover.swift`、書き直し。構造体名は `ProblemsCard` に改める）

**現状**
- 行は文＋小さいボタン（`controlSize(.small)`）【コード：ProblemsPopover.swift:90-100】。行そのものは押せない。
- 異常の行は「見る」で検査装置へ寄るだけで、欠陥分析までさらに 2 タップ要る【コード：ProblemsPopover.swift:160-170】。
- 最下段にアドバイザーの文【コード：ProblemsPopover.swift:106-116】。

**変えること**
行全体を 1 つのボタン（高さ 52pt）にする。左に重大度の色帯、種別アイコン、短いラベル＋数値、右に動作のアイコン。

| 種別 | アイコン | ラベル | 行タップ |
|---|---|---|---|
| 詰まり | `exclamationmark.octagon.fill` | 詰まり | 右端の「解消」ボタン（prominent、44pt）だけが実行。行タップは無効 |
| ライン停止 | `stop.circle.fill` | 停止＋止まった工程のアイコン列 | BuildDrawer（工程で絞り込み）。緊急補助金が出る時は右に `cross.case.fill` → SubsidyCard |
| ライン寸断 | `point.topleft.down.to.point.bottomright.curvepath` | `成膜→露光`（`shortName`。端は `IN`／`OUT`） | 現行と同じ地点へカメラ |
| 未接続 | `powerplug` | 機種 ID（`D1`）＋`arrow.down.to.line`（入口）／`arrow.up.to.line`（出口） | その装置へカメラ |
| 歩留まり異常 | `waveform.path.ecg` | 異常 `−2.3pt` | DefectCard を開く |
| ストッカー満杯 | `square.stack.3d.up.fill` | 満杯 `12/12` | ストッカーへカメラ |

- 0 件の時は `checkmark.circle.fill`（緑）だけを中央に出す。
- アドバイザー行は削除。
- 件数の数え方は `ContentView.problemSummary` と揃えたまま（現行のコメントどおり）。
- 詰まり解消の結果はバナーに「→ストッカー n／廃棄 n」で出す（現行の 2 種の文【コード：ContentView.swift:190-192】を置き換え）。

**残す文字の上限**：10 件/50 字。

### 3.8 ToolCard（`ToolCard.swift`、書き直し）

**現状**
- コンパクト面のボタン列は横スクロールで 6〜7 個。ラベルは `minHeight: 36`、文字つき【コード：ToolCard.swift:294-358・386】。「売却」「学ぶ」は初期状態で画面の外に出る（幅次第）。
- 展開面は 4 つの箱（工程／この装置／改良／売却）で 20 行以上。文が 6 件【コード：ToolCard.swift:414-534】。
- 全画面段は「同じ工程の他の装置」の一覧だけのためにある【コード：ToolCard.swift:537-579】。
- 売却確認は `confirmationDialog` に最大 6 行の文【コード：ToolCard.swift:638-664】。

**変えること**
段は 2 つ（コンパクト 168pt／展開 56%）。全画面段と `siblingSection` は削除（ほかの装置はマップで直接タップする）。

- コンパクト面
  - 1 行目：サムネ 48pt、`model.id`＋`Lv3`、状態ランプ＋状態アイコン（下表）、律速なら `flame.fill`（赤）。`model.name` は 2 行目に `.caption` で 1 行。
  - 2 行目：`MetricCell` 3 つ。稼働率（`gauge.with.dots.needle.50percent`）、待ち FOUP（`hourglass`）、工程 WPH（`speedometer`、`derived.wph(process)`）。
  - 3 行目：固定 5 ボタン（各 44pt 以上、横スクロールなし）。

| 位置 | ボタン | アイコン | 補足 |
|---|---|---|---|
| 1 | 改良 | `arrow.up.circle.fill`（prominent） | 下に価格。その下に `FromTo`（ライン WPH、`lineWPHAfterUpgrading`）。資金不足は価格を赤。最大 Lv は「MAX」で無効 |
| 2 | 移動 | `arrow.up.and.down.and.arrow.left.and.right` | |
| 3 | 回転 | `rotate.right` | |
| 4 | 倉庫 | `archivebox` | 待機（ノード非対応）の時は橙 |
| 5 | その他 | `ellipsis.circle` | `Menu`：売却（＋返金額）／学ぶ／この工程を買う |

  - 検査装置で異常発生中は、1 の左に `waveform.path.ecg`（prominent、橙）を足して 6 個にする。平常時は「その他」のメニューに入れる。
- 状態の表示（`ToolCardStatus.label` を短くし、コンパクト面では a11y と展開面だけに使う）

| 状態 | ランプ | アイコン | ラベル |
|---|---|---|---|
| excursion | 赤 | `exclamationmark.triangle.fill` | 異常 |
| unconnected | 灰 | `powerplug` | 未接続 |
| standby | 灰 | `moon.zzz` | 非対応 |
| noDestination | 青 | `arrow.uturn.right` | 行き先なし |
| running | 緑 | なし | 稼働 |
| waiting | 黄 | `hourglass` | 待ち |
| idle | 白 | なし | 空き |

- 展開面：2 列のグリッドに数値だけ（アイコン＋ラベル 4 字以内＋値）。工程 WPH、台数（待機があれば `+n`）、パス数、工程歩留まり、検出率（検査のみ）、1 台 WPH、ポート `n/m`。削るのは、座標と角度の行、「（稼働率適用前）」「（待機中）」の注釈、待機と未接続の説明文、ボトルネックの文（`flame.fill` で足りる）、改良の箱（ボタンに出ている）、売却の箱（下の確認に出す）。
- 売却：`confirmationDialog` をやめ、カード下段を確認の行に差し替える。「売却 +◯円」（赤、prominent）、`FromTo`（ライン WPH）、`chevron.left`（戻る）。稼働台数が 0 になる時は `exclamationmark.octagon.fill`＋「ライン停止」。買い戻せない時（現行 ToolCard.swift:656-659 の判定）は「買い戻し不可」を添える。
- 失敗（回転・倉庫）：カードを横に振る＋`UINotificationFeedbackGenerator(.error)`＋1 行。文言は「回転できない」「ストッカー満杯」の 2 種にし、`toolPlacementError` の文は付け足さない。
- 学ぶ面：現行のまま（`ToolEducationBlock`、「図鑑で読む」）。入口が「その他」メニューに移るだけ。

**残す文字の上限**：34 件/260 字（状態 7、グリッドのラベル 7、メニュー 3、売却確認 4、学ぶ面 6、失敗 2、a11y 約 5）。

### 3.9 BuildDrawer（`BuildDrawer.swift`、書き直し）

**現状**
- 画面高の 40%【コード：BuildDrawer.swift:17】。4 分割（購入／倉庫／レール／撤去）。
- 購入は縦のリスト。1 タイルに 名前／価格／公称 WPH／所持台数／ロック理由、「i」（36×36pt）で 5〜7 行が開く【コード：BuildDrawer.swift:178-240・248-287】。
- レールタブは説明 4 文とボタン 1 つ、撤去タブは説明 3 文だけで操作が無い【コード：BuildDrawer.swift:424-473】。

**変えること**
高さ 240pt 固定（ヘッダ 48＋フィルタ 48＋タイル列 132＋余白）。マップが見える面積を増やす。

- ヘッダ：3 択のアイコンセグメント。`cube.fill` 装置／`archivebox.fill` 倉庫（台数つき）／`point.topleft.down.to.point.bottomright.curvepath` レール。右に `xmark`。
  - 「レール」を選ぶと、説明を挟まずにドロワーを閉じてレールモードに入る（`onEnterRailMode`）。`BuildRailTab` と `BuildRemoveTab`、`BuildDrawerTab.remove` は削除。
- フィルタ：工程アイコンのチップ（`ProcessType.symbolName`＋`accent`、各 44×40pt）を横スクロール。先頭は `square.grid.2x2`（全て）。律速の工程のチップには赤い点。
- タイル列：横スクロール、1 タイル 104×124pt。上からスプライト 56pt（`EquipmentThumbnail`）、`model.id`＋工程色の帯、価格（資金不足は赤）、`speedometer`＋公称 WPH と `×n`（所持）。
  - ロック中：グレースケール＋`lock.fill`。タップするとバナーに `lockReasons` を 1 行。
  - 律速の工程で、買うとライン WPH が上がる機種（`lineWPHAfterAdding > lineWPH`）には、右上に緑の `arrow.up`＋増分（`+1.8`）。これで「どれを買えば速くなるか」を読まずに選べる。フィルタが「全て」の時は律速の工程の機種を先頭に並べる。
  - タップでゴースト配置へ（現行と同じ）。長押しで `model.name` と `FromTo` 2 つ（ライン WPH、工程歩留まり。検査は検出率も）を吹き出しで出す。「i」ボタンと `infoBlock` は削除。
- 倉庫：同じタイル列（スプライト＋ID＋Lv）。空の時は `archivebox`＋「空」。
- 案内文 3 件（BuildDrawer.swift:107・361・371）は削除。

**残す文字の上限**：12 件/70 字（空、a11y：装置・倉庫・レール・全て・閉じる・ロック中・所持、ほか）。

### 3.10 配置バーとレールバー（`MapScene.swift` 内、位置と中身を変更）

**現状**
- 配置の確定ボタン列はゴーストの直下 10pt に浮き、`controlSize(.small)` の 3 ボタンが 8pt 間隔で並ぶ【コード：MapScene.swift:1404-1457】。確定とキャンセルが隣り合う。
- レールモードのバーは画面上端（HUD の下）にあり、説明文が常時 1〜2 文出る【コード：MapScene.swift:588-593・1515・1529】。「完了」も上端。

**変えること**
どちらも**ドックの位置**（画面下端、高さ 64pt）に固定のバーとして出す。出ている間、ContentView はドックとクイックチップを隠す（`GameStore.mapMode`、§5.1）。

- 配置バー：左から `xmark`（キャンセル、56×52pt）、`rotate.right`（56×52pt）、間隔 16pt、確定（残り全幅、高さ 52pt、prominent、`checkmark`＋価格。倉庫からは「置く」、移動は「移動」）。置けない時は確定を無効にし、バーの上に `ghost.error`（Models の文）を 1 行。ゴーストそのものの赤表示は現行のまま。
- レールバー：左から 2 択のセグメント（`pencil` 敷く／`eraser` 消す、各 56×44pt）、中央にプレビュー数値（敷設中「`+3` 600万円」、消去中「`−2` +400万円」、資金不足は赤）、`arrow.uturn.backward`（44pt、対象が無ければ無効）、`checkmark`（完了、prominent、56×44pt）。
- 説明文 2 件は削除。初めてレールモードに入った時だけ、バーの上に「なぞって敷く・2本指で移動」を 4 秒出す（`@AppStorage("railCoachShown")`）。
- エラー文は短縮する（§3.12 の表）。

**残す文字の上限**：MapScene 全体で 26 件/200 字（§3.12 に内訳）。

### 3.11 マップ上の新規要素（`MapScene.swift` の描画に追加）

**現状**
- 施設の上の表示は、事務所の補助金、研究棟の研究中、資料室の未読数【コード：MapScene.swift:2456-2481】。
- 設計書にあった「事務所屋上の旗（次の目標の進捗）」は描かれていない【乖離分析 §1】。
- 出荷口の在庫は 123 オーバーレイを入れた時だけ数字で出る【コード：MapScene.swift:1985】。

**変えること**（すべて Canvas の描画追加。`MapDecor` に値を足す。FloorLayout には何も足さない）

| 要素 | 条件 | 描く物 |
|---|---|---|
| 出荷口の在庫バー | 常時 | 出荷口の上に幅 2 セルのバー（HUD と同じ色規則）。123 の時だけ数字 |
| 出荷口の吹き出し | クイックチップ 4 が出ている | `shippingbox.fill` を吹き出しで（軽く上下） |
| 事務所の吹き出し | 補助金申請可（既存の表示を同じ絵柄に統一） | `yensign.circle.fill` |
| 研究棟の吹き出し | クイックチップ 6 が出ている | `flask.fill` |
| 事務所屋上の旗 | 常時 | 旗の下に進捗バー（`GameStore.goal` の進捗）。目標ストリップと同じ値 |
| 投入口のプレート | 常時 | ノード名（`28nm`）。「投入口 IN」「出荷口 OUT」は「IN」「OUT」だけにする |

- SF Symbol は `context.resolve(Image(systemName:))` で描く。
- 投入口・出荷口・ストッカーのタップ判定を、対象の中心から最低 44×44pt（画面座標）に広げる（`handleTap` の判定順で、装置・FOUP の後、レールの前に入れる）。小さく見えるズームでも押せるようにするため。
- タップ先を差し替える：投入口 → EntryCard、出荷口 → ShippingCard、研究棟 → ResearchCard、事務所 → ManageCard、資料室 → 資料室シート。
- 歩留まりのマップ表現（検査後 FOUP の赤帯／緑帯、異常時の検査装置「！」）は現行のまま。HUD の歩留まりが赤になるのと同じタイミングで出る。

### 3.12 MapScene の文言

| 用途 | 現状 | 変更後 |
|---|---|---|
| 区画アラート（題／ボタン／本文） | 「区画を購入しますか？」／「購入する（◯円）」／8×8 セルの説明文 | 「区画を購入」／「購入 ◯円」／本文なし |
| 区画の資金不足 | 「区画を購入できませんでした（資金不足）」 | 「資金不足」 |
| レール撤去不可 | 「撤去できません（ストッカーが満杯です）」ほか 2 種 | 「ストッカー満杯」（セル数は `×n` で前に付ける） |
| レール資金不足 | 「資金が不足しています」「資金不足で n セル敷けませんでした」 | 「資金不足」「資金不足 ×n」 |
| レール敷設不可 | 「装置・固定設備・未購入区画の n セルには敷けません」 | 「敷けない ×n」 |
| 配置不可 | 「ここには置けません」 | 「置けない」 |
| 購入失敗 | 「購入できませんでした（資金と置き場所を確認してください）」 | 「購入できない」 |
| 移動失敗 | 「移動できません（置けない場所か、ストッカーが満杯です）」 | 「移動できない」 |
| 確定ボタン | 「ここに置く（◯円）」「ここに置く」「ここへ移動」 | `checkmark`＋「◯円」／「置く」／「移動」 |
| レール道具 | 「敷設」「消しゴム」「元に戻す」「完了」 | アイコンのみ（a11y に 敷く／消す／戻す／完了） |
| プレート | 「投入口 IN」「出荷口 OUT」「投入停止」「排出中 → 14nm（残り n）」 | 「IN」「OUT」「停止」「→14nm n」 |
| そのまま残す | 「律速」「売地」「あと◯円」「事務所」「研究棟」「資料室」「在庫」「待」「フロアのデータがありません」 | 同じ |

`message` の表示位置は、配置中・レールモード中はバーの上、それ以外はバナー（§3.14）へ回す。

### 3.13 LotCard・RailCard・StockerCard（書き直し）

**LotCard**
- 現状：見出し＋進捗＋情報 3 行＋行き先＋文 2 件＋文字ボタン 2 つ【コード：LotCard.swift:28-63】。
- 変更後（高さ約 140pt）
  - 1 行目：`shippingbox.fill`（黄）、ノード名、枚数、画面外なら方向の矢印、`book`（44pt。現工程の図鑑へ。`onLearn`）、`xmark`（追跡終了）。
  - 2 行目：現工程のアイコン＋`shortName`＋`2/3`（パス）、進捗バー、`12/31`（ステップ）。
  - 3 行目：`MetricCell` 3 つ。`clock` 経過（`12.5h`）、`hourglass` うち待ち（`3.0h`）、`checkmark.seal.fill` 予想良品率。検査後に赤帯なら赤の `exclamationmark.triangle.fill`＋推定不良率。
  - 4 行目：`arrow.turn.up.right`＋行き先（`E1 #2`。処理中は `gearshape.2`）。`MapCardText.toolName` は「ID #連番」だけにし、機種名を付けない。
  - 完成した時は `checkmark.seal.fill`（緑）＋「完成」を出し、3 秒後に追跡を終える。
- 上限：12 件/70 字（`MapCardText` の ストッカー・出荷口・未定・撤去済み を含む）。

**RailCard**
- 現状：待ち台数の文、行き先、助言 1 文、空の時の文【コード：RailCard.swift:25-43】。
- 変更後（高さ約 100pt）：`hourglass`＋`×6`（熱色）、`arrow.turn.up.right`＋先頭ロットの行き先。行き先が装置なら右端に `plus.circle.fill`＋工程アイコン（44pt）→ BuildDrawer をその工程で開く。助言の文は消し、この 1 ボタンに置き換える。

**StockerCard**
- 変更後：バー＋`12/12`（満杯は赤＋`exclamationmark.triangle.fill`）、ノード別に「`28nm` ×5」。文 3 件は削除。
- 上限（Rail＋Stocker）：6 件/30 字。

### 3.14 バナー（新規 `BannerView.swift`。`FieldNoteToast.swift`・`MarketEventToast.swift` を統合して削除）

**現状**
- 下部に最大 4 種が縦に積まれる（市場イベント、現場ノート、配置フィードバック、トースト／アドバイザー）【コード：ContentView.swift:74-97】。積まれた分だけマップと操作カードが押し上げられる。
- 現場ノートのトーストは題 2 行＋本文 1 行＋種別ラベル【コード：FieldNoteToast.swift:28-64】。市場イベントは種別ラベル＋名前＋効果【コード：MarketEventToast.swift:17-44】。

**変えること**
目標ストリップの直下に 1 行（高さ 36pt）のスロットを 1 つ置き、`GameStore.banner`（§5.1）を 1 件ずつ 5 秒出す。下部には通知を積まない。

| 種別 | アイコン | 文字 | タップ |
|---|---|---|---|
| 現場ノート | `note.text`（橙） | `Engine.fieldNoteTitle`（1 行） | 資料室シートを、そのノートを開いた状態で出す |
| 市場イベント開始 | `megaphone.fill` | `spec.name`＋`spec.effectText`（Models の短文。1 行） | なし |
| 市場イベント終了 | `megaphone` | `spec.name`＋「終了」 | なし |
| 目標達成 | `flag.checkered`（緑） | `spec.title` | GoalCard |
| 研究完了 | `flask.fill`（緑） | `spec.name` | ResearchCard |
| 配置結果 | `checkmark.circle.fill`（緑）／`powerplug`（橙） | `8.3→10.1`／「未接続」 | なし |
| 汎用 | `info.circle`／`exclamationmark.circle`（赤） | 12 字以内 | なし |

- 現場ノートの本文はバナーに出さない。読むのは資料室で、読まなくても進む。出た件数はドック「資料」のバッジに足す（このセッションの間だけ。既読の保存はセーブ形式に触るので持たない。現行 `LibrarySheet.openedNoteIds` の割り切りと同じ【コード：FacilitySheets.swift:95-98】）。
- 「ライン成立！」は汎用バナーで残す。

**残す文字の上限**：6 件/40 字。

### 3.15 事務所シート（`StatsView.swift`、縮小）

**現状**：List 8 節。ミッション・目標・補助金・累計・歩留まり・現在・市場イベント・期間損益【コード：StatsView.swift:10-117】。操作（補助金申請、緊急補助金）が 2 つ入っている。

**変えること**：操作を 0 にし、数値を見るだけの場所にする。

- 削除：ミッション節（→ GoalStrip）、国庫補助金節（→ SubsidyCard）、歩留まり節の異常の案内 2 文（→ HUD とチップ）。
- 節の順：現在 → 歩留まり → 期間損益 → 目標 → 累計 → 市場イベント。
- 「現在」に ゲーム内時計（`HUDView.clockText` を使う）と 製品（`NavigationLink` で `ProductsView`）を足す。
- 「歩留まり」に 学習の進み（旧 EntrySheet の `learningSection` の数値とバー）と、§2.3 の学習の脚注を足す。
- 「期間損益」は 3 列（項目／当期／前期）の表にし、「前期間の〜」4 行をなくす。
- 「目標」は現行のまま（達成済みの `learningNote` を含む）。

**残す文字の上限**：StatsView.swift 全体（ProductsView・GlossaryView 込み）で 95 件/1,450 字。

### 3.16 資料室シート（`FacilitySheets.swift` の `LibrarySheet`）

- 構成は現行のまま（現場ノートの棚＋図鑑）。
- 追加 1：バナーから開いた時は、そのノートを展開した状態で出す（引数 `expandNoteId`）。
- 追加 2：棚の下に「いまのライン」節（旧 `littleLawSection` を移す。3 項の数式と読み方の 2 文）。
- 上限：FacilitySheets.swift 全体で 30 件/600 字（リトルの法則の文 約 130 字を含む）。

### 3.17 おかえり・ようこそ・設定

**おかえり（`OfflineReportSheet`、ContentView.swift:677）**
- 現状：説明 1 文、3 行、アドバイザーの文、「受け取る」。
- 変更後：`moon.stars.fill`、「おかえりなさい」、不在時間（`MoneyFormat.duration`）と `×50%`（効率）、大きな数値 3 つ（`circle.grid.3x3` 投入ウェハ、`cpu` 良品チップ、`yensign.circle` 売上）、いま問題があれば赤い行（`problemSummary.count > 0`。アイコン＋件数＋「見る」→ 閉じて ProblemsCard）、「OK」（高さ 50pt）。アドバイザーの文は削除。
- 「不在中に詰まっていたか」は `OfflineReport` に項目が無く、Models を触らないと出せない。今回は「復帰時点の問題」で代える（§6）。

**ようこそ（`WelcomeCardView`、旧セーブの初回だけ）**
- 3 行を「タップ：情報」「長押し：移動」「＋：建設」にする。題は「マップ中心になりました」。

**設定（`SettingsView`）**
- 脚注を「自動保存。新規開始でセーブは消える」（1 文、句点なし）にする。ほかは現行のまま。入口は経営カードの `gearshape`。

---

## 4. 操作フローの確認（片手・下部完結）

| 操作 | 現状のタップ経路 | 変更後 |
|---|---|---|
| 研究を始める | ドック施設 → 研究棟 → シートをスクロール → 開始 | チップ `flask`（またはドック経営 → 研究）→ 開始（2〜3 タップ、すべて下部） |
| 製品を切り替える | ドック施設 → 投入口 → シート → 切り替える | ドック経営 → 製品 → タイル → 切替 |
| ノード移行 | 投入口シート → 移行 → 入れ子シートをスクロール → 移行する | 経営 → 製品 → 矢印 → 方式 → 移行 |
| 在庫を売る | ドック施設 → 出荷口 → シート → 一括売却 | チップ `shippingbox` → 売却（2 タップ） |
| 補助金を申請 | ドック施設 → 事務所 → シートをスクロール → 申請 | チップ `yensign` → 申請（2 タップ） |
| ミッションを確かめる | ドック施設 → 事務所 → シート先頭 | 常時表示（0 タップ） |
| 歩留まりを見る | 事務所か出荷口のシート | HUD（0 タップ） |
| 異常に対処 | 問題 → 見る → 検査装置カード → 欠陥分析（シート） | チップ `waveform` → 候補 → 対策（3 タップ） |
| 律速を増設 | アドバイザーの文を読む → 建設 → リストから探す | チップ `plus` → 緑の矢印つきタイル → 確定 |

残るシートは 6 種（事務所、資料室、図鑑詳細、設定、おかえり、ようこそ）。現状は 11 種【乖離分析 §1】。

---

## 5. 実装の分割

### 5.1 `ViewModels/GameStore.swift`（変更）と `ViewModels/UIModels.swift`（新規）

`UIModels.swift` に置く型（Foundation と SwiftUI のみ。Models の型を読むだけ）：

```swift
enum MapCard: Equatable {            // 下部カード。同時に 1 枚
    case build, problems, manage, goal
    case entry, nodeSwitch(nodeId: String), shipping
    case research(focusId: String?), subsidy, defect
    case rail(GridPoint), stocker
}
enum MapMode { case normal, placing, rail }
enum QuickAction: Equatable {        // §3.3 の 7 種。並びが優先順
    case emergencySubsidy(Double), deadlock, excursion(lossPt: Double)
    case sell(valueYen: Double, nearFull: Bool), subsidy(Double)
    case research(completed: Bool), buyBottleneck(ProcessType, modelId: String, priceYen: Double)
}
enum GoalDisplay: Equatable {
    case mission(step: Int)                         // 0...4
    case milestone(id: String, title: String, progress: Double)
    case allDone
}
enum Banner: Equatable {             // §3.14 の 7 種
    case fieldNote(id: String), marketStart(specId: String), marketEnd(specId: String)
    case milestone(id: String), researchDone(id: String)
    case placement(PlacementFeedback), info(String, isError: Bool)
}
```

`GameStore` の変更：

| 追加・変更 | 中身 |
|---|---|
| `@Published var activeCard: MapCard?` | ContentView の `problemsPresented`・`buildDrawerPresented`・`railCardCell`・`stockerCardPresented`・`facilityRowPresented` を 1 つにまとめる。`didSet` で、カードを開いたら `selectedToolId` と `trackedLotId` を nil に。逆に装置選択・追跡開始で `activeCard = nil` |
| `@Published var mapMode: MapMode` | MapScene がゴーストの出入りと `railMode` の変化で書く。ContentView がドックを隠す判定に使う。`railMode` は残す |
| `var quickActions: [QuickAction]` | 計算プロパティ。§3.3 の表の条件をそのまま上から評価 |
| `var goal: GoalDisplay` | 計算プロパティ。`stats.tutorialStep`、`Engine.nextMilestone`、`Engine.milestoneProgress` |
| `@Published private(set) var banner: Banner?` と `private var bannerQueue: [Banner]` | `enqueue(_:)`、`dismissBanner()`。待ちは 4 件まで（あふれたら `marketEnd` から捨てる）。表示時間の管理は BannerView 側の `.task(id:)` |
| `evaluateR2AfterTick()` | 現場ノートは `activeFieldNote` の代わりに `enqueue(.fieldNote)`（既読化のタイミングは現行どおり）。tick 前後で `stats.achievedMilestones` のキーと `research.completedIds` の差分を取り、`enqueue(.milestone)`／`enqueue(.researchDone)` |
| `detectMarketEventChanges` | `marketEventNotice` の代わりに `enqueue` |
| `recordPlacementFeedback` | `placementFeedback` は残し（MapScene の配置フラッシュが使う【コード：MapScene.swift:553】）、加えて `enqueue(.placement)` |
| `var sessionFieldNoteCount: Int` | このセッションでバナーに出た現場ノートの数。資料室を開いたら 0 に |
| 削除 | `activeFieldNote`、`dismissFieldNote`、`marketEventNotice`、`dismissMarketEventNotice`、`MarketEventNotice`、`BuildDrawerTab.remove`、`lineEstablishedSignal`（`enqueue(.info("ライン成立！"))` に置き換え） |
| `resetGame()` | `activeCard`、`mapMode`、`banner`、`bannerQueue`、`sessionFieldNoteCount` も初期化 |

セーブされる `state` には何も足さない。

### 5.2 Views のファイル別作業

| ファイル | 種別 | やること |
|---|---|---|
| `MapCard.swift` | 新規 | `MapCardContainer`、`MetricCell`、`IconButton44`、`FromTo`。`mapCardBackground()` と `MapCardText` を LotCard.swift から移す |
| `HUDView.swift` | 書き直し | §3.1。引数は `state`・`derived`・`problems`・近道 4 つのクロージャ。`showNumbers` と設定シートを外す。`clockText` は残す（事務所が使う） |
| `DockView.swift` | 書き直し | §3.4。4 ボタン、選択中の強調、脈動 |
| `GoalStrip.swift` | 新規 | §3.2。`GoalStrip` と `GoalCard` |
| `QuickActionChips.swift` | 新規 | §3.3 |
| `BannerView.swift` | 新規 | §3.14 |
| `ManageCard.swift` | 新規 | §3.5 |
| `EntryCard.swift` | 新規 | §3.6(a)。EntrySheet・NodeSwitchSheet のロジックを移す |
| `ShippingCard.swift` | 新規 | §3.6(b) |
| `ResearchCard.swift` | 新規 | §3.6(c)。ContentView.swift の `ResearchView` を移す |
| `SubsidyCard.swift` | 新規 | §3.6(d)。StatsView の `subsidySection`・`emergencySubsidy`・`subsidyStatus` を移す |
| `DefectCard.swift` | 新規 | §3.6(e)。`DefectAnalysisSheet` のロジックを移す |
| `ProblemsPopover.swift` | 書き直し | §3.7。`ProblemsCard` に改名。`problemRows()` の条件と `lineBreakPoint` は流用 |
| `ToolCard.swift` | 書き直し | §3.8。`ToolCardInfo` と `ToolCardStatus` の判定は変えない（ラベルだけ短縮）。`ToolCardDetent.full`、`siblingSection`、`sellMessage`、`DefectAnalysisButtonStyle` を削除 |
| `BuildDrawer.swift` | 書き直し | §3.9。`EquipmentThumbnail` は残す |
| `LotCard.swift` | 書き直し | §3.13 |
| `RailCard.swift` | 書き直し | §3.13。`headLot` は流用 |
| `MapScene.swift` | 変更 | §3.10〜§3.12。`hudHeight` 64、上端の余白に目標ストリップ 40 を足す（`fitIfNeeded`）。バー 2 種を下端へ。タップ先の差し替えと 44pt の判定。`MapDecor` に在庫比・目標進捗・チップの有無を追加。文言の短縮。`mapMode` の書き込み。操作ジェスチャ・描画コア・スプライトは触らない |
| `ContentView.swift` | 変更 | レイアウトを §1.2 に。`bottomCard` を `store.activeCard` の switch に。`facilityRow`・`bubbleArea`・`placementFeedbackChip`・`advisor` 関連を削除。シートは `office`・`library` の 2 種に。`OfflineReportSheet` を §3.17 に。`ResearchView` を移設。`problemSummary` は残す |
| `StatsView.swift` | 変更 | §3.15 |
| `FacilitySheets.swift` | 変更 | `FacilitySheetKind` を `office`・`library` に。`EntrySheet`・`ShippingSheet`・`NodeSwitchSheet`・`DefectAnalysisSheet` を削除。`LibrarySheet` に §3.16 の 2 点。`WelcomeCardView` を §3.17 に。`EquipmentIllustration`・`EquipmentPainter`・`ProcessType` 拡張は動かさない |
| `FieldNoteToast.swift` | 削除 | BannerView へ統合 |
| `MarketEventToast.swift` | 削除 | BannerView へ統合 |

新規 11 ファイル（Views 10、ViewModels 1）と削除 2 ファイルは `FabTycoon.xcodeproj/project.pbxproj` に反映する（追加し忘れるとビルドに入らない）。

### 5.3 段階

この VM では SwiftUI をコンパイルできず、確認は実ビルドだけになる【乖離分析 前提 3】。1 回のビルドで全部を賭けないよう、どの段でも遊べる状態で切る。

| 段 | 入れる物 | この段だけで直る判定 |
|---|---|---|
| U1 | UIModels・GameStore、MapCard 共通部品、HUD、Dock（4 ボタン）、GoalStrip、QuickActionChips、BannerView、ManageCard。カードがまだ無い行き先は既存シートを開く | 一目で分からない／ミッションが見えない |
| U2 | EntryCard、ShippingCard、ResearchCard、SubsidyCard、DefectCard、事務所・資料室の縮小、おかえり | シート依存 |
| U3 | ToolCard、BuildDrawer、ProblemsCard、LotCard、RailCard、配置バー、レールバー、MapScene の文言と新規描画 | 文字が多い／ボタンが小さい |

### 5.4 機械チェック（各段の最後に）

1. 文字量：ベースラインと同じ計測を回し、§2.4 の上限と比べる。
2. 区分 G のファイルで、句点「。」を含むリテラルが SubsidyCard の 1 件だけであること。
3. Views 内の `controlSize(.small)` が 0 件であること。
4. `.sheet(` が 6 種に対応する箇所だけであること。
5. `struct X: View` がどこかで生成されていること（欠陥分析の導線が落ちた時と同じ種類の欠落を拾う【乖離分析 §5】）。
6. 既存の構文パース、メンバー参照照合、pbxproj の全数照合。
7. `FabTycoon/Models`・`FabTycoon/Persistence`・`HeadlessCheck` の全ファイルが変更前とバイト一致であること（作業前にハッシュを控えて比べる）。

---

## 6. やらないこと（今回の範囲外）

- Models・Persistence の変更（シミュレーション、バランス、Catalog の文面、セーブ形式）。`Engine.advisorMessage` などの未使用化した関数の削除もしない。
- おかえり画面の「不在中に詰まっていた」表示（`OfflineReport` に項目を足す必要がある）。
- 現場ノートの既読を保存すること（セーブ形式に触る）。
- 学習コンテンツの追加・書き直し・クイズ。
- スプライト、ドットの解像度、最近傍補間、装置アニメ、戻りレーンの描き分け、ラインの形。
- 装置のドラッグ、長押し、ピンチ、レールのなぞりといったジェスチャの挙動（変えるのは確定ボタンの位置と大きさだけ）。レール敷設をボタン確定にする案も今回は入れない。
- サウンド、ローカル通知、収益化、7nm 以降、横画面、iPad、多言語。
- 設計資料の同期（DESIGN.md、simcity-rebuild.md の HUD・ドック・画面遷移の節は本書と食い違う。本書を正とする 1 行を足すのは別作業）。

---

## 7. 実機でしか判定できない点（未判定）

設計上の根拠はあるが、どれも実機を見るまで断定しない。

| # | 点 | 設計上の根拠 | 外れた時の逃げ道 |
|---|---|---|---|
| 1 | HUD 2 段が幅 375pt で収まるか | 2 段目は 3 等分で 1 セル約 117pt。1 段目は所持金・収入・イベント 2・問題で計算上 約 310pt | 市場イベントを 1 件に減らす。対応する最小端末の幅は未確認 |
| 2 | 文字を消したアイコンが読めるか（`speedometer`＝WPH、`checkmark.seal`＝歩留まり など） | 位置と色を固定し、同じ絵をカードでも使う。a11y ラベルあり | HUD 2 段目に 2 字のラベル（「歩留」「在庫」）を足す。区分 G の目標には 10 件の余裕がある |
| 3 | 建設タイルが「スプライト＋ID」で機種を見分けられるか | 工程色の帯と工程フィルタで絞れる。名前は長押しで出る | タイルに `model.name` を 1 行足す（Models の文字列なので計測は増えない） |
| 4 | 誤タップ率（チップ、配置バー、ToolCard の 5 ボタン） | すべて 44pt 以上、間隔 8pt 以上。キャンセルと確定は 16pt 離し、確定だけ幅広 | 間隔を広げる。チップを 2 個までにする |
| 5 | 片手で届くか（ドック上のチップ、カード最下段のボタン） | 操作は画面下 45% に置いた。HUD の近道は使わなくてよい | カードの高さを下げ、ボタンをさらに下へ |
| 6 | 目標ストリップが HUD 直下で目に入るか | 常時表示で、ミッション中は橙の旗とドット | ミッション中だけドックの上にも同じ内容を出す |
| 7 | チップ 3 個＋下部カードでマップが狭くならないか | カード表示中はチップを隠す。ドロワーは 40% → 240pt | チップを 2 個に。ドロワーのタイルを 1 段小さく |
| 8 | 配置バーをゴーストから離して下端に置いて、確定しやすいか | ゴーストは指で動かし、確定は親指の定位置。ボタンは 52pt 高 | 現行の「ゴーストの近く」に戻す（大きさだけ 44pt 以上を保つ） |
| 9 | バナー 5 秒・1 行で現場ノートに気づけるか | 読まなくても進む設計。ドック「資料」のバッジに残る | 表示を 8 秒に戻す |
| 10 | Dynamic Type 最大での崩れ | `MetricCell` は数値が主で、ラベル文字が無い分は現行より有利のはず | アクセシビリティサイズでは HUD 2 段目を 2 列、カードの `MetricCell` を縦積みにする |
| 11 | マップ上の吹き出し・在庫バーがドット絵と馴染むか | 既存のバッジ・プレートと同じ描き方で足す | 吹き出しをやめ、既存のバッジの色だけにする |
| 12 | 「文字が多い」が解消したと感じるか | 文字数 −66%、ゲーム画面の文 0 件 | 判定を受けて、区分 D（事務所）の行をさらに削る |

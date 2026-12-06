# 死亡レビュー対応 設計書（2026-12-06）

- 対象ツリー：fab-tycoon-trackIMP（(25) まで統合済みの本線コピー）。(25) のライン作り改善（自動レール・次工程アシスト・「戻す」）は土台として残す。
- 根拠：`design/harsh-review-2026-12-06.md`（以下「レビュー」）、`REVIEW-2026-11-22.md`（以下「11-22 レビュー」）、`DESIGN.md`、現行コード。
- この文書は設計だけで、コード（.swift）は変更していない。
- 行番号は、このツリーの現行の行番号。レビューの行番号は (24) 時点のもので、GameStore.swift などは (25) でずれている（例：ようこそカードの条件はレビューでは `GameStore.swift:666-668`、現行は `GameStore.swift:1045-1047`）。
- 【推定】は手計算や読みによる値で、実測ではない。【案】は実装時に確定する数値・文言の初期案。

### 前提の確認で分かったこと（指示書との差）

1. 指示書は「DESIGN.md §2.6（オフライン）」としているが、現行の DESIGN.md では §2.6 は研究ツリー、オフラインは **§2.8 オフライン収益**（上限「初期4時間（研究で8h→12h）」、効率「初期50%（研究で75%→100%）」）。両方を根拠に使った。
2. HeadlessCheck の 886 件は、`design/map-declutter-log.md` §7.2 の記録を引いた。このセッションでは `verify/headless-baseline` の実行許可が出ず、再実行していない。`verify/run-baseline.log` は 455 行目で途中までの出力（OK 358 件、NG 0 件）しか残っていない。
3. 研究は実時間で進む。`Engine.startResearch`（Engine.swift:1856）が `inProgressStartedAt = now` を記録し、`Engine.researchRemainingSeconds`（Engine.swift:1867）が `startedAt + durationSeconds − now` で残りを出す。オフライン中も進み、復帰時に `GameStore` が `settleResearchIfDue` を先に呼ぶ（GameStore.swift:183・245）。研究の取りやめ（キャンセル）の関数は無い。

---

## 第1章 レビュー最低条件9件との対応表

状態区分：**対応**＝本トラックで設計・実装する／**一部対応**＝条件の一部だけ本トラックで扱う／**対象外**＝本人の行動・意思決定、または別課題。

| 条件 | 内容の要約 | 対応ステージ | 状態区分 | 理由 |
|---|---|---|---|---|
| 1 | 天井を 7nm（EUV 込み）以上へ。L3 と解放研究、7nm のバランス、AI ブームの発生、高性能チップが作れること。天井までの実時間をヘッドレスで測る | **S1** | 対応 | 7nm は NodeSpec・装置・イベントのデータがすでにあり（Catalog.swift:201-208、245-247、1435-1439）、足りないのは `playableNodeIds`・ノード解放キー・研究 2 件・L3 の `unlockResearchId` だけ。寿命は §2.1.5 のプロトコルで、変更前後を測る |
| 2 | 作れない物を並べない。並べるなら「次のアップデート」と明示し、ストア説明文にも書く | **S1** | 一部対応 | 7nm 解放で I2・C2・L3・高性能チップ・AI ブームが到達可能になる。残る到達不能コンテンツ（装置 5 機種、5nm 以降、スマホ新機種）は画面上で「次のアップデート」と明示する（§2.1.3）。ストア説明文への記載は本人の提出作業なので対象外 |
| 3 | 導入の作り直し。移行告知の条件を直し、新規開始用の導入を初回起動で出す。ミッション段 4 を判断を求める内容に | **S2** | 対応 | 現行の条件 `loadedOriginalVersion != nil && !state.didShowMapRebuildNotice`（GameStore.swift:1045-1047）は、新規プレイヤーの 2 回目の起動で真になる。セーブに実在するキーの有無で新旧を分ける（§2.2.1）。段 4 は「レールを 1 セル以上新しく敷いた」を要求する（§2.2.2） |
| 4 | リテンション最低限：ローカル通知（研究完了・オフライン上限）と設定のオン／オフ、おかえり報告への lineJammed・歩留まりの前後・研究完了、オフラインを研究で 12 時間・100% まで | **S3** | 対応 | 通知は 2 件に絞る。市場イベントは `Engine.updateMarketEvents` がプレイ中の tick からしか呼ばれず（Engine.swift:561 のコメントと 701 行の関数）、不在中には新規発生しないので通知の対象外 |
| 5 | 歩留まりの遊び：L-4 の乱数、M-2 の整合、最初の異常を序盤（実 24 分より前）に必ず 1 回 | **S4** | 対応 | 関連修正として L-5（`bestInspectionGrade` が未接続の検査装置を数える）も S4 に含める |
| 6 | 画面の合格を本人から 1 回取る。実ビルドと 3 枚の撮影。本人以外 3 人以上のテストプレイ | — | 対象外 | 本人の実機判定と外部テストは本人の行動事項。本トラックの成果は (26) 候補として、親側がビルド・判定する |
| 7 | 既知の不具合：M-3、M-4、C-1 の実機計測、HeadlessCheck の乱数固定 | **S3 付随** | 一部対応 | M-3・M-4 は S3 付随で直す。C-1 は実機が無いので、ヘッドレスでの所要時間の参考計測だけ S3 で行い、実機計測は申し送る。HeadlessCheck の乱数固定は検証基盤の変更で、既存 886 件の判定帯を変えない規則と衝突しうるため、別課題として申し送る |
| 8 | 提出物：PrivacyInfo.xcprivacy、プライバシーポリシー URL、スクリーンショット、説明文、年齢区分 | **S3 付随** | 一部対応 | `PrivacyInfo.xcprivacy` の追加だけ S3 付随で行う。`@AppStorage`（UserDefaults）は ContentView.swift:20、ManageCard.swift:14、MapScene.swift:477・480 で使っている。ほかの提出物は本人の提出作業 |
| 9 | 1.0 の範囲と収益化の方針を文書で決める | — | 対象外 | 本人の意思決定事項 |

---

## 第2章 ステージ設計

### 2.1 S1：コンテンツの天井拡張

#### 2.1.1 目的

稼働ノードを 28nm・14nm から 7nm まで広げ、EUV（L3）を買える・使えるようにする。あわせて、天井までの実時間を「変更前」と「変更後」の両方でヘッドレスで測り、数字で残す。

#### 2.1.2 7nm を稼働させるのに必要な変更

現状の確認：

| 項目 | 現状 | 根拠 |
|---|---|---|
| 稼働ノード | `["n28", "n14"]` | Catalog.swift:180 |
| ノード解放キー | `nodeUnlockKeys = ["n14": "node14"]` のみ | Engine.swift:1449 |
| 14nm の解放研究 | `unlock_14nm`、`.unlock("node14")`、前提 `unlock_immersion`、40 億円・3,600 秒 | Catalog.swift:713-718 |
| 7nm の移行ブロック | `Catalog.isPlayable` が偽だと「7nmは今後のアップデートで解放されます」 | Engine.swift:1467 |
| 7nm の NodeSpec | dies 150、Y_init 0.40、Y_max 0.90、learnWafers 2,000、パス `[70, 80, 80, 20, 18, 10, 1]`、EUV 時の露光 35、priceMultiplier 10.0、cogsAddition 0.06 | Catalog.swift:201-208 |
| 7nm に対応する装置 | L2・L3（露光）、D2（成膜）、E2（エッチ）、I1・I2（注入）、C1・C2（CMP）、Q2（検査）、P2（PKG） | Catalog.swift:236-303 の `supportedNodeIds` |

7nm の NodeSpec は DESIGN §5.2・§5.3 の値どおりにすでに入っている。全 7 工程に 7nm 対応の装置があり、検査は Q2（`unlock_eb` で解放済み）しか対応しないが、14nm 移行の時点で Q2 を解放できる。つまり、**7nm のラインは L2 の DUV 多重露光だけでも組める**（DESIGN §2.4「DUV多重露光でも可、EUVなら楽」と一致）。

変更内容：

| ファイル | 場所 | 変更 |
|---|---|---|
| Catalog.swift | `playableNodeIds`（180 行） | `["n28", "n14", "n7"]` にする。182 行のコメント「n7 以降は将来用」を「n5 以降は将来用」に直す |
| Engine.swift | `nodeUnlockKeys`（1449 行） | `["n14": "node14", "n7": "node7"]` にする。`nodeUnlockResearch`・`isNodeUnlocked`・`nodeSwitchBlockReason` はキーから引くので、それ以上の変更は要らない |
| Catalog.swift | `research`（645-720 行） | 研究「7nmプロセス」（`unlock_7nm`、`.unlock("node7")`、前提 `unlock_14nm`）と「EUV露光」（`unlock_euv`、`.unlock("L3")`、前提 `unlock_7nm`）を、14nm と同じ形式で足す。ほかの追加研究は §2.1.4 |
| Catalog.swift | L3 の定義（245-247 行） | `unlockResearchId: "unlock_euv"` を足す（`unlockNote: "研究「EUV露光」"` は既存）。L2 の `unlock_immersion`・Q2 の `unlock_eb` と同じ形 |
| Catalog.swift | n7 の NodeSpec | **変えない**。パス数は HeadlessCheck の P0（main.swift:898-899、7nm 279 ステップ・EUV 244 ステップ）が前提にしている。単価倍率などは寿命実測の結果を見てから判断する（§2.1.5 の手順 4） |

Engine.lockReasons（Engine.swift:957-982）は、`unlockResearchId` がある装置について「研究が必要（研究で解放）」と「対応ノード外」を返す。L3 に `unlockResearchId` が入れば、研究前は「研究「EUV露光」が必要（研究で解放）」、研究後・14nm 稼働中は「7nm で稼働」、7nm 稼働中は理由なし（購入可）になる。

#### 2.1.3 使用不能 8 機種の到達性（1 件ずつ）

| 機種 | 対応ノード | 解放研究 | 現状で使えない理由 | 7nm 解放後 | 追加で要る物 |
|---|---|---|---|---|---|
| L3 EUV露光機 | n7, n5, n3, n2 | なし（`unlockNote` だけ） | 対応ノードが稼働していない。解放研究が未実装で「準備中」 | **使える** | 研究「EUV露光」（`unlock_euv`）を新設し、L3 に `unlockResearchId` を付ける |
| L4 High-NA EUV露光機 | n3, n2 | なし（`unlockNote` だけ） | 対応ノードが稼働していない。研究も未実装 | 使えない | 3nm の解放と研究「High-NA EUV」。次のアップデートの対象 |
| D3 先端ALD装置 | n5, n3, n2 | なし | 対応ノードが稼働していない | 使えない | 5nm の解放。次のアップデートの対象 |
| E3 原子層エッチャ | n5, n3, n2 | なし | 同上 | 使えない | 5nm の解放。次のアップデートの対象 |
| I2 高エネルギー注入＋レーザーアニール | n7, n5, n3, n2 | なし（`unlockNote` も無い） | 対応ノードが稼働していない | **使える** | なし（7nm 稼働で購入可） |
| C2 先端CMP装置 | n7, n5, n3, n2 | なし（`unlockNote` も無い） | 同上 | **使える** | なし |
| Q3 AI欠陥分類検査装置 | n5, n3, n2 | なし | 対応ノードが稼働していない | 使えない | 5nm の解放。次のアップデートの対象 |
| P3 先端パッケージ | n5, n3, n2 | なし（`unlockNote` だけ） | 対応ノードが稼働していない。研究も未実装 | 使えない | 5nm の解放と研究「先端パッケージ」。次のアップデートの対象 |

S1 後に使える装置は 20 機種中 15 機種（12 → 15）。残る 5 機種（L4・D3・E3・Q3・P3）は「次のアップデート」の明示の対象にする。

製品・市場イベント：

| 対象 | 条件 | 7nm 解放後 |
|---|---|---|
| 製品「高性能チップ」 | L3 か L4 を 1 台、Q2 か Q3 を 1 台、いずれも現ノードで稼働中（Catalog.swift:327-332、`Engine.activeCount` は現ノードで稼働する装置だけ数える：Engine.swift:1375-1381） | **作れる**。7nm で L3 と Q2 を置けば条件を満たす |
| 市場イベント AI ブーム | `requiredNodeId: "n7"`（Catalog.swift:1437）。`Engine.eligibleMarketEvents` は現ノードの並び順位が n7 以上で抽選対象に入れる（Engine.swift:686-697） | **発生する**（7nm 稼働中のみ。14nm に戻すと対象外に戻る） |
| 市場イベント スマホ新機種 | `requiredNodeId: "n5"`（Catalog.swift:1455） | **到達不能のまま**。5nm を解放しない限り抽選されない。次のアップデートの対象 |

「次のアップデート」の明示（表示側の設計）：

- 判定の関数を 1 つ足す。`Catalog.isFutureModel(_ model: EquipmentModel) -> Bool`：`model.supportedNodeIds` に `playableNodeIds` のノードが 1 つも無ければ真。S1 後は L4・D3・E3・Q3・P3 が真になる。
- `Engine.lockReasons`（Engine.swift:957）の先頭で、`isFutureModel` が真なら `["次のアップデートで追加"]` だけを返す。いまの「対応ノード外（14nm非対応）」「研究で解放・準備中」は、将来の装置について出さない。S1 後は「準備中」の分岐（Engine.swift:976-978）に入る装置が無くなる。
- 建設ドロワー（BuildDrawer.swift:202-205 の並び）：将来の装置は工程フィルタの中で末尾に回し、タイルに時計アイコンと「次のアップデート」の a11y ラベルを付ける。タップ時のバナーは既存のとおり `lockReasons` を 1 行出す（BuildDrawer.swift:154-162）ので、文言は上の 1 行になる。
- ノードの移行：7nm の次の 5nm は、`nodeSwitchBlockReason` が既存の「5nmは今後のアップデートで解放されます」を返す。表記をそろえるため「次のアップデートで解放されます」に直す（HeadlessCheck にこの文字列を見るチェックは無い）。
- 図鑑：将来の装置の図鑑エントリは `.ownModel` で解放されるので、永久に未解放のまま。図鑑の未解放表示に「次のアップデートで登場」を添える（StatsView.swift の図鑑詳細。文言は【案】）。
- スマホ新機種：市場イベントの一覧を出す画面は無く、発生時のバナー（GameStore.swift:347-360）でしか見えない。画面上に並ばないので、表示側の対応は要らない。ストア説明文で触れるかは本人の提出作業。

#### 2.1.4 研究ツリーの拡張

DESIGN §5.7 のうち、7nm 世代に関わる物と、既存の効果の型（`ResearchEffect`：Catalog.swift:611-626）でそのまま書ける物だけを入れる。オフライン系は S3 が担当する（§2.3.3）。

S1 で追加する研究【案】：

| id | 名前 | 系統 | 効果 | 費用 | 所要時間 | 前提 | DESIGN §5.7 の値 |
|---|---|---|---|---|---|---|---|
| unlock_7nm | 7nmプロセス | 基盤 | `.unlock("node7")` | 150 億円 | 7,200 秒（2 時間） | unlock_14nm | 80 億円・30 分 |
| unlock_euv | EUV露光 | 基盤 | `.unlock("L3")` | 250 億円 | 10,800 秒（3 時間） | unlock_7nm | 120 億円・1 時間 |
| throughput_3 | スループット改善Ⅲ | 生産 | `.throughput(multiplier: 1.10)` | 80 億円 | 3,600 秒 | throughput_2 | 80 億円・30 分 |
| uptime_2 | 稼働率向上Ⅱ | 生産 | `.uptime(addition: 0.02)` | 50 億円 | 2,400 秒 | uptime_1 | 50 億円・20 分（+5%） |
| ramp_up_1 | ランプアップ高速化 | 生産 | `.learnWafers(multiplier: 0.8)` | 60 億円 | 2,700 秒 | throughput_2 | 30 億円・15 分 |
| spc | 統計的工程管理（SPC） | 品質 | `.yieldDefect(multiplier: 0.95)` | 100 億円 | 5,400 秒 | cleaning | 100 億円・45 分 |
| defect_map | 欠陥マップ解析 | 品質 | `.yieldDefect(multiplier: 0.93)` | 300 億円 | 10,800 秒 | spc | 400 億円・2 時間 |

入れない物と理由：第 2 研究室（`ResearchState.inProgressId` が単数：GameState.swift:183。状態の形が変わる）、スマート自動売却（新しい挙動）、倉庫拡張（`Engine.inventoryCap` が定数：Engine.swift:154）、歩留まり上限引き上げ（`ResearchEffect` に Y_max の型が無い）、5nm 以降と先端パッケージ・High-NA（次のアップデート）。

総量（オフライン系 4 件は S3、§2.3.3）：

| 時点 | 件数 | 費用合計 | 所要時間合計（直列） |
|---|---|---|---|
| 現行 | 10 件（効果 7・解放 3） | 153 億円 | 13,080 秒＝3 時間 38 分 |
| S1 後 | 17 件（効果 12・解放 5） | 1,143 億円 | 55,980 秒＝15 時間 33 分 |
| S3 後 | 21 件（効果 16・解放 5） | 1,653 億円 | 84,780 秒＝23 時間 33 分 |

研究は同時に 1 本で実時間で進むので、全研究を終えるには、待ち時間だけで最短でもほぼ 1 日かかる。長い研究（2〜3 時間）は「閉じる前に仕込んで、通知で呼ばれる」（S3）の材料にもなる。

極端なインフレにしない根拠：

- 既存の 10 件、28nm・14nm の NodeSpec、全装置の価格と性能、製品の単価・原価率、Engine の定数は変えない。既存セーブの資金・装置・収入は、S1 の前後で同じ値のまま。
- 新しい効果は既存と同じ型・同じ刻み。スループットの累積は 1.05 × 1.05 × 1.10 ≒ 1.21 倍、稼働率は 0.85 + 0.02 + 0.02 = 0.89、欠陥寄与は 0.95 × 0.95 × 0.93 ≒ 0.84 倍。どれも 1 件で収入を何倍にもする物ではない。
- 費用は既存の最高（14nm プロセス 40 億円）の 1.25〜7.5 倍。14nm → 7nm の単価倍率の段差は 3.5 → 10.0 の約 2.9 倍で、7nm 世代の研究はその世代の収入で払う前提で置いた【推定】。費用と時間は寿命実測（§2.1.5）の結果で調整し、調整幅は「天井到達時間の目安帯」に入れるためだけに使う。

#### 2.1.5 寿命実測プロトコル（最重要）

**天井到達の定義**

天井到達時刻 T_ceil は、次の条件がすべて初めて同時に成り立った仮想時刻。

| 条件 | ベースライン（現行バランス） | S1 後 |
|---|---|---|
| (a) 研究 | `Catalog.research` の全件が `completedIds` に入っている（10 件） | 全件（S1 時点 17 件。S3 後に 21 件で再測定） |
| (b) ノード | `fab.currentNodeId == "n14"` | `== "n7"` |
| (c) 学習飽和 | `learningWafers["n14"] ≥ 3 × learnWafers × 学習倍率`（学習曲線の残りが e⁻³ ≒ 5% 以下） | `learningWafers["n7"]` について同じ式（n7 の learnWafers 2,000） |
| (d) 主役の装置・製品 | なし | L3 が 1 台以上稼働し、`canSelectProduct("highperf")` が真 |

学習倍率は `Engine.researchEffects(state:).learnWafersMultiplier`（洗浄工程改善 0.8、S1 後はランプアップ高速化と合わせて 0.64）。

補助の記録：14nm 到達、7nm 到達、L3 導入、全研究完了、の各時刻。もう 1 つ、**停滞時刻**（スクリプトプレイヤーが 24 仮想時間続けて、研究も購入も移行もしなかった最初の時刻）も残す。天井より先に停滞が来たら、それも「やることが無くなる時刻」として報告する。

**測定方法：ヘッドレスのスクリプトプレイヤー**

HeadlessCheck へのチェック追加とは別枠の計測にする。判定帯を持たない計測なので、886 件の合否には混ぜない。

- 置き場所：`HeadlessCheck/LifetimeProbe/main.swift`（新規）。ビルドは README.md の HeadlessCheck と同じ `swiftc`（Models/*.swift ＋ Persistence/SaveManager.swift）に、この main.swift を差し替えて渡す。GameStore は SwiftUI を読むので使えない。プレイヤーの判断は Models の公開 API だけで書く。
- 仮想時計：`now` を `Date(timeIntervalSince1970: 1_800_000_000)` から始めて、自前で進める。研究と補助金は `now` を引数に取る（`startResearch`・`settleResearchIfDue`・`applySubsidy`・`settleSubsidyIfDue`）。`Engine.tick` の中の `settleSubsidyIfDue(state:)` は既定引数の `Date()`（実時刻）で呼ばれる（Engine.swift:560）が、仮想時刻を実時刻より先に置いておけば、tick 内で早まって交付されることはない。プローブは毎回 `settleSubsidyIfDue(state:now:)` を仮想時刻で呼ぶ。
- 乱数：`Engine.excursionRandomUnit`（Engine.swift:204）と `Engine.eventRandomUnit`（216）は差し替えられるので、シード付きの擬似乱数（SplitMix64 など）を入れる。市況のランダムウォークは `Double.random` 直書き（Engine.swift:548）で差し替えられないため、完全な再現はできない。**同じ条件で 5 回走らせ、中央値・最小・最大を報告する**。
- プレイ中：`Engine.tick(state:dtRealSeconds: 1.0)` を回し、5 仮想秒ごとに下の判断を 1 回行う。
- 不在：セッションとセッションの間は `Engine.offlineProgress(state:elapsedRealSeconds:)`（GameStore と同じく、先に研究・補助金を仮想時刻で精算する）。

判断の順序（毎回、上から 1 つだけ実行して次の判断機会へ）：

1. 異常が出ていれば、候補が 1 工程になるまで `revealExcursionHint`、1 工程になったら `applyExcursionCountermeasure`。答えは見ない（候補が絞れるまで払う）。
2. `canApplySubsidy(now:)` なら申請。
3. 研究が進行中でなければ、開始できる研究から次の優先で 1 件を選び、費用が資金の 60% 以下なら開始。優先：①`.unlock` 系（ノード・装置の解放）を費用の安い順、②オフライン系（`.offlineEfficiency`・`.offlineCap`）、③残りを費用の安い順。
4. ノード移行：次のノードが解放済みなら、移行先で止まる工程（`Engine.stoppedProcesses(state:atNode:)`）ごとに、移行先で動く最安の機種の価格を足し、資金がその 1.2 倍以上になったら `requestNodeSwitch(.drain)`。切替が終わった次の判断から、止まった工程の最安機種を `Engine.buy` で買う（移行前は対応ノード外で買えない：Engine.swift:962-971）。元のノードには戻らない。
5. 製品：選べる製品のうち `Engine.derived(state:asProduct:)` の収入/分が最大の物へ切り替える（現製品より 5% 以上高い場合だけ）。
6. 律速への増設：律速工程の機種のうち、買えて、足すとライン WPH が上がる最安の機種を買う（`GameStore.bottleneckPurchase` と同じ規則：GameStore.swift:453-465。`Engine.lineWPHAfterAdding` を使う）。ただし買った後の資金が「次に優先する研究の費用 × 0.5」を下回るなら買わない。7nm で `unlock_euv` 済みなら、露光の候補に L3 を含める。
7. `Engine.buy` が倉庫に入れた（置ける空きが無い）場合は、`canExpandFab` で増床し、`Engine.autoPlaceOrigin` の位置へ `placeStoredTool` で置く。
8. 何も無ければ、律速工程の装置で `lineWPHAfterUpgrading` が上がる物を、費用が資金の 50% 以下なら改良する。

プレイ時間と不在時間の配分（2 つの型を両方測る）：

| 型 | 1 日のセッション | 1 日のプレイ時間 | 初日 |
|---|---|---|---|
| 標準 | 07:30 に 10 分、12:30 に 10 分、19:00 に 30 分、22:30 に 15 分。残りは不在 | 65 分 | 最初のセッションを 30 分にする |
| 放置寄り | 08:00 に 10 分、21:00 に 10 分。残りは不在 | 20 分 | 同上 |

打ち切りは仮想 30 日。届かなければ「30 日以内に未到達」と、その時点の (a)〜(d) の達成状況を出す。

出力：`verify/lifetime/<段階>-<型>-<シード>.csv`（仮想時刻、資金、ノード、完了研究数、ライン WPH、ライン歩留まり、収入/分、装置台数、異常の発生数と解決数）と、`verify/lifetime/summary-<段階>.md`（T_ceil と補助の時刻の中央値・最小・最大）。プローブ 1 回の実行時間も記録する。

**実施手順（この順番を守る）**

1. **ベースラインを先に測る。** S1 の変更を入れる前のツリーで、プローブをビルドして 2 型 × 5 回を走らせる。条件はベースラインの列。プローブは現行の公開 API だけで書く（研究の優先は `Catalog.research` から動的に決めるので、S1 後もそのまま使える）。
2. S1 を実装し、HeadlessCheck を通す（第 3 章）。
3. **S1 後に同じプローブで再測定する。** 条件は S1 後の列。
4. **前後を比べる。** ベースラインと S1 後の T_ceil・停滞時刻・14nm 到達時刻を表にする。14nm 到達までの時刻がベースラインと大きく変わっていないこと（既存バランスを壊していないこと）も見る。レビューの目安「放置込みで 1 週間以上」に対して、標準型の中央値がどこにあるかを書く。届かない場合、S1 で動かしてよいのは §2.1.4 で新設した研究の費用・時間と、n7 の `priceMultiplier`・`learnWafers` だけ（n7 のパス数は P0 チェックの前提なので動かさない）。調整したら 3 からやり直す。
5. S3 を入れた後、S3 の研究 4 件を含めて 3 をもう 1 回行う（オフラインの効率・上限が変わるので、放置寄りの型で差が出るはず）。

#### 2.1.6 既存セーブ互換（schemaVersion 4）

- S1 はセーブの形を変えない。新しい研究 id は `research.completedIds` に入るだけで、`ResearchState` の decode（GameState.swift:198-205）は変わらない。schemaVersion は 4 のまま。
- 既存セーブで L3 を持っているものは無い（これまで買えなかった）。
- 既存セーブの現ノードが n14 で、S1 後に研究「7nmプロセス」が見える。移行するかはプレイヤーが決める。
- 確認方法：HeadlessCheck の `fixture-v4.json`（R1 の fixture、tutorialStep などのキーを持たない (22) より前の v4 セーブ）を S1 後のコードで decode し、①decode できる、②`completedIds` が空、③現ノードが n28、④`nodeSwitchBlockReason(toNodeId: "n7")` が「研究「7nmプロセス」が必要です」、を確かめるチェックを足す。

#### 2.1.7 追加する HeadlessCheck チェック案（S1）

- `Catalog.isPlayable("n7")` が真、`isPlayable("n5")` が偽。
- 研究前は 7nm へ移行できず、理由に「研究」を含む。`unlock_7nm` 完了で移行可能になる（0.5.0 の 14nm と同じ形）。
- `unlock_euv` 前の L3 の `lockReasons` に「研究「EUV露光」が必要」、完了後・14nm 稼働中は「7nm で稼働」、7nm 稼働中は理由なし。
- 7nm 移行の収支：0.5.0 と同じ作りで、移行直後の収入比（7nm / 14nm）と学習後の収入比を出す。判定帯は 14nm と同じ「直後 0.5〜1.1、学習 2,000 枚で 1.0 超」を**新規チェックとして**置く案。寿命実測（手順 4）の前に帯を確定させず、実測値を見てから決める。
- 7nm で L3 と Q2 が稼働していると `canSelectProduct("highperf")` が真。
- 7nm では AI ブームが `eligibleMarketEvents` に入り、スマホ新機種は入らない（P6 の main.swift:2645-2648 と同じ条件を、手で `currentNodeId` を書き換えるのではなく実際の移行で確かめる）。
- `isFutureModel` が真になるのは L4・D3・E3・Q3・P3 の 5 機種だけ。その `lockReasons` は「次のアップデートで追加」の 1 行。
- 研究の総数・費用合計・所要時間合計が §2.1.4 の表の値。
- fixture-v4 の互換（§2.1.6）。

#### 2.1.8 リスクと未確定事項

- 7nm の収入バランスは手計算しかない【推定】。DUV（L2、7nm で露光 70 パス）と EUV（L3、35 パス）の差、Q2 の WPH 15 が検査の律速になりうること（Catalog.swift:287-290）は、実測で見る。
- マイルストーン（「7nm到達」「EUV導入」など）は足したいが、HeadlessCheck の main.swift:282 が `Catalog.milestones.count == 21` を固定で見ている。S1 では足さず、足すなら衝突として先に調整する（第 3 章の衝突一覧 K-6）。
- 研究カード（ResearchCard.swift）の項目が 10 → 21 件になる。系統ごとのリストの長さは View スイープで確かめる。

---

### 2.2 S2：新規プレイヤー導入

#### 2.2.1 ようこそカードの判定を直す

現状：

- 条件は `loadedOriginalVersion != nil && !state.didShowMapRebuildNotice`（GameStore.swift:1045-1047）。
- `loadedOriginalVersion` は `SaveManager.lastLoadedOriginalVersion`（SaveManager.swift:15・89）で、セーブを読めた時はその schemaVersion、新規開始では nil。
- 新規プレイヤーは初回起動で nil なので出ない。2 回目の起動では、自分の v4 セーブを読むので 4 が入り、`didShowMapRebuildNotice` は false のままなので、移行告知「マップ中心になりました」（FacilitySheets.swift:387）が出る。

新旧を分ける根拠にする実在のキー：

- `didShowMapRebuildNotice` は R1（マップ中心化）で足したキー（design/r1-implementation-log.md:38「追加は `didShowMapRebuildNotice` のみ（decodeIfPresent、既定 false）」）。GameState は synthesized の CodingKeys で全プロパティを書き出すので、R1 以降に作られたセーブには必ずこのキーがある。
- R1 より前のセーブにはこのキーが無い。HeadlessCheck の `fixture-v4.json` がその例で、キーが無いことを main.swift:2033 が前提にしている。
- したがって「セーブにこのキーが無い」＝マップ中心化より前の版を遊んでいたプレイヤー、と判定できる。

変更内容：

| ファイル | 変更 |
|---|---|
| GameState.swift | フィールドを 2 つ足す。`needsMapRebuildNotice: Bool`（memberwise 既定 false）と `didShowIntroCard: Bool`（memberwise 既定 false）。CodingKeys に追加 |
| GameState.swift の `init(from:)`（108 行〜） | `needsMapRebuildNotice`：キーがあればその値、無ければ `!container.contains(.didShowMapRebuildNotice)`。`didShowIntroCard`：キーが無ければ **true**（既存セーブには導入カードを出さない。`tutorialStep` の `?? 5` の番兵と同じ作法：GameState.swift:484） |
| GameStore.swift:1045-1047 | `shouldShowWelcomeCard` を `state.needsMapRebuildNotice && !state.didShowMapRebuildNotice` に替える。`loadedOriginalVersion` はこの判定に使わない（`shouldShowScaleNotice` の判定には残す） |
| GameStore.swift | `shouldShowIntroCard: Bool { !state.didShowIntroCard }` と `dismissIntroCard()`（`didShowIntroCard = true; save()`）を足す |
| GameStore.swift:1049-1052 | `dismissWelcomeCard()` で `needsMapRebuildNotice = false` も立てる |
| ContentView.swift:431-437 | `presentWelcomeIfNeeded()` を、導入カード → 移行告知の順に 1 枚ずつ出す形にする。呼び出し元（123 行の `onDismiss`、151 行の `onAppear`）はそのまま |
| FacilitySheets.swift:378〜 | `WelcomeCardView` に種別（`.intro`／`.mapRebuild`）を渡す。`.mapRebuild` は現行の文言のまま |

組み合わせの結果：

| プレイヤー | needsMapRebuildNotice | didShowIntroCard | 出るカード |
|---|---|---|---|
| 新規（`GameState.initial`） | false | false | 初回起動で導入カード。2 回目以降は何も出ない |
| R1 より前のセーブ（キー無し） | true | true（キー無し） | 移行告知を 1 回 |
| R1〜(25) のセーブ（告知を閉じた） | false（`didShowMapRebuildNotice` キーあり） | true（キー無し） | 何も出ない |
| R1〜(25) のセーブで、(24) の不具合で移行告知を見て閉じた新規プレイヤー | false | true | 何も出ない（再度は出さない） |
| 設定から新規開始（`resetGame`） | false | false | 導入カード |

導入カードの文言【案、本人判定】：タイトル「第1ファブへようこそ」、3 行「赤枠の装置がラインの速さを決める」「建設で装置を置いて流れを増やす」「異常が出たら欠陥分析で原因を探す」、ボタン「始める」。ゲーム画面の句点なしの規則（ui-redesign §1.3-1）に合わせ、各行に句点を付けない。

#### 2.2.2 ミッション段 3・段 4 の是正

現状：

- 段 3 は `state.subsidy.totalInvestedYen > 0`（Engine.swift:2797-2799）。何を買っても通る。
- 段 4 は `isLineConnected`（寸断が無く WPH > 0：Engine.swift:2191-2196）。初期ラインは接続済みなので、`GameStore.evaluateR2AfterTick` の while ループ（GameStore.swift:302-305）が段 3 を通した同じ評価で段 4 も通す。
- 段 0〜2 は UI イベントで `advanceTutorial`（GameStore.swift:1026-1029）が進める。

新しい判定：

| 段 | 文言（MissionText.steps、GoalStrip.swift:9-15。各 9 字以内） | 判定 |
|---|---|---|
| 3 | 「律速に装置を置く」 | 段 3 に入った時点からライン WPH が 0.05 以上上がり、かつ設備投資額が増えた |
| 4 | 「レールを延ばす」 | 段 3 に入った時点から `stats.railCellsBuilt` が 1 以上増え、かつ寸断なし・WPH > 0・未接続の装置なし |

基準値の持ち方：

- `Stats.noteTriggerMemo`（`[String: Double]`、GameState.swift の Stats。既存の `ms.lastStallGameHours` と同じ置き場）に、段 3 に入った時点の値を 3 つ記録する。キーは `tut.base.wph`・`tut.base.invest`・`tut.base.rail`。保存形式は変わらない（既存の辞書に入るだけ）。
- 記録する場所は `GameStore.advanceTutorial`（段 2 → 3 に進めた直後）。`Engine.tutorialStepSatisfied` は記録を読むだけにする（Engine は状態判定、GameStore はイベントの記録、という今の分担どおり）。
- 段 4 の「未接続の装置なし」は、`Engine.layoutProblems` に `.unconnectedInput`／`.unconnectedOutput` が無いこと。`isLineConnected` は `.lineBreak` しか見ない（Engine.swift:2192-2195）ので、未接続を見る条件を足す。
- 記録が無い場合（段 3・4 の途中でアップデートした既存セーブ）は、GameStore の起動時（init の末尾）に、段が 3 か 4 で記録が無ければ、その時点の値で記録する。

(25) の自動レールとの関係：

- 建設ドロワーで機種を選び、空き地へ置くと、(25) の `GameStore.buildAndConnect`（GameStore.swift:841-898）が計画レールを `Engine.setRail` で敷き、`railCellsBuilt` が増える（Engine.swift:1248-1251）。律速の工程の装置を空き地に置けば、段 3（WPH が上がる）と段 4（レールが新しく敷かれる）が 1 回の確定で両方通る。プレイヤーは置き場所を選び、プレビューでレールと費用を見てから確定するので、「自分でラインを伸ばした」操作になる。
- 既存レールに接する場所へ置いた場合はレールが増えないので、段 4 が残る。GoalCard（目標ストリップをタップした時のカード）に「空き地に置くとレールも引かれる」と 1 行足す。自動レールを切っている人は、レールモードでなぞって敷く（既存の操作）。
- 完成ラインで始める作りは変えない。最初の数分の「作る」体験は、段 3・4 の 1 回の建設で起こす。

既存プレイヤーの扱い：

- `tutorialStep` が 5 のセーブ（完了済み、または R2 より前の番兵 5：GameState.swift:484）は段を評価しないので、影響なし。
- 段 3・4 の途中のセーブは、上の「記録が無い場合」で基準を取ってから新しい判定に従う。すでに段 3 の WPH 上昇を満たしていた人も、基準を取り直すので、もう 1 回の建設が要る（ミッションの途中の人だけで、影響は小さい）。

段 3 を変えない案（衝突回避の代替）：HeadlessCheck main.swift:2363 は、律速でない機種を買った状態（`r2Bought`：main.swift:2182-2186）で段 3 が真になることを見ている。段 3 の判定を「WPH が上がった」に変えると、このチェックは偽になる。段 3 を現行（投資額 > 0）のまま残し、段 4 だけ変える案も成り立つ。どちらにするかはコーディネーターの判断事項として第 3 章の衝突一覧（K-4）に載せた。設計者としては、レビュー第 2 位（段 3 は 1 円使えば通る）を直すため、段 3 も変える案を推す。

#### 2.2.3 既存セーブ互換

- 追加は GameState の 2 フィールドだけで、どちらも decodeIfPresent。schemaVersion は 4 のまま。
- `fixture-v4.json` で `needsMapRebuildNotice == true`、`didShowIntroCard == true`、`didShowMapRebuildNotice == false`（既存の main.swift:2033 はそのまま通る）になることをチェックで確かめる。

#### 2.2.4 追加する HeadlessCheck チェック案（S2）

- `GameState.initial()` は `needsMapRebuildNotice == false`、`didShowIntroCard == false`。
- `GameState.initial()` を encode → decode しても両方 false のまま（新規プレイヤーの 2 回目の起動で移行告知が出ない）。
- fixture-v4（キー無し）を decode すると `needsMapRebuildNotice == true`、`didShowIntroCard == true`。
- `didShowMapRebuildNotice: true` を持ち `needsMapRebuildNotice` キーの無いセーブは `needsMapRebuildNotice == false`。
- 段 3：基準記録後、律速でない工程に置いても偽、律速の工程に置いて WPH が上がると真。
- 段 4：基準記録後、初期ライン（接続済み）では偽。`Engine.setRail` で 1 セル敷き、未接続が無ければ真。未接続の装置が残っていれば偽。

（`GameStore` は SwiftUI を読むので HeadlessCheck で動かせない。基準の記録は、チェック側で `noteTriggerMemo` に直接書いて `Engine.tutorialStepSatisfied` を確かめる。）

#### 2.2.5 リスクと未確定事項

- 導入カードの文言と、段 3・4 の文言は本人の実機判定が要る。
- 初期の床に、律速の工程の装置を「空き地に置いてレールが引ける」場所が残っているかは、(25) の自動レールの探索範囲（LinePlanner.swift の `searchRadius` 12 セル・新設 24 セルまで）次第。テンプレートの初期状態で 1 か所以上あることを HeadlessCheck で確かめる（LinePlanner は Foundation だけで書かれているので、HeadlessCheck に足してコンパイルできる見込み。ただし line-build-log.md によれば未確認）。

---

### 2.3 S3：リテンション最低限＋付随修正

#### 2.3.1 ローカル通知

対象は 2 件に絞る。

| 通知 | いつ予約するか | 発火時刻 | 取り消し |
|---|---|---|---|
| 研究完了 | `GameStore.startResearch`（GameStore.swift:983-987）で開始に成功した時。起動時（`GameStore.init`）に研究が進行中なら予約し直す | `inProgressStartedAt + durationSeconds`。研究は実時間で進む（前提の確認 3）ので、この時刻がそのまま完了時刻になる | 起動中に完了を精算した時（`settleResearchIfDue` が id を返した時）は、配信済み・予約中を消す。新規開始（`resetGame`）で全部消す。研究の取りやめの関数は無いので、その条件は無い |
| オフライン上限到達 | `handleScenePhase(.background)`（GameStore.swift:259-261）で、`derived.lineWPH > 0` の時だけ | `Date() + Engine.offlineCapSeconds(state:)` | `.active` に戻った時（GameStore.swift:241）に予約中・配信済みを消す。新規開始で全部消す |

市場イベントは対象外：`Engine.updateMarketEvents` はプレイ中の tick からしか呼ばれず、`OfflineProgress.advance` は残り時間を減らすだけで新規発生させない（OfflineProgress.swift:167-173）。不在中に始まるイベントが無いので、知らせる物が無い。

実装：

- 新規ファイル `FabTycoon/ViewModels/NotificationScheduler.swift`（`import UserNotifications`）。関数は `requestAuthorization(completion:)`、`scheduleResearchCompletion(name:at:)`、`cancelResearchCompletion()`、`scheduleOfflineCap(at:)`、`cancelOfflineCap()`、`cancelAll()`。識別子は `research.complete` と `offline.cap` の 2 つ（同じ識別子で予約すると置き換わるので、予約し直しも同じ関数で済む）。
- 予約は `UNTimeIntervalNotificationTrigger`（発火時刻 − 現在。0 以下なら予約しない）。
- 起動中に通知を出さない：`UNUserNotificationCenter` の delegate を設定しなければ、アプリが前面にある間は通知が表示されない。delegate は置かない。起動中の研究完了は既存のバナー（`knownResearchIds` の差分）で伝わる。
- 文言【案】：研究完了「研究「◯◯」が完了しました」。上限到達「放置で進む時間の上限（◯時間）に達しました」。

許可の導線：

- 勝手に許可ダイアログを出さない。設定画面（`SettingsView`、ContentView.swift:470〜）に「通知」のセクションを足し、トグル 1 つ（「研究完了・放置上限を知らせる」）を置く。
- トグルをオンにした時だけ `requestAuthorization(options: [.alert, .sound])` を呼ぶ。許可されなければトグルをオフに戻し、脚注に「iOS の設定アプリで通知を許可してください」を出す（設定画面の脚注は句点なしの 1 文：ContentView.swift の既存脚注の作法）。
- オフにしたら `cancelAll()`。
- 保存：`@AppStorage("notificationsEnabled")`、既定 false。セーブ（GameState）には入れない（`autoRailEnabled` と同じ扱い：line-build-log.md の U4）。GameStore からは `UserDefaults.standard.bool(forKey:)` で読む。

pbxproj への影響：

- `NotificationScheduler.swift` を登録する。既存の最終 ID は `A1000000000000000000002F`／`B1000000000000000000002F`（LinePlanner.swift）なので、`A10000000000000000000030`（PBXFileReference）・`B10000000000000000000030`（PBXBuildFile）を使い、ViewModels グループと Sources ビルドフェーズに足す（LinePlanner.swift と同じ書き方）。
- UserNotifications フレームワークは `import` による自動リンクで足りる見込みで、Frameworks ビルドフェーズ（pbxproj の `F10000000000000000000002`）は変えない。ローカル通知は Info.plist のキーも要らない。どちらも実ビルドで確かめる事項。

#### 2.3.2 おかえりシートの拡張

伝播経路（現状）：

1. `OfflineProgress.advance` が `SimOfflineReport.lineJammed` を計算する（OfflineProgress.swift:37・146-154・229）。
2. 画面用の `OfflineReport`（Engine.swift:120-129）には項目が無い。
3. 詰め替えは 2 か所あり、どちらも lineJammed を捨てる：`Engine.offlineProgress`（Engine.swift:789-805、HeadlessCheck が使う）と `GameStore.advanceOffline`（GameStore.swift:475-487、アプリが使う）。中身は同じ。
4. シート（`OfflineReportSheet`、ContentView.swift:578〜）は、復帰時点の問題件数で代用している（ContentView.swift:125）。

変更内容：

| ファイル | 変更 |
|---|---|
| Engine.swift:120-129 | `OfflineReport` に `var lineJammed: Bool = false`、`var yieldBefore: Double = 0`、`var yieldAfter: Double = 0`、`var completedResearchId: String? = nil` を足す（既定値付きなので既存の初期化はそのまま通る） |
| Engine.swift:789-805 | `Engine.offlineProgress` で、advance の前後に `derived(state:).lineYield` を取って `yieldBefore`／`yieldAfter` に入れ、`report.lineJammed` を渡す |
| GameStore.swift:475-487 | `advanceOffline` の本体を `Engine.offlineProgress` の呼び出しに置き換え、詰め替えを 1 か所にする |
| GameStore.swift:183・245 | `settleResearchIfDue` の戻り値（完了した研究の id）を受け、オフライン報告ができたら `completedResearchId` に入れる |
| ContentView.swift:578〜 | `lineJammed` なら赤い行「不在中にラインが止まっていた」（後半は売上なし）。歩留まりは「前 → 後」の 1 行（差が 0.1pt 未満なら出さない）。研究完了は研究名の 1 行。576 行のコメント「OfflineReport に項目が無いので、復帰時点の問題で代える」を直す |

取れる範囲と取れない範囲：

| 項目 | 取れるか | 理由 |
|---|---|---|
| 詰まっていたか（lineJammed） | 取れる | `SimOfflineReport` にすでにある |
| 歩留まりの前後 | 取れる | オフライン中も `learningWafers` が増える（OfflineProgress.swift:174、外挿分を含む）ので、advance 前後の `derived(state:).lineYield` の差が学習による変化になる。取れるのは理論値（HUD と同じ物差し）。外挿区間はロットが実在しないので、ロット単位の実測歩留まりは本シミュレーション区間（`sim.stats.sumLotYield`）の分しか無い。表示は理論値にそろえる |
| 研究完了 | `OfflineProgress` からは取れない。GameStore で取れる | 研究は `Date` 基準で、`OfflineProgress` は研究に触らない（OfflineProgress.swift:7「研究・補助金は実時間精算のまま」）。精算は GameStore が advance の前に行う（GameStore.swift:183・245）ので、その戻り値を報告に入れる。研究は同時 1 本なので、1 回の不在で完了するのは多くて 1 件 |
| 終わった市場イベント | 取れる（今回は入れない） | OfflineProgress.swift:168-173 で期限切れを外しているので、外した id を返せる。条件 4 に無いので見送る |

#### 2.3.3 オフライン上限・効率の研究拡張

既存の 2 件（`transport` 効率 +10%、`offline_cap_1` 上限 +2 時間）と定数（`baseOfflineCapSeconds` 4 時間、`baseOfflineEfficiency` 0.5：Engine.swift:158-160）は変えない。HeadlessCheck の main.swift:474-478 と P3（main.swift:1270-1294）が、この 2 件を終えた状態の 0.6・21,600 秒を前提にしているため。新しい研究を 4 件足す（S1 の研究とは系統「運用」で分かれ、重ならない）。

| id | 名前 | 効果 | 費用 | 所要時間 | 前提 |
|---|---|---|---|---|---|
| night_shift | 夜間無人運転 | `.offlineEfficiency(addition: 0.20)` | 50 億円 | 3,600 秒 | transport |
| lights_out | 無人ファブ | `.offlineEfficiency(addition: 0.20)` | 200 億円 | 10,800 秒 | night_shift |
| offline_cap_2 | オフライン上限Ⅱ | `.offlineCap(additionalSeconds: 10_800)` | 60 億円 | 3,600 秒 | offline_cap_1 |
| offline_cap_3 | オフライン上限Ⅲ | `.offlineCap(additionalSeconds: 10_800)` | 200 億円 | 10,800 秒 | offline_cap_2 |

数値の変化：

| 項目 | 前 | 後（全研究完了時） | 理由 |
|---|---|---|---|
| オフライン上限 | 4h ＋ 2h ＝ 6h | 4h ＋ 2h ＋ 3h ＋ 3h ＝ 12h | DESIGN §2.8「研究で8h→12h」。8 時間寝ても上限に当たらない |
| オフライン効率 | 50% ＋ 10% ＝ 60% | 50% ＋ 10% ＋ 20% ＋ 20% ＝ 100% | DESIGN §2.8「研究で75%→100%」。既存の +10% を残すため、刻みは +20% × 2 にした |
| 研究の件数・費用・時間 | S1 後 17 件・1,143 億円・55,980 秒 | 21 件・1,653 億円・84,780 秒 | §2.1.4 の表 |

計算量への影響：12 時間 × 100% は実効 432,000 ゲーム分になるが、本シミュレーションは `OfflineProgress.stepBudget` 120,000 ステップで頭打ちで、残りは外挿（OfflineProgress.swift:131・157-161）。メインスレッドの所要時間の上限は今と同じ。ただし外挿の比率が大きくなる（432,000 分中 312,000 分）。外挿は計測窓のレートを固定で伸ばすので、不在中の学習による歩留まりの上昇は外挿区間に反映されない（売上がやや少なめに出る方向）【推定】。

#### 2.3.4 M-3：オフラインに排出モードと発生中の異常を反映する

方針：**発生中の異常は反映する。新規の異常はオフライン中に発生させない。**

`OfflineProgress.advance` の SimCore 準備部（OfflineProgress.swift:123-128 の後）に、tick（Engine.swift:575-585）と同じ設定を足す。

```swift
sim.releasesEnabled = state.fab.nodeSwitch.pendingNodeId == nil
if let excursion = state.activeExcursion, let spec = Catalog.excursion(id: excursion.specId) {
    sim.excursionToolId = excursion.causeToolId
    sim.excursionDefectMultiplier = spec.defectMultiplier
}
```

排出中の扱い：

- 排出中に閉じると、不在中はロットを流し切り、新しい投入はしない。切替の確定は、復帰後の最初の tick が `sim.lots.isEmpty` を見て行う（Engine.swift:658-661）。
- 流し切った後は計測窓のスループットが 0 になり、今の判定では `jammed = true` になる（OfflineProgress.swift:154）。これは詰まりではないので、`!sim.releasesEnabled && sim.lots.isEmpty` の時は `jammed = false` にする。
- 外挿の条件（OfflineProgress.swift:159）に `sim.releasesEnabled` を足す。排出中は外挿しない（投入が止まっているので、窓のレートで伸ばすと実在しない生産を数える）。
- ファイル冒頭のコメント（OfflineProgress.swift:7・215「異常は発生しない」）を「新規の異常は発生しない。発生中の異常は反映する」に直す。

既存チェックとの関係：main.swift:823-838「オフラインでは発生・進行しない」は `activeExcursion` の状態が変わらないこと、新規に発生しないことを見ている。今回の変更は `activeExcursion` を書き換えないので通る見込み。

#### 2.3.5 M-4：切替時に精算単価を置き直す

`Engine.completeNodeSwitch`（Engine.swift:1569-1590）の末尾（`state.fab.sim` を作り直した後）と、`Engine.switchProduct`（Engine.swift:1408-1417）の `currentProductId` 代入の後に、次を足す。

```swift
state.market.recentAvgPriceYen = derived(state: state).currentPriceYen
```

`currentPriceYen` は tick が精算に使う価格と同じ値（Engine.swift:565 の `livePriceYen`）。現在の代入は Engine.swift:648 と 679 の 2 か所だけで、どちらも 0.1 ずつ寄せる式なので、切替直後に置き直す箇所は他に無い。

#### 2.3.6 PrivacyInfo.xcprivacy

ファイル：`FabTycoon/PrivacyInfo.xcprivacy`（新規）。中身は最小にする。

```xml
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>NSPrivacyTracking</key>
    <false/>
    <key>NSPrivacyTrackingDomains</key>
    <array/>
    <key>NSPrivacyCollectedDataTypes</key>
    <array/>
    <key>NSPrivacyAccessedAPITypes</key>
    <array>
        <dict>
            <key>NSPrivacyAccessedAPIType</key>
            <string>NSPrivacyAccessedAPICategoryUserDefaults</string>
            <key>NSPrivacyAccessedAPITypeReasons</key>
            <array>
                <string>CA92.1</string>
            </array>
        </dict>
    </array>
</dict>
</plist>
```

- 申告する API は UserDefaults だけ。コード中のほかの理由申告対象（ファイルのタイムスタンプ、起動時間、ディスク容量など）を `attributesOfItem`・`modificationDate`・`systemUptime`・`volumeAvailableCapacity` などで探したが、該当は無かった。セーブは `SaveManager` がファイルの読み書きだけで行っている。
- pbxproj：`A10000000000000000000031`（PBXFileReference、`path = PrivacyInfo.xcprivacy`、種別は Xcode が付ける `text.xml` の見込み）、`B10000000000000000000031`（PBXBuildFile、`in Resources`）。FabTycoon グループと Resources ビルドフェーズ（`F10000000000000000000003`、Assets.xcassets と同じ所）に足す。
- 確認：VM では Python の `plistlib` で読めること、Mac では `plutil -lint`。実ビルド後に .app の中に `PrivacyInfo.xcprivacy` が入っていることを見る。

#### 2.3.7 C-1 の参考計測（実機ではない）

- 寿命実測のプローブ（§2.1.5）に計測モード（引数 `--offline-timing`）を足す。
- 状態は 2 つ：①`GameState.initial()` に S3 の研究まで全部完了させた物（上限 12 時間・効率 100%）、②HeadlessCheck R3 の 60 台・レール 300 セル以上の性能用レイアウト（main.swift:2515-2570 の組み立てを写す）に同じ研究を完了させた物。
- それぞれ `OfflineProgress.advance(state:elapsedRealSeconds: 43_200)` を 3 回測り、`ContinuousClock` で所要時間の最小・中央値を出す。本シミュレーションは 120,000 ステップで頭打ちになる。
- 結果は「この VM（Linux）の値で、実機の値ではない」と明記して残す。実機の計測は申し送り。

#### 2.3.8 既存セーブ互換（S3）

- `OfflineReport` は保存しない。通知の設定は UserDefaults。研究 4 件は `completedIds` に入るだけ。GameState の形は変わらない。

#### 2.3.9 追加する HeadlessCheck チェック案（S3）

- S3 の研究 4 件を全部終えると `offlineEfficiency == 1.0`、`offlineCapSeconds == 43_200`。既存の 2 件だけなら 0.6・21,600 のまま（既存チェックと同じ値を、別の状態で再確認）。
- 50,000 秒の不在は 43,200 秒で頭打ち。
- `Engine.offlineProgress` の `OfflineReport.lineJammed` が `SimOfflineReport` と一致（寸断を作った状態で true、定常で false）。
- 学習が進む状態で `yieldAfter ≥ yieldBefore`。
- M-3：排出予約中にオフラインを進めると投入が増えない（`releasedWafers == 0`）。ロットが流し切られ、`lineJammed == false`。復帰後の 1 tick で移行が確定する。
- M-3：異常発生中のオフラインは、異常なしの同じ状態より純収入が少ない。`activeExcursion` は前後で変わらない。
- M-4：14nm へ切り替えた直後の `recentAvgPriceYen` が `derived.currentPriceYen` と一致。製品切替でも同じ。

#### 2.3.10 リスクと未確定事項

- 通知の文言と、設定画面の並び。
- 研究完了の通知を、起動中に完了した場合に配信済みから消す処理が、iOS の通知センターでどう見えるかは実機でしか確かめられない。
- `PrivacyInfo.xcprivacy` の pbxproj 上の種別（`text.xml`）は、Xcode で新規作成した場合の記述と照合する。

---

### 2.4 S4：歩留まりの戦いを遊びに

#### 2.4.1 異常の頻度の再設計

時間の換算：`gameMinutesPerRealSecond = 10`（Engine.swift:153）、`realSecondsPerGameHour = 60 / 10 = 6`（Engine.swift:156）。ゲーム内 1 時間＝実 6 秒。`gameHoursElapsed` はプレイ中の tick だけで進み、オフラインでは進まない（GameState.swift:15、OfflineProgress.swift:215）。

| 定数 | 前 | 後 | 実時間（プレイ時間） | 理由 |
|---|---|---|---|---|
| `excursionGraceGameHours`（Engine.swift:196） | 240 | 240（変えない） | 24 分 | 序盤の 1 回目は下の「導入の異常」で確実に起こすので、通常の抽選の猶予は今のままでよい。`GameState` の既定値 240（GameState.swift:30・127）と HeadlessCheck main.swift:727 の前提もそのまま |
| `excursionMeanIntervalGameHours`（198 行） | 1,500 | 900 | 2.5 時間 → 1.5 時間 | 標準型（1 日 65 分）だと、今は 2 日強に 1 回【推定】。1.5 時間なら 1 日強に 1 回。主題の片方に、毎日 1 回は出会うようにする |
| `excursionCooldownGameHours`（200 行） | 900 | 600 | 1.5 時間 → 1 時間 | 間隔の期待値を下げた分、解決直後の静かな時間も比例で縮める（900/1,500 ≒ 600/900） |
| 導入の異常の最早時刻（新設 `guidedExcursionEarliestGameHours`） | — | 60 | 6 分 | ミッション（約 3 分：レビュー §3.1）を終えてから、少し間を置いて出す |
| 導入の異常の救済時刻（新設 `guidedExcursionFallbackGameHours`） | — | 200 | 20 分 | ミッションが終わらなくても、24 分より前に 1 回出す |

うるさくなりすぎないための制約（既存）：`maybeStartExcursion` は `activeExcursion == nil` の時しか抽選しない（Engine.swift:2013）ので、同時に 2 件は起きない。解決すると `nextExcursionEarliestGameHours = gameHoursElapsed + cooldown`（Engine.swift:1977）。未解決の異常は消えないので、放っておく限り次は来ない。オフライン中は発生しない（M-3 の後もこの点は同じ）。

#### 2.4.2 序盤の異常を必ず 1 回起こす（導入の異常）

グレースを縮めるだけでは「必ず」にならない（抽選は確率で、平均 1.5 時間でも 24 分以内に当たる確率は 1 − e^(−240/900) ≒ 23%【推定】）。そこで、抽選とは別に、1 回だけ確定で起こす。

- 新しいフィールド：`Stats.guidedExcursionDone: Bool`。memberwise 既定 false、decode でキーが無ければ **true**（既存セーブには起こさない。`tutorialStep ?? 5` と同じ作法）。
- `Engine.maybeStartExcursion`（Engine.swift:2012）の先頭に、確定発生の分岐を足す。条件は、`guidedExcursionDone == false`、`activeExcursion == nil`、`derived.lineWPH > 0`、原因装置の候補がある、かつ次のどちらか。
  - `stats.tutorialStep >= 5` で `gameHoursElapsed >= 60`
  - `stats.tutorialStep >= 1` で `gameHoursElapsed >= 200`
- 条件を満たしたら、抽選（`p` との比較）をせずに発生させる。工程と原因装置の選び方は通常と同じ（`excursionRandomUnit` で一様に選ぶ）。発生させたら `guidedExcursionDone = true`。グレース（`nextExcursionEarliestGameHours`）は見ない。
- 「プレイ中の tick だけ」という既存の約束（Engine.swift:556-568、frozenPrice の tick では呼ばない）はそのまま。

既存セーブで異常を一度も経験していないプレイヤー：キーが無いので `guidedExcursionDone == true` になり、導入の異常は起こさない。そのプレイヤーは序盤を過ぎていて、通常の抽選（平均 1.5 時間）で出会う。序盤の教えを既存プレイヤーに後から差し込むより、知っている前提で通常の頻度に任せる方が混乱が少ないと判断した。

`tutorialStep >= 1` を条件に入れる理由：HeadlessCheck の既存チェックは `GameState.initial()`（`tutorialStep == 0`）を tick で回し、ミッションは UI イベントでしか進まない。たとえば main.swift:141-148 は 300 ゲーム時間回して歩留まり 76〜81% を見ている。条件に `tutorialStep` を入れておけば、既存チェックの状態では導入の異常が起きず、判定帯に影響しない。

#### 2.4.3 L-4：候補の並びに偏りを入れる（再現性あり）

現状（Engine.swift:1912-1941）：稼働中の工程（＋原因工程）を、原因工程からの距離の近い順（同点は上流優先）に並べ、先頭から `count` 件を工程順で返す。3 候補なら原因は必ず真ん中、2 候補なら必ず下流側（11-22 レビュー L-4）。

新しい作り方（窓をずらす方式）：

1. 候補の母集団 `pool` は今と同じ。工程順（`order` 昇順）に並べ、原因工程の位置を `ci`、件数を `n` とする。
2. `count` 件の連続した窓を作る。窓の開始位置 `s` が取れる範囲は `lo = max(0, ci − count + 1)`、`hi = min(ci, n − count)`。
3. `s = lo + seed % (hi − lo + 1)`。`seed` は異常ごとに固定の整数で、`Int(excursion.startedAtGameHours.rounded())` と `causeToolId` の先頭バイト（`causeToolId?.uuid.0`）の和にする。どちらもセーブに入っている値なので、保存・再読込で候補が変わらない。`hashValue`・`Hasher` はプロセスごとに値が変わるので使わない。
4. ヒントが進んで `count` が減る時、窓は前の窓の内側に収める（前の段の候補に無かった工程が後から出てこないようにする）。`count' < count` の段では、`lo' = max(s, ci − count' + 1)`、`hi' = min(ci, s + count − count')` の範囲で同じ `seed` から開始位置を選ぶ。

結果：3 候補のとき、原因は左・真ん中・右のどれにもなりうる。1 候補になれば原因そのもの。既存の受け入れ（3 → 2 → 1 に絞られ、どの段でも原因を含む：main.swift:760-765・799・821）はそのまま満たす。

#### 2.4.4 L-5：検査グレードで未接続の検査装置を除く

`Engine.bestInspectionGrade`（Engine.swift:1898-1909）で、`installedTools(state:)` から `unconnectedToolIds(state:)`（Engine.swift:331）に入る装置を除く。`excursionCauseTools`（Engine.swift:1999-2010）と同じ除き方。

既存チェックとの関係：main.swift:791-794 の Q2 は `Engine.buy` で買っている。`Engine.buy` の自動配置は入口・出口とも接続できる位置しか選ばない（`autoPlaceOrigin`：Engine.swift:1060-1085）ので、接続済みで、グレード 2 のままのはず。Q3 のチェック（main.swift:801-821）も、コメントどおり接続する位置に置いている。衝突しない見込みだが、実行で確かめる（第 3 章 K-8）。

#### 2.4.5 M-2：影響表示と精算をそろえる

方針：**精算側を派生値の定義（異常の欠陥は学習では縮まない独立の欠陥）に合わせる。**

現状：

- 派生値（Engine.swift:400-446）：`rawLineYield = 1 − ((1 − P) × s + excursionDefectAdd)`、`excursionDefectAdd = P × (1 − degraded / causeYield)`。P は異常前の工程歩留まりの積、s は学習スケール。
- シミュレーション（Simulation.swift:655-661）：異常の悪化を装置の係数 f に含めたまま `lot.goodFraction` に掛ける。
- 精算（Simulation.swift:1336-1345）：`rawYield = 1 − (1 − lot.goodFraction) × scale`。異常分にも学習スケールが掛かり、学習が進むほど実損が表示より小さくなる。

変更内容：

| ファイル | 変更 |
|---|---|
| Simulation.swift:80-105（`Lot`） | `var excursionGoodFraction: Double = 1.0` を足す。`Lot` は synthesized の Codable で、既定値付きでもキーが無いと decode に失敗するため、`extension Lot` に `init(from:)` を書き、全キーを decodeIfPresent で読む（既存の SimSnapshot と同じ作法：Simulation.swift:299）。extension に置けば memberwise init は残る |
| Simulation.swift:654-661 | 異常前の係数 `fBase` と、異常後の係数 `fExc` を分けて計算する。`lot.goodFraction *= pow(fBase, 1/passes)`、異常の装置なら `lot.excursionGoodFraction *= pow(fExc / fBase, 1/passes)`。両者の積は今の `goodFraction` と同じ値 |
| Simulation.swift:1343 | `rawYield = 1 − ((1 − g) × scale + g × (1 − e))`（g = `goodFraction`、e = `excursionGoodFraction`）。派生値の式と同じ形。異常が無ければ e = 1 で、今の式と同じ値になる |
| Engine.swift:2563-2567（`lotInspectionDefectRate`） | `(1 − lot.goodFraction)` を `(1 − lot.goodFraction × lot.excursionGoodFraction)` にする。FOUP の品質帯（赤帯）に異常分も今までどおり乗せるため |

影響範囲：

| 対象 | 影響 |
|---|---|
| 歩留まりの表示（派生値、HUD・欠陥分析・事務所・問題ポップオーバー） | 変わらない（派生値の式は触らない） |
| 異常中の実際の売上 | 学習が進んだラインほど、今より下がる（表示どおりの損失になる）。対策費を払う判断が、表示の数字どおりに働くようになる |
| 市場不良 | 欠陥ダイが増える分、見逃しの出荷不良とペナルティも増える |
| 観測 EMA（`yieldEMA`） | 派生値に近づく |
| オフライン | M-3 で発生中の異常を反映するので、不在中の損失も同じ式になる |
| 異常の無い時 | e = 1 で、精算の値は今と同じ。P1 の歩留まりチェック（0.6983 など）には影響しない |

既存チェックとの関係：

- main.swift:1622-1641（P4 異常の装置紐づけ）は「異常側の平均歩留まりが対照より 0.01 以上低い」。変更後は差が広がる方向なので、通る見込み。
- main.swift:2286-2306（R2 の検査後の推定不良率）は `goodFraction` を 0.5 に固定して `(1 − goodFraction) × 検出率` を見ている。`excursionGoodFraction` は既定の 1 なので、上の式の変更後も同じ値になる。
- main.swift:734-747 の低下幅 3〜10pt は派生値のチェックなので影響なし。

#### 2.4.6 既存セーブ互換（S4）

- 追加は `Stats.guidedExcursionDone` と `Lot.excursionGoodFraction`。どちらも decodeIfPresent。schemaVersion は 4 のまま。
- セーブ途中のロット（キー無し）は e = 1 で読まれ、異常の悪化は `goodFraction` 側にすでに入っている。そのロットは今の式（学習スケール付き）で精算される。影響は読み込み時に流れていたロットだけ。
- `fixture-v4.json` を decode し、`guidedExcursionDone == true`、ロットがあれば `excursionGoodFraction == 1` を確かめる。

#### 2.4.7 追加する HeadlessCheck チェック案（S4）

- 導入の異常：`GameState.initial()` に `tutorialStep = 5` を入れて、`excursionRandomUnit` を当たらない値（既定の 0.999999）のまま 60 ゲーム時間 + α 回すと発生し、`guidedExcursionDone == true`。59 ゲーム時間では発生しない。
- 導入の異常：`tutorialStep = 1` で 200 ゲーム時間を超えると発生。`tutorialStep = 0` では 300 ゲーム時間でも発生しない。
- 導入の異常：`guidedExcursionDone` キーの無いセーブは true で読まれ、確定発生しない。
- L-4：同じ異常でヒントを 1 段開示した候補が、セーブ往復の前後で一致する。`startedAtGameHours` を変えた複数の異常で、3 候補のときの原因の位置が真ん中以外にもなる。どの段でも候補は前の段の部分集合で、原因を含む。
- L-5：未接続の位置に置いた Q2 だけではグレードが 1 のまま。
- M-2：学習を進めた（W を大きくした）ラインで異常を起こし、完了ロットの平均歩留まりの低下が、派生値の `excursionYieldLoss` と近い（許容幅は実測を見て決める）。異常なしでは精算の値が変更前と一致する。
- `Lot` の decode：`excursionGoodFraction` キーの無いロットが 1.0 で読める。

#### 2.4.8 リスクと未確定事項

- 異常の頻度（平均 1.5 時間）は、寿命実測のプローブで「オンライン 1 時間あたりの発生数」を記録して確かめる。うるさいかどうかは本人の実機判定。
- M-2 で異常中の売上が下がる分、対策費（純益 1 日分の 25%：Engine.swift:1944-1949）との釣り合いが変わる。対策費の式は今回変えない。

---

## 第3章 検証計画

### 3.1 ステージごとの検証

| 検証 | S1 | S2 | S3 | S4 |
|---|---|---|---|---|
| HeadlessCheck 既存 886 件 | 全通過（下の衝突 K-1・K-2 を調整した上で） | 全通過（K-3、K-4 を調整した上で） | 全通過 | 全通過 |
| HeadlessCheck 追加チェック | §2.1.7 | §2.2.4 | §2.3.9 | §2.4.7 |
| 寿命実測 | ベースライン → S1 後（2 型 × 5 回） | — | S3 後に再測定 | 異常の発生数を記録 |
| C-1 参考計測 | — | — | プローブの `--offline-timing`（VM の値と明記） | — |
| View スイープ（親側の実ビルドで撮影） | 建設ドロワー（将来の装置の表示）、研究カード（17 件）、ノード移行面（7nm）、高性能チップのタイル | ようこそ・導入カード（新規初回／2 回目／旧セーブ）、目標ストリップの段 3・4 | 設定画面の通知トグル、おかえりシート（詰まり・歩留まり前後・研究完了） | 欠陥分析カードの候補表示、導入の異常のチップ |
| pbxproj 照合 | 変更なし | 変更なし | `NotificationScheduler.swift`（…30）と `PrivacyInfo.xcprivacy`（…31）が PBXFileReference・PBXBuildFile・グループ・ビルドフェーズの 4 か所に 1 回ずつ | 変更なし |
| fixture 互換 | fixture-v4 で 7nm の移行ブロック理由 | fixture-v4 で新フィールドの番兵 | — | fixture-v4 で `guidedExcursionDone`・ロットの `excursionGoodFraction` |
| コンパイル | VM の swiftc で Models＋HeadlessCheck、全 Swift の `swiftc -parse` | 同左 | 同左。`import UserNotifications` は VM で解決できないため、`NotificationScheduler.swift` は `-parse` までで、実コンパイルは親側の実ビルド | 同左 |

### 3.2 HeadlessCheck との衝突（実装前に調整が必要な物）

判定帯は変えない前提で設計した。そのうえで、内容が変わるために期待値が合わなくなるチェックを挙げる。どれも帯（範囲）ではなく、件数・文言・真偽を固定で見ているチェック。調整するかどうか、どう調整するかはコーディネーターが決める。

| # | ステージ | チェック（main.swift の行） | 今の期待 | 変更後の値 | 対処の案 |
|---|---|---|---|---|---|
| K-1 | S1・S3 | 409-411「研究は10項目」「効果系の研究は7項目」「解放系の研究は3項目」 | 10・7・3 | S1 後 17・12・5、S3 後 21・16・5 | 件数をカタログの新しい値に合わせて書き換える。件数を固定で見るチェックなので、帯の変更ではないが、既存チェックの期待値の変更になる |
| K-2 | S1 | 499「研究未実装の L3 は「準備中」のまま」 | L3 の理由に「準備中」 | 「研究「EUV露光」が必要（研究で解放）」 | L3 が解放可能になったことを確かめるチェックに置き換える。「準備中」を見るチェックは、S1 後に該当する装置が無くなる（将来の装置は「次のアップデートで追加」） |
| K-3 | S2 | 2364「段 4 は初期状態（ライン成立）で true」 | 真 | 偽（新しくレールを敷いていない） | このチェックは、レビューが指摘した不具合そのもの（段 4 が自動で通る）を期待値にしている。偽を期待する形に変えるか、残して段 4 を別の関数で判定するか（下の注） |
| K-4 | S2（段 3 も変える案の場合） | 2363「段 3 は buyAndPlace 後に true」 | 真（律速でない機種の購入でも） | 偽（WPH が上がらない） | 段 3 を変えるなら、律速の工程の購入で真・律速でない購入で偽、の 2 本に分ける。段 3 を変えない案（§2.2.2 の代替）なら衝突しない |

K-3 の注：既存チェックに触らずに済ませる手として、`Engine.tutorialStepSatisfied` の段 4 を現行のまま残し、ミッションの判定には新しい関数（例：`Engine.tutorialRailStepSatisfied`）を使う方法もある。その場合、段 4 の旧判定は使われない関数として残り、チェックが守る意味が無くなる。設計者としては、期待値を偽に変える方を推す。

### 3.3 衝突しない見込みだが、実行で確かめる物

| # | チェック（main.swift の行） | 見込み | 根拠 |
|---|---|---|---|
| K-5 | 898-899 P0 の 7nm ルート 279・244 ステップ、908 の L3 単体 WPH 11.0 | 通る | S1 は n7 のパス数と L3 の性能を変えない |
| K-6 | 282 マイルストーン 21 本、283-284 図鑑 41 語・68 件、2063 現場ノート 16 件、2420 装置 20 機種、2611 市場イベント 7 種 | 通る | S1 はマイルストーン・用語・現場ノート・装置・イベントを足さない。マイルストーンを足すなら 282 と衝突する |
| K-7 | 474-478・1270-1294 オフライン効率 0.6・上限 21,600 秒・外挿 9,600 分 | 通る | S3 は既存 2 件と定数を変えず、新しい研究で伸ばす |
| K-8 | 789-799 Q2 のグレード 2・候補 2 工程、801-821 Q3 | 通る | L-5 の除外は未接続だけ。`Engine.buy` は接続できる位置に置く（Engine.swift:1060-1085） |
| K-9 | 141-148 学習曲線の歩留まり 76〜81%、840-845 猶予期間、ほか `GameState.initial()` を tick で回すチェック全般 | 通る | 導入の異常は `tutorialStep >= 1` が条件で、既存チェックの状態は 0 のまま。通常の抽選は main.swift:39 の乱数固定（0.999999）で当たらない |
| K-10 | 727「発生可能時刻の初期値はグレース期間」 | 通る | グレースは 240 のまま |
| K-11 | 823-838 オフラインでは発生・進行しない | 通る | M-3 は `activeExcursion` を書き換えない |
| K-12 | 1622-1641 P4 異常の平均歩留まり差 ≥ 0.01、2286-2306 R2 の推定不良率 | 通る | §2.4.5 の「既存チェックとの関係」 |
| K-13 | 0.4.0・0.5.0・P3 など、`switchNode`／`switchProduct` の後の値を見るチェック | 通る | M-4 で `recentAvgPriceYen` が変わるが、切替の後に `recentAvgPriceYen` やオフライン精算の値を見るチェックは grep で見つからなかった |
| K-14 | `Stats` の decode を `Stats()` と比べるチェック | 該当なしの見込み | `guidedExcursionDone` が旧セーブで true になる。grep の範囲では比較しているチェックは無かったが、実行で確かめる |

### 3.4 申し送り（本トラックでは扱わない）

- HeadlessCheck の乱数固定（条件 7）：map-declutter-log §7.2 の記録では、学習連動チェックと D1 価格チェックが乱数で落ちることがある。市況のランダムウォーク（Engine.swift:548）は差し替えができない。乱数源の注入と固定は、既存チェックの判定帯に触れうるので別課題にする。
- C-1 の実機計測：S3 のプローブの値は VM の参考値。実機での起動時・復帰時の所要時間は、親側の実ビルドで測る。
- 条件 2 のストア説明文、条件 6 の実機判定と外部テスト、条件 8 の PrivacyInfo 以外の提出物、条件 9 の範囲と収益化：本人の作業・判断。

# つなぐドラッグ 設計書（trackDRAG、2026-12-07）

- 設計：claude-opus-5-5（Claude Code）
- 指示書：`BRIEF.md`
- 先行資料：`line-build-benchmark-2026-12-07.md`（§0・§3・§4 案1 と補足）、`line-build-redesign-2026-12-05.md`（以下「摩擦監査」）、`deadlock-fix-plan-2026-12-06.md`（フロー型搬送。意味論は変えない）、`line-build-log.md`
- 性質：設計のみ。コードは変更していない
- 行番号はこのディレクトリの現物（LinePlanner.swift 1,365 行、GameStore.swift 1,139 行、MapScene.swift 3,198 行、Engine.swift 2,965 行）

---

## 0. 結論

3 段で入れる。どの段も、セーブ形式（schemaVersion 4）・フロー型搬送・CONWIP・既存の数値の意味は変えない。

- **S0 戻す**：確定の記録 `BuildRecord` を Models（Engine.swift）へ移して一般化し、GameStore が最大 20 段のスタックに積む。買った装置を戻すと装置代を**実際に払った額で全額返金**し、`subsidy.totalInvestedYen` から同額を引く。悪用を防ぐため、購入から 12 ゲーム時間を過ぎた段、改良した段、補助金を申請した後の段は「装置は倉庫へ（代金は戻らない）」に落とす。段の中身（装置・レール）が後から変わっていたら、その段とそれより古い段を捨てる。常設の入口は、クイックチップの行の左端に置く「↶ 段数」の丸ボタン。
- **S1 つなぐドラッグ**：選択中の装置のつまみ、または開いているレールカードのセルから指を引き、別の装置かレールの上で離すと、2 点間のレールを計画して下書きにする。課金は確定ボタンの時だけ。LinePlanner の迂回探索を「始点の種・通過条件・終点」を引数に取る 2 点間探索 `searchLink` に作り直し、既存の `planDetour` はその呼び出しの 1 つにする（出力は旧実装と一致させる）。成否は、計画を仮のレイアウトに足して `LayoutAnalysis` と到達可能性で判定し、赤（確定不可）・黄（確定できるが流れが弱い）・緑で常時出す。
- **S2 手動レール**：なぞりは「離したら課金」をやめ、ストロークを下書きとして溜め、確定ボタンで総額をまとめて払う。足りなければ 1 セルも敷かない。MapScene 独自の 1 段取り消しは廃止し、↶ は「下書きの最後のストローク → 確定済みのスタック」の順に戻す。

Models の変更は Engine.swift への追加だけ（型 4 つと関数 6 つ、§1.3 と §1.7）。既存の関数の挙動・数値は変えない。

---

## 1. S0：戻すの多段化と装置代の全額返金（M1）

### 1.1 現行との差

| 項目 | 現行（GameStore.swift 62〜71・873〜965 行、BannerView.swift 33〜49 行） | S0 後 |
|---|---|---|
| 記録 | `lastBuild: BuildRecord?`（1 件） | `buildStack: [BuildRecord]`（最大 20 段、メモリのみ） |
| 記録の型の置き場 | GameStore.swift（HeadlessCheck でコンパイルされない） | Models/Engine.swift（HeadlessCheck で検証できる） |
| 記録する確定 | 購入・倉庫からの配置 | 購入・倉庫からの配置・移動・つなぐ（S1）・手動レール（S2） |
| 買った装置を戻す | 倉庫へ外す。装置代は戻らない | 装置を完全に取り除き、装置代を全額返金。`totalInvestedYen` も同額減らす（条件は §1.5） |
| 倉庫から置いた装置を戻す | 倉庫へ戻す | 同じ |
| 計画レール | 新設セルは `removeRail` で全額返金、描き替えたセルは元の向き・種類へ | 同じ |
| 記録が消える時 | 配置・レール・装置の編集のたびに全部（`didEditLayout`、704 行） | 中身が変わった段とそれより古い段だけ捨てる（§1.6） |
| 入口 | 配置フィードバックのバナー（5 秒で消える） | 常設の丸ボタン（§1.8）。バナーの「戻す」は外す |

BRIEF は「ToolCard の canUndoBuild(toolId)」も入口に挙げているが、現物では `canUndoBuild` を呼ぶのは BannerView だけで、ToolCard からは呼ばれていない（`grep` で確認）。

全額返金にする以上、装置は倉庫に残さず取り除く。残すと「装置も代金も手元にある」状態になるため。

### 1.2 スタックの仕様

- `GameStore.buildStack: [BuildRecord]`（`@Published private(set)`）。保存しない。アプリの再起動と `resetGame` で空になる。
- 確定が成功するたびに末尾へ積む。21 段目を積む時は先頭（最も古い段）を捨てる。
- 戻すのは常に末尾の 1 段。戻したら取り除く。やり直し（Redo）は作らない。
- 段の数は UI に出す（§1.8）。

20 段にした理由：取り消しの用途は直前の数手の打ち直しで、shapez 2 の 50 段ほどは要らない。購入の段は §1.5 の期限で返金が切れるので、段を多く持っても全額返金できる範囲は増えない。

### 1.3 BuildRecord の一般化（Models/Engine.swift に置く）

保存しないので Codable にはしない。

```swift
/// 確定 1 回分の記録（trackDRAG S0）。GameStore のスタックに積む。保存しない
struct BuildRecord: Equatable {
    enum Kind: Equatable { case placement, connect, manualRails }   // UI の表示分けにだけ使う
    let kind: Kind
    /// 装置の変化。レールだけの確定（つなぐ・手動レール）では nil
    let tool: BuildToolChange?
    /// 新しく敷いたセル（確定後の向き・種類。照合に使う）
    let newRails: [RailCell]
    /// 描き替えた既存セルの確定前の値と確定後の値（同じ順）
    let rewrittenBefore: [RailCell]
    let rewrittenAfter: [RailCell]
    /// 新設セルの敷設費の合計（newRails.count × railCellCostYen）
    let railYen: Double
    /// 確定時の gameHoursElapsed（返金の期限に使う）
    let gameHoursAtBuild: Double
    /// 確定時の totalReceivedYen + pendingGrantYen（補助金の申請・緊急交付を検出する）
    let subsidyMark: Double
}

enum BuildToolChange: Equatable {
    /// 購入して置いた。priceYen は実際に払った額（割引後）。memoBefore/After は現場ノート用の記録の前後
    case purchased(toolId: UUID, priceYen: Double, level: Int, origin: GridPoint, rotation: Int,
                   memoBefore: Double?, memoAfter: Double?)
    /// 倉庫から置いた
    case fromStorage(toolId: UUID, origin: GridPoint, rotation: Int)
    /// 設置中の装置を動かした
    case moved(toolId: UUID, fromOrigin: GridPoint, fromRotation: Int, origin: GridPoint, rotation: Int)
}
```

記録は確定前後の state の差から作る（GameStore では値を手で組まない）。

```swift
/// 確定前後の state から記録を作る。toolId は置いた・動かした装置（レールだけなら nil）
static func makeBuildRecord(before: GameState, after: GameState, toolId: UUID?,
                            kind: BuildRecord.Kind) -> BuildRecord
```

- 装置の区別：`before.fab.placed` にあれば `moved`、`before.fab.storedEquipment` にあれば `fromStorage`、どちらにも無ければ `purchased`。
- 装置代の実績：`priceYen = after.subsidy.totalInvestedYen − before.subsidy.totalInvestedYen`。`Engine.buyAndPlace` は課金額と同じ額を `totalInvestedYen` に足すので（Engine.swift 1064〜1067 行）、これが実際に払った額（`purchasePriceYen` の実績値、市場イベントの設備割引を反映）になる。レールは `totalInvestedYen` に数えないので混ざらない（1238 行のコメント）。
- 新設セル：`after` の `railIndex` にあって `before` に無いセル。描き替え：両方にあり、向きか種類が違うセル。
- 現場ノート用の記録：`noteTriggerMemo[notBottleneckMemoKey]` の前後の値（`buyAndPlace` が 1071 行で書く）。

`move` を記録に入れるのは BRIEF の範囲より 1 つ多い。入れる理由：移動の確定でも計画レールが敷かれる（`buildAndConnect` の `.move`、912〜915 行）。これを記録しないと「スタックに無いレール」が後から既存の段のセルに合流でき、古い段を戻した時にそのレールが宙に浮く。全部のレールの追加をスタック経由にすれば、§1.6 の照合だけで段の安全が決まる。

### 1.4 返金と会計（Engine の純粋関数）

```swift
/// 取り消しの中身（返金の内訳）
struct BuildUndoPlan: Equatable {
    enum ToolAction: Equatable {
        case none
        case refundAndRemove(priceYen: Double)   // M1：取り除いて全額返金
        case toStorage                            // 倉庫へ（代金は戻らない）
        case moveBack(origin: GridPoint, rotation: Int)
    }
    let toolAction: ToolAction
    let railRefundYen: Double
    var refundYen: Double { ... }                 // 装置代（refundAndRemove の時だけ）＋ railRefundYen
}

/// 取り消せない理由（その段とそれより古い段は捨てる）
enum BuildUndoBlock: Equatable { case toolMissing, toolMoved, railsChanged }

/// 取り消しの可否と中身。state を変えない
static func buildUndoCheck(state: GameState, record: BuildRecord) -> Result<BuildUndoPlan, BuildUndoBlock>

/// 取り消しを適用する。作業用のコピーで全部行い、途中で失敗したら state は変えない。
/// 失敗の理由は blocked（buildUndoCheck と同じ）か stockerFull（一時的。段は捨てない）
enum BuildUndoFailure: Equatable { case blocked(BuildUndoBlock), stockerFull }
@discardableResult
static func undoBuild(state: inout GameState, record: BuildRecord) -> BuildUndoFailure?

/// M1 の中核：設置中の装置を取り除き、priceYen を所持金へ戻し、totalInvestedYen から同額を引く。
/// ポートのロットはストッカーへ手運び（evacuatePortLots）。収まらなければ何も変えず false
@discardableResult
static func refundPurchase(state: inout GameState, toolId: UUID, priceYen: Double) -> Bool

/// スタックを末尾から照合し、最初に blocked になった段とそれより古い段を捨てたもの
static func prunedBuildStack(state: GameState, stack: [BuildRecord]) -> [BuildRecord]

/// 購入の全額返金を受けられる期限（ゲーム時間）
static let buildRefundWindowGameHours = 12.0
```

`undoBuild` の順序：(1) 新設セルを `removeRail` で撤去（購入セルなので全額返金。レール上のロットはストッカーへ）→ (2) 描き替えたセルを確定前の向き・種類へ `setRail`（無償）→ (3) 装置の処理。レールを先に外すのは、移動を戻す時に、計画レールが装置の元の位置を通っている場合があるため（`planDetour` の占有には動かす装置の元の位置が入らない。LinePlanner.swift 216〜221 行と GameStore.swift 745 行）。

`refundPurchase` の会計：

- `state.cashYen += priceYen`
- `state.subsidy.totalInvestedYen −= priceYen`。差し引かないと、購入→取消→購入の繰り返しで累計設備投資が膨らみ、補助金の交付可能額（`max(0, totalInvestedYen × 1/3 − totalReceivedYen)`、1617 行）が水増しされる。§1.5 の条件の下では引いた後も 0 以上になるが、浮動小数の誤差に備えて `max(0, …)` で止める。
- `noteTriggerMemo[notBottleneckMemoKey]` は、今の値が記録の `memoAfter` と同じ時だけ `memoBefore` に戻す（後から別の購入が書いた値は残す）。
- `stats.railCellsBuilt` は減らさない。現行の `removeRail` も減らさないので、それに揃える。

`refundPurchase` と `undoBuild` は Engine.swift の中に置く。ポートの退避は既存の `private static func evacuatePortLots`（905 行）を使う。同じファイルの extension なので `private` のまま呼べる。

### 1.5 取消の可否条件

段ごとに次の表で決める。上の行ほど優先する。

| 状態 | 判定 | 戻した時の装置 |
|---|---|---|
| 装置が設置中に無い（売却・倉庫へ外した） | blocked：toolMissing | — |
| 装置が記録の位置・回転に無い（移動・回転した） | blocked：toolMoved | — |
| 新設セルのどれかが無い・向きか種類が違う・購入記録（`paidRailPoints`）に無い、描き替えたセルが確定後の値と違う | blocked：railsChanged | — |
| 購入の段で、次のどれか：購入後に改良した（レベルが記録と違う）／確定から 12 ゲーム時間を過ぎた／補助金を申請した・緊急交付を受けた（`totalReceivedYen + pendingGrantYen` が `subsidyMark` より大きい） | 取り消せる（倉庫へ落とす） | 倉庫へ。装置代は戻らず、`totalInvestedYen` も変えない |
| 購入の段で、上のどれにも当たらない | 取り消せる（全額返金） | 取り除いて全額返金 |
| 倉庫から置いた段 | 取り消せる | 倉庫へ |
| 移動の段 | 取り消せる | 元の位置・回転へ（置けなければ blocked：toolMoved と同じ扱い） |

どの段でも、新設セルの敷設費は全額返金する（レールは消しゴムでも全額返金されるので、ここに悪用の余地は無い）。

「倉庫へ落とす」を選び、無効化にしなかった理由：倉庫へ外すのは今も無料でできる操作（`detachEquipment`）で、お金は動かない。無効化にするとその段より古い段まで戻せなくなる。落とすだけなら、古い段への道が残り、悪用もできない。

悪用の型と防ぎ方：

| 悪用 | 防ぎ方 |
|---|---|
| 補助金の申請後に装置を全額で戻す（交付額は申請時に確定する、1636 行。戻しても交付は残る） | 申請・緊急交付で `subsidyMark` を超えたら全額返金しない。交付（`settleSubsidyIfDue`）は received を足して pending を 0 にするので、和は変わらず、申請前に買った装置だけが対象になる |
| 買って稼働させ、出来高を得てから全額で戻す（無料の貸し出し） | 12 ゲーム時間（実時間 72 秒、`gameMinutesPerRealSecond = 10`、160 行）で全額返金を切る。オフラインで時間が進んだ場合も gameHoursElapsed が進むので切れる |
| 改良費を払ってから購入代を戻す | 改良した段は倉庫へ落とす（改良費は `totalInvestedYen` に入ったまま。レベルは倉庫の装置に残る） |
| 購入→取消の繰り返しで累計設備投資を膨らませる | 返金と同時に同額を引く（§1.4） |

12 ゲーム時間は仮の値で、バランスの確かめ方は §5 に書く。

### 1.6 レイアウト編集とスタック

段の安全は §1.5 の照合で決める。全部を消すのは `resetGame` だけにする。

- 照合（`prunedBuildStack`）を走らせる時：スタックに無い編集の後。対象は `sellEquipment`・`detachEquipment`・`attachEquipment`・`removePlacedToolToStorage`・`rotatePlacedTool`・`movePlacedTool`（スタック経由でないもの）・`removeRail`（消しゴム）・`setRail`（直接呼ばれた場合）・`buy`（自動配置）・`upgrade`・`applySubsidy`・`applyEmergencySubsidy`・`requestNodeSwitch`。
- 照合を走らせない時：tick。期限切れと補助金で変わるのは「全額返金か倉庫か」だけで、段は捨てない。丸ボタンの表示（§1.8）は描画のたびに `buildUndoCheck` で末尾の段だけを見る。
- 今の `didEditLayout()`（704 行）は 2 つに分ける。`invalidatePlanningCaches()`（計画・プレビュー・付く場所のキャッシュを捨て、`layoutRevision` を 1 進める。今と同じ全呼び出し元から呼ぶ）と、`pruneBuildStack()`（上の照合）。

「影響する段とそれより古い段を捨てる」にした理由：戻すは常に末尾から（LIFO）なので、途中の段が戻せなくなれば、それより古い段にも手が届かない。逆に、消しゴムで関係の無いセルを 1 つ消しただけで全部の段が消える今の挙動は、多段化すると損が大きい。関係の無い編集の後に古い段を戻しても、照合が通る限りセルと装置は記録どおりに外れ、返金額も記録どおりになる。

### 1.7 確定の共通化（レールの適用を Engine へ）

`buildAndConnect`（873〜929 行）のレール適用部分（既存セルは向き・種類だけ描き替え、新設は課金）を Engine に移し、S1・S2 のレールだけの確定と HeadlessCheck で同じコードを通す。

```swift
/// 計画レールを敷く。新設セルの総額が所持金を超えるなら何も変えず false。
/// 既存セルは向き・種類だけを描き替える（無償）。途中で失敗したら何も変えず false
@discardableResult
static func applyRailPlan(state: inout GameState, rails: [RailCell]) -> Bool
```

GameStore 側は、確定の中身を 1 つの private 関数にまとめる。

```swift
/// 確定の共通部分：作業用のコピーでレール（applyRailPlan）と装置（buyAndPlace／placeStoredTool／movePlacedTool）を
/// 適用し、成功したら state に入れ、makeBuildRecord で記録を作ってスタックに積む
private func commit(target: BuildTarget?, origin: GridPoint?, rotation: Int, rails: [RailCell],
                    kind: BuildRecord.Kind) -> BuildOutcome

func buildAndConnect(target:origin:rotation:rails:) -> BuildOutcome      // 既存。commit(kind: .placement) を呼ぶだけ
func commitRailPlan(rails: [RailCell], kind: BuildRecord.Kind) -> BuildOutcome   // 新規。target = nil
func undoTopBuild() -> BuildUndoFailure?                                   // 新規。undoLastBuild を置き換える
```

`BuildOutcome` に `.railsOnly` を足す（`.built(toolId:)` は装置がある時だけ）。

### 1.8 常設の「戻す」の入口

- 置き場：ContentView の下側の `VStack`（75〜84 行）で、`QuickActionChips` の行の左端。チップは右寄せ（`Spacer` の後に並ぶ）なので左端は空いている。
- 出す条件：`buildStack` が空でなく、`mapMode == .normal`。ToolCard が出ている時も出す（確定直後は新しい装置が選ばれて ToolCard が出るので、ここで隠すと一番使いたい時に見えない）。チップの行は `chipsVisible`（253 行）で隠れるが、丸ボタンはこの条件に従わせない。
- 形：44pt 高の丸角のボタン。`arrow.uturn.backward` のアイコンと段数（「↶ 3」）。末尾の段が倉庫へ落とす段なら、アイコンの右下に `archivebox.fill` を小さく重ねる。a11y は「戻す 3」。
- 押した時：`undoTopBuild()`。成功したら、返金があればバナーに `.info("+\(MoneyFormat.yen(返金額))", isError: false)`、失敗（stockerFull）ならバナーに「ストッカー満杯」（既存の語）。装置を取り除いた時の後片付け（選択・配置フィードバック・その装置のバナーを消す）は今の `undoLastBuild` と同じ。
- レールモード中：レールバーの ↶（1921 行）が同じスタックを戻す（§3.3）。
- 配置中・つなぐの下書き中：出さない（キャンセルがあるため）。
- バナーの「戻す」（BannerView.swift 33〜49 行・72〜76 行）は外す。同じ操作が 2 か所にあると、どちらが何を戻すか分かりにくい。

新しい文字は無い（アイコンと数字だけ。返金額のバナーは数字だけ）。

---

## 2. S1：つなぐドラッグ

### 2.1 操作仕様

**入口（つまみ）**：通常モード（レールモードでも配置中でもない）で、次の 2 つにだけ「つまみ」を描く。1 本指の他の意味（パン・長押しの持ち上げ）とぶつけないため、マップ全体ではなく、つまみから始めたタッチだけを接続にする。

| 始点 | つまみの位置 | 始点の値 |
|---|---|---|
| 選択中の装置（ToolCard が出ている） | フットプリントの東辺の中央から半セル外。そのセルが未購入なら南・西・北の順に替える | `.tool(装置 id)` |
| 開いているレールカードのセル（`activeCard == .rail(cell)`） | そのセルの上 | `.rail(cell)`。分岐にできるセル（直線・角）でなければ、4 近傍のうち直線・角のセルへ寄せる（y→x の順で最初のもの）。無ければつまみを出さない |

つまみは直径 24pt の円（リンクのアイコン）で、当たり判定は 44pt。

**ドラッグ中**：`TouchMode` に `.connect(from: ConnectEnd)` を足す。`beginTouch`（897 行）で、レールモードでなく、ゴーストが無く、始点がつまみの当たり判定に入っていれば `.connect` にする（長押しの持ち上げの予約はしない）。指のセルから終点を決める。

| 指の下 | 終点の値 |
|---|---|
| 始点以外の設置中の装置のフットプリント、またはその外周 1 セル（「脇」） | `.tool(装置 id)`。フットプリントが優先 |
| レールのセル、または指から 1 セル以内のレール（合流できる直線・角・合流のセルだけ。近い順、同じ距離は y→x） | `.rail(cell)` |
| どれでもない | 終点なし |

描くもの：

- 始点のつまみから指までの細い線（ゴム紐）。終点が決まっている間は消す。
- 終点の強調（装置なら外枠、レールならセル）。
- 計画レール：判定の色（§2.3）で、今の `strokeCells` と同じ描き方。確定できない場合も、最初に見つかった候補の経路があれば赤で描く（どこを通そうとして流れないのかが見える）。
- 終点の脇に小さな札：判定のアイコンと総額（新設セル数 × 200 万円）。

**離した時**：

- 終点なし、または始点と同じ：何もせず終わる（何も失わない）。
- 終点あり：その計画を下書きとして残し、`MapMode` の新しい値 `.connecting` に入る。ContentView は `mapMode != .normal` で下部カードとドックを隠すので（81・88 行）、ドックの位置に下書きのバーを出せる。

**下書きのバー**：左から キャンセル（56×52）／確定（残り全幅、文字は総額）。バーの上の 1 行は、緑・黄なら仮の state で求めたライン WPH の From→To（既存の `previewNotice` と同じ部品）、赤なら理由（§2.3）、総額が所持金を超えれば「資金不足」。確定は、判定が赤の時と所持金が足りない時は押せない。下書き中も、終点の印を掴めば終点を引き直せる（始点は同じまま、`.connect` に戻る）。

**確定**：`store.commitRailPlan(rails:kind: .connect)` の直前に、`LinePlanner.evaluateConnection` を今の state でもう一度呼ぶ。下書きの後に tick で所持金が変わることはあるが、レイアウトは変わらない。それでも判定が赤に変わっていたら確定せず、下書きを作り直す。成功したらスタックに積み、`.connecting` を抜けて通常モードに戻る。選択はそのまま残す。

**キャンセル**：下書きを捨てて通常モードへ。課金は一度もしていない。

既存の自動レール（ゴーストの計画）・次工程アシスト・手動レールモードはそのまま残す。つなぐドラッグは入力の方法を 1 つ足すだけ。

### 2.2 LinePlanner の 2 点間計画への一般化

**方針**：今の `planDetour`（209〜352 行）の幅優先探索は、次の 4 つを固定値で持っている。これを引数に出した内部関数 `searchLink` を作り、`planDetour` は今の固定値で `searchLink` を呼ぶだけにする。探索の順序（始点の並び、方向の順、検証の回数）は変えないので、出力は旧実装と一致する（§4.2 の DR-0 で全数照合）。

| 今の固定値 | 引数にした形 |
|---|---|
| 始点：範囲内の直線・角の既存レール全部から、直交 2 方向へ分岐（283〜299 行） | `seeds: [LinkSeed]` |
| 通過条件：ゴーストのフットプリントに 4 近傍で接するセルを 1 つ通る（`touching`、238〜244 行） | `mustTouch: Set<GridPoint>`（空なら条件なし） |
| 終点：既存の直線・角・合流のどれかへ合流（326〜330 行） | `goal: LinkGoal` |
| 検証：`passesAnalysis`（ゴーストに未接続が無く、問題が増えない） | `validate: ([RailCell]) -> LinkCheck` |

```swift
/// 2 点間探索の始点の種
enum LinkSeed: Equatable {
    /// 既存の直線・角 start から direction へ出る（start は分岐に変える。今の planDetour の始点）
    case branch(start: GridPoint, direction: RailDirection)
    /// 空きセル first から始める（装置の脇の新しいポート。既存セルは変えない）
    case source(first: GridPoint)
}
enum LinkGoal: Equatable {
    case anyMergeableRail          // 今の planDetour と同じ
    case rail(GridPoint)           // そのセルにだけ合流する
}
struct LinkSearch {
    var seeds: [LinkSeed]          // この順に積む（探索の順になる）
    var mustTouch: Set<GridPoint>
    var goal: LinkGoal
    var bounds: (minX: Int, maxX: Int, minY: Int, maxY: Int)
    var occupied: Set<GridPoint>
    var maxNewCells: Int
    var maxValidations: Int
}
enum LinkCheck: Equatable { case pass, fail(ConnectBlock) }
enum LinkResult: Equatable {
    case found([RailCell])
    /// 経路は見つかったが検証を 1 つも通らなかった。最初の候補と、その失敗の理由
    case rejected(first: [RailCell], reason: ConnectBlock)
    case none
}
private static func searchLink(layout: FloorLayout, search: LinkSearch,
                               validate: ([RailCell]) -> LinkCheck) -> LinkResult
```

`planDetour` は `seeds` に今と同じ並び（(y, x) 順、各セルで CCW → CW、今のフィルタを全部通したもの）、`mustTouch` にゴーストの接するセル、`goal = .anyMergeableRail`、範囲は外接矩形 ±12、新設 24 セル、検証 8 回で `searchLink` を呼び、`.found` ならそのセル、それ以外は nil を返す。`plan`・`planWithSpine`・`attachableOrigins`・`suggestedPlacement` は `planDetour` と `passesAnalysis` を今のまま使うので、変更は要らない。

`source` の種の扱い：`plannedRailCells` には `[seed.start] + path + [end]` ではなく `path + [end]` を渡す（分岐へ変えるセルが無い）。`receivesStray` は始点の例外なしで当てる。「始点の反対側を通る経路を捨てる」規則（334 行）は `branch` の種だけに当てる。

**つなぐ計画の公開 API**：

```swift
enum ConnectEnd: Hashable {
    case tool(UUID)
    case rail(GridPoint)
}
enum ConnectBlock: Equatable {
    case invalidEnd                      // 始点・終点として使えない（同じ装置、寄せる先が無い等）
    case noRoute                         // 範囲内で経路が無い
    case unconnected(toolId: UUID)       // 端の装置に未接続（入口・出口）が残る
    case noDestination(toolId: UUID)     // 端の装置から次工程の装置にもストッカーにも行けない
}
enum ConnectNote: Equatable {
    case outOfOrder(fromRank: Int, toRank: Int)   // B の工程が A の工程の次に来ない（A のロットはこの道で B へ行かない）
    case viaStocker(toolId: UUID)                 // 端の装置から次工程へはストッカー経由でしか行けない
}
enum ConnectVerdict: Equatable {
    case notNeeded                       // もう流れている（レールは要らない）
    case flows
    case flowsWithNote(ConnectNote)
    case blocked(ConnectBlock)
}
struct ConnectPlan: Equatable {
    let from: ConnectEnd
    let to: ConnectEnd
    let rails: [RailCell]                // 敷くセル。blocked でも最初の候補があれば入る（赤で描く）
    let newCellCount: Int
    let verdict: ConnectVerdict
}

/// 指のセルから始点・終点を決める（§2.1 の表）。決まらなければ nil
static func resolveConnectEnd(at cell: GridPoint, role: ConnectRole, from: ConnectEnd?,
                              layout: FloorLayout, tools: [ToolInstance]) -> ConnectEnd?
/// 2 点間の計画と判定
static func planConnection(from: ConnectEnd, to: ConnectEnd, layout: FloorLayout, tools: [ToolInstance],
                           nodeId: String, lithoClass: LithoClass) -> ConnectPlan
/// 与えられたレールの判定だけ（確定の直前と、searchLink の validate の中身）
static func evaluateConnection(rails: [RailCell], from: ConnectEnd, to: ConnectEnd, layout: FloorLayout,
                               tools: [ToolInstance], nodeId: String, lithoClass: LithoClass) -> ConnectVerdict
```

`planConnection` の探索の組み立て：

| 始点 → 終点 | seeds | mustTouch | goal |
|---|---|---|---|
| レール S → レール E | `branch(S, 直交 2 方向)` | なし | `.rail(E)` |
| レール S → 装置 B | `branch(S, 直交 2 方向)` | B の外周 | `.anyMergeableRail` |
| 装置 A → レール E | A の外周の空きセルの `source`（(y, x) 順）→ A のポートのうち直線・角の `branch` | なし | `.rail(E)` |
| 装置 A → 装置 B | 同上 | B の外周 | `.anyMergeableRail` |

- 範囲：始点と終点（装置ならフットプリント）の外接矩形 ±6 セル。新設 40 セルまで（800 万円 × 10 = 8,000 万円が上限）。検証 8 回まで。
- 終点が装置の時も、B に接した後に既存レールへ合流するまで探す。B の脇で行き止まりにすると、B から出る道が無くなるため（摩擦監査 §4.1 の「装置同士を直接結ぶレールは行き止まりになる」と同じ理由）。
- 探索の前に notNeeded を見る：端が装置で、その装置に未接続が無く、A のポートから B のポートへ今の時点で届く（装置 → 装置）、または S から B のポートへ届く（レール → 装置）なら、探索せず `.notNeeded`。レール → レールは近道として常に計画する。

### 2.3 接続の成否の判定

`evaluateConnection` は、レールを仮のレイアウトに足して（`FloorLayout.setRail` を作業用のコピーで）、次の順に見る。

1. **問題が増えないか**：`LayoutAnalysis.analyze` の結果が、足す前（baseline）に無い問題を含まない。
2. **端の装置がつながったか**：端が装置なら、その装置に未接続（入口・出口）が無い。残れば `blocked(.unconnected)`。
3. **A から B へ届くか**：`RailGraph.reachableCells(from: 始点のポート)` が終点のポート（レールなら E）を含む。含まなければ検証失敗（`searchLink` は次の候補へ進む）。
4. **行き先があるか**：端の装置（A・B）ごとに、ルートでその工程の次に来る工程（`RouteBuilder.routeSteps` の連続ペアから作る集合）の装置へ、ポートから届くかを見る。直接届けば良し。ストッカー経由（装置 → ストッカー → 次工程）でしか届かなければ `flowsWithNote(.viaStocker)`。どちらも無ければ `blocked(.noDestination)`。SimCore の行き先の決め方（直接の候補が無ければストッカーへ、どちらも無ければ `.done` のまま留まる。deadlock-fix-plan §3.3）に合わせた。
5. **工程の順**：装置 → 装置で、B の工程が A の工程の次に来る工程の集合に無ければ `flowsWithNote(.outOfOrder)`。レールは敷けるが、A のロットはこの道を B へ行くのには使わない（SimCore は次工程の候補へ最短経路で送るだけ）。摩擦監査 §4.5 のとおり、順番は案内で、エラーにはしない。
6. 全部通れば `flows`。

`searchLink` の validate は、1〜3 と 4 の blocked を失敗、それ以外を pass として扱う。候補が全部失敗したら、最初の候補とその理由を `rejected` で返し、`planConnection` はそれを `blocked(理由)` にする。候補が 1 つも無ければ `blocked(.noRoute)`。

1 について：レールを足すことは、既存セルの向きを変えず（`plannedRailCells` は分岐・交差への種類の変換しかしない、44〜47 行）、`RailGraph.exits` の辺を増やすだけなので、到達できるセルは減らない。したがって 1 で問題が増えることは理屈の上では起きない。それでも、`LayoutAnalysis` を 1 回通すのは 2 のために要るので、1 も同じ結果から安く確かめ、HeadlessCheck で「起きない」ことを見張る。

**「流れない」の分類と表示**：

| 判定 | 色 | 確定 | 表示（文字は最小限） |
|---|---|---|---|
| `flows` | 緑（今の計画レールの青） | 可 | 札：総額。バーの上：ライン WPH の From→To |
| `notNeeded` | 緑 | 不要（確定ボタンの代わりに ✓ で閉じる） | 札：✓ のアイコンだけ |
| `flowsWithNote(.outOfOrder)` | 黄 | 可 | 札：工程順バッジ 2 つ（例「③→⑥」）を黄で。文字なし |
| `flowsWithNote(.viaStocker)` | 黄 | 可 | 札：`archivebox` のアイコン |
| `blocked(.noRoute)` | 赤 | 不可 | 「経路なし」（新しい語） |
| `blocked(.unconnected)` | 赤 | 不可 | 切断プラグ＋「未接続」（既存の語） |
| `blocked(.noDestination)` | 赤 | 不可 | 「行き先なし」（既存の語、ToolCard.swift 592 行） |
| `blocked(.invalidEnd)` | 赤 | 不可 | 終点の印を赤にするだけ（文字なし） |
| 所持金不足 | 赤 | 不可 | 「資金不足」（既存の `Copy.noCash`） |

新しい語は「経路なし」の 1 つだけ。

### 2.4 再計算のキャッシュと性能目安

- 計算するのは、指のセルから決めた終点（`resolveConnectEnd` の結果）が前回と変わった時だけ。終点が同じなら、指が動いても計算しない。
- GameStore に `connectionPlan(from:to:) -> ConnectPlan` を置き、キー `(from, to, layoutRevision, nodeId)` で 16 件まで持つ（古いものから捨てる）。指を往復させても同じ終点は計算し直さない。`layoutRevision` は §1.6 の `invalidatePlanningCaches()` が進める整数で、今のキー（`BuildPlanKey` の件数の目安、74〜83 行）より確実にレイアウトの変化を拾う。
- 間引き：直前の計算が 50ms を超えていたら、次の終点の計算は、指が同じ終点に 100ms 留まってから行う（`liftIfStill` と同じく `DispatchQueue.main.asyncAfter` で、同じタッチ・同じ終点かを確かめてから）。待つ間は直前の計画を薄く描く（ゴーストのプレビューの `stale` と同じ扱い）。
- 下書きのバーのライン WPH の From→To（`Engine.derived` を仮の state で呼ぶ）は、離した時に 1 回だけ計算する。ドラッグ中は計算しない。
- 目安：`planConnection` 1 回が、この VM の `swiftc -O` で中央値 15ms 以下、最大で `attachableOrigins` の実測の上限 88.7ms 以下（line-build-log §12.2）。`plan()` 1 回の実測が平均 約 12ms・最大 53ms で、つなぐ計画は検証の回数の上限（8）が同じ、範囲は ±6 と狭いので、同じ程度に収まる見込み。実測は HeadlessCheck の DR-S1 で取り、`design/connect-drag-log.md` に残す。

---

## 3. S2：手動レールのプレビュー → 確定

### 3.1 下書きの持ち方

- MapScene に `@State private var railDraft: [[GridPoint]]`（なぞったストロークの列）を持つ。セル単位では持たない。レイアウトが後から変わっても（消しゴム）、ストロークから毎回作り直せば分岐・交差の変換が今のレイアウトに合う。
- 敷くセルは LinePlanner の純関数で作る。

```swift
/// 下書きのストローク列から敷くセルを作る。ストロークを順に plannedRailCells で変換し、
/// 作業用のレイアウトに足していく（後のストロークは前のストロークのセルを既存レールとして扱う）。
/// 置けないセル（railPlacementError）は blocked に入れ、cells には入れない
static func draftRailCells(strokes: [[GridPoint]], layout: FloorLayout, tools: [ToolInstance])
    -> (cells: [RailCell], blocked: [GridPoint], newCount: Int)
```

- 結果は MapScene の中で、`(railDraft.count, 最後のストロークの長さ, layoutRevision)` をキーに 1 件だけ持つ。
- 1 セルのタップ（`railTap` の敷く、1102〜1112 行）も、1 セルのストローク（東向きの直線）として下書きに足す。今の即時の `store.setRail` はやめる。
- 消しゴムのなぞり・タップは今のまま即時に撤去し、全額返金する（`removeRail`）。スタックには積まない。撤去した後は §1.6 の照合で、そのセルを含む段とそれより古い段を捨てる。消しゴムが下書きのセルの上を通ったら、そのセルを含むストロークの該当セルを下書きから外す（お金は動かない）。

### 3.2 確定・キャンセルの流れ

レールバー（1909〜1934 行）を次の並びにする。

| 位置 | ボタン | 動き |
|---|---|---|
| 左 | 敷く／消す（各 56×44） | 今と同じ |
| 中 | ↶（44×44） | §3.3 |
| 中 | ✕（44×44、下書きがある時だけ） | 下書きを全部捨てる |
| 右 | ✓（最小 88×44、prominent） | 下書きが無ければ「完了」（レールモードを抜ける）。あれば文字は総額で、押すと確定 |

- 確定：`store.commitRailPlan(rails: draft.cells, kind: .manualRails)`。中で `Engine.applyRailPlan` を呼ぶので、総額が所持金を超えれば 1 セルも敷かず、何も変えない。確定ボタンはその場合押せず、バーの上に「資金不足」を出す。今の「資金不足 ×n」（1195〜1196 行）の一部だけ敷く挙動は無くなる。
- 置けないセルがある時：今と同じく赤で描き、敷くセルから外す。バーの上に「敷けない ×n」（今の文言）。
- 下書きがあるままレールモードを抜けた時（配置を始めた、ドックを押した等）：下書きを捨てる。お金は動いていない。
- 今のなぞり中の数字（`railPreviewText`、1938〜1958 行）は、下書き全体の「+新設セル数」と総額に替え、確定ボタンの文字に寄せる。

手動レールの判定は S1 ほど強くしない。下書きの確定は、所持金と置けないセルだけで止め、問題（未接続・寸断）が増えるかどうかでは止めない。§2.3 の 1 のとおり、レールを足して問題が増えることは無いためで、加えて手動レールは「自動の計画で足りない時に自分で描く道具」として残す（摩擦監査 §5.1）。

### 3.3 MapScene 独自の取消の統合

- `lastStrokeNewCells`（519 行）と `undoLastStroke()`（1203〜1213 行）は消す。
- レールバーの ↶ は次の順に戻す：下書きにストロークがあれば最後のストロークを外す（お金は動かない）。下書きが空なら `store.undoTopBuild()` でスタックの末尾を戻す（つなぐ・配置・手動レールのどれでも）。
- ↶ を押せるのは、下書きかスタックのどちらかが空でない時。下書きが空の時は、↶ に段数の小さなバッジを付ける（§1.8 の丸ボタンと同じ数）。
- 消しゴムは取消の対象外（BRIEF どおり）。消したセルは全額返金済みで、戻したければ描き直して確定する。

---

## 4. 変更ファイルと HeadlessCheck

### 4.1 変更ファイル（ステージごと）

| ステージ | ファイル | 内容 |
|---|---|---|
| S0 | `FabTycoon/Models/Engine.swift` | 末尾に extension を足す：`BuildRecord`・`BuildToolChange`・`BuildUndoPlan`・`BuildUndoBlock`・`BuildUndoFailure`、`makeBuildRecord`・`buildUndoCheck`・`undoBuild`・`refundPurchase`・`prunedBuildStack`・`applyRailPlan`、`buildRefundWindowGameHours`。既存の関数は変えない |
| S0 | `FabTycoon/ViewModels/GameStore.swift` | `BuildRecord`（62〜71 行）を削除（Models へ移す）、`lastBuild` → `buildStack`、`commit` の共通化、`commitRailPlan`・`undoTopBuild`、`didEditLayout` を `invalidatePlanningCaches`／`pruneBuildStack` に分割、`layoutRevision`、`buy`・`upgrade`・`applySubsidy`・`applyEmergencySubsidy`・`switchNode` の後に照合、`canUndoBuild`・`undoLastBuild` を削除、`BuildOutcome.railsOnly` |
| S0 | `FabTycoon/Views/ContentView.swift` | 常設の丸ボタン（チップの行の左端） |
| S0 | `FabTycoon/Views/QuickActionChips.swift` | 丸ボタンの見た目（`UndoStackButton` をこのファイルに置く。新しいファイルを作らず pbxproj を触らない） |
| S0 | `FabTycoon/Views/BannerView.swift` | 「戻す」ボタンと `undoText`・`undoFailedText`・`showsUndo` を削除 |
| S0 | `HeadlessCheck/main.swift` | DR-S0 節 |
| S1 | `FabTycoon/ViewModels/LinePlanner.swift` | `searchLink` と型、`planDetour` を `searchLink` 経由に、`ConnectEnd`・`ConnectPlan`・`ConnectVerdict`・`ConnectBlock`・`ConnectNote`、`resolveConnectEnd`・`planConnection`・`evaluateConnection` |
| S1 | `FabTycoon/ViewModels/GameStore.swift` | `connectionPlan(from:to:)` とキャッシュ、下書きの From→To（`railPlanPreview(rails:)`） |
| S1 | `FabTycoon/ViewModels/UIModels.swift` | `MapMode.connecting` |
| S1 | `FabTycoon/Views/MapScene.swift` | `TouchMode.connect`、つまみの描画と当たり判定、終点の強調・札・ゴム紐、計画レールの色分け（`FloorEditOverlay` に判定の色を足す）、下書きのバー、`currentMapMode` に `.connecting` |
| S1 | `HeadlessCheck/main.swift` | DR-0 節（非退行）、DR-S1 節 |
| S2 | `FabTycoon/ViewModels/LinePlanner.swift` | `draftRailCells` |
| S2 | `FabTycoon/Views/MapScene.swift` | `railDraft`、`commitStroke`・`railTap` を下書きへ、レールバー、`lastStrokeNewCells`・`undoLastStroke` の削除 |
| S2 | `HeadlessCheck/main.swift` | DR-S2 節 |

新しいファイルは作らない（pbxproj は変えない）。HeadlessCheck のコンパイル対象（Models/*.swift＋SaveManager＋LinePlanner＋main.swift）も変わらない。

### 4.2 HeadlessCheck に足す節

既存の 1,205 件の判定帯は変えない。新しい節は DL 節（3560 行〜）の後に置き、件数は上乗せで報告する。

**DR-0：計画の非退行**（S1 で `planDetour` を作り直すため）

- 旧 `planDetour` と `passesAnalysis` の写しを HeadlessCheck の中に `legacyPlanDetour` として置く（公開 API だけで書ける。今の 209〜373 行の写し）。
- 初期フロアの全原点 × 3 機種以上 × 回転 0・90 で、`LinePlanner.planDetour` と `legacyPlanDetour` の結果（nil か、セル列の全体）が一致する。
- 同じ範囲で `LinePlanner.plan` の結果が、(c) の手順を進めた後の区画（keepsCapacity の経路）でも旧と一致する。コーディネーターの A/B ハーネス（line-build-log §12.1、1,126 行の全数比較）も親側で再実行する。

**DR-S0：戻すの会計と取消**

1. 購入（`buyAndPlace`）＋計画レールを `applyRailPlan` で確定 → `makeBuildRecord` → `undoBuild`：所持金・`totalInvestedYen`・`totalReceivedYen`・`placed` の id 集合・`storedEquipment`・`layout.rails`・`paidRailPoints` が確定前と完全に一致する。
2. 記録の `priceYen` が、実際に引かれた装置代（所持金の減り − 新設セル × 200 万円）と一致する。市場イベントの設備割引がある状態（`equipmentDiscountFactor < 1`）でも、返金額が割引後の額になる。
3. 購入→取消を 5 回繰り返しても `subsidyCapYen` が変わらない。
4. 購入 → `applySubsidy` → 取消：倉庫へ落ちる（所持金は増えず、装置は倉庫、`totalInvestedYen` は変わらない）。
5. 購入 → 改良 → 取消：倉庫へ落ち、レベルが残る。
6. 購入 → `gameHoursElapsed` を 12 時間ちょうどまで進める → 全額返金。12 時間を少し超える → 倉庫へ落ちる。
7. 2 段積んで（A：購入＋計画レール、B：A の新設セルの 1 つを分岐に変えて出るレールだけの確定）、B → A の順に戻すと最初の state に戻る。B を戻す前に A を照合すると railsChanged になる（末尾から戻す理由の確認）。
8. 確定後に装置を `movePlacedTool` → `buildUndoCheck` が toolMoved。`sellEquipment` → toolMissing。新設セルを `removeRail` → railsChanged。どの場合も `prunedBuildStack` がその段とそれより古い段を捨て、新しい段は残す。
9. 関係の無いセルを `removeRail` した後でも、段は残り、戻すと記録どおりの額が返る。
10. 倉庫から置いた段・移動の段：戻すと倉庫へ・元の位置へ。所持金と `totalInvestedYen` は動かない（新設レールの返金を除く）。
11. ストッカーを満杯にしてポートにロットがある装置の段を戻す → `stockerFull` で失敗し、state は 1 ビットも変わらない。
12. 現場ノートの記録：`buyAndPlace` が `notBottleneckMemoKey` を書いた購入を戻すと、記録が購入前の値に戻る。
13. `applyRailPlan`：総額が所持金を 1 円でも超えると false で、state が変わらない。

**DR-S1：つなぐ計画**

- シナリオ（テンプレートの初期状態から）：
  - (1) レール → レール：本線の直線セル S と、その下流の直線セル E。`flows`、計画を足した後に S から E へ届き、問題が増えない。
  - (2) レール → 装置：既存レールに接しない空き床に置いた装置 B（`buyAndPlace`）へ、本線のセルから。`flows`、確定後に B の未接続が無い。
  - (3) 装置 → 装置：B の 1 つ前の工程の装置 A から B へ。`flows`、確定後に `derived` のライン WPH が下がらない。
  - (4) すでに流れている 2 台（テンプレートの隣同士）：`notNeeded`、レールは空。
  - (5) 工程順外：A の次に来ない工程の装置 B へ。`flowsWithNote(.outOfOrder)` で、順位が `stepRanks` と一致する。
  - (6) 経路なし：始点と終点の間を装置で塞いだ配置（範囲 ±6 の中に空きが無い）で `blocked(.noRoute)`。
  - (7) 未接続が残る：終点のレール E が出荷口にもストッカーにも届かない孤立した区間にある配置で、装置の端に `blocked(.unconnected)`。
  - (8) 始点と終点が同じ装置：`blocked(.invalidEnd)`。
- 不変：全シナリオで、計画を足した後の `LayoutAnalysis` に baseline に無い問題が出ない（§2.3 の 1 の見張り）。`evaluateConnection` を計画のレールで呼び直すと `planConnection` と同じ判定になる。同じ入力で 2 回呼ぶと同じ結果になる（決定性）。
- 確定：`applyRailPlan` で敷き、`makeBuildRecord(kind: .connect)` → `undoBuild` で元に戻る（所持金・レールが一致）。
- フロー型搬送で本当に流れるか：(2)(3) の確定後の state で `Engine.tick` を 30 分セッション相当回し、B が処理したロットが増える（B のポートにロットが入った回数、または B の `busyEMA > 0`）、`isSimDeadlocked` が偽。
- 性能：(1)〜(8) と、初期フロアの全空き床への「選択中の装置 → その床に置いた装置」を各 1 回、`planConnection` の所要時間を測り、中央値・最大を出力する。判定は最大 250ms 以下（line-build 第2段c の目標と同じ。目安の 88.7ms は判定にせず、ログで比べる）。

**DR-S2：下書き → 確定**

- `draftRailCells`：1 本のストロークで今の `plannedRailCells` と同じセルになる。2 本目が 1 本目の途中から直交に出る時、1 本目のそのセルが分岐になる（作業用のレイアウトに順に足している確認）。置けないセルは blocked に入り、cells に入らない。
- 総額が所持金を超える下書きは `applyRailPlan` が false で、1 セルも敷かれない（今の「一部だけ敷かれる」が無くなったことの確認）。
- 確定 → `makeBuildRecord(kind: .manualRails)` → `undoBuild` で元に戻る。下書きが既存セルを分岐へ変えた場合、そのセルも確定前の種類に戻る。
- `stats.railCellsBuilt` は確定したセル数だけ増え、下書きの間は増えない（マイルストーン「初めてのレール敷設」は確定で成立する）。

---

## 5. リスクと未決事項

1. **全額返金の期限 12 ゲーム時間（実時間 72 秒）**：仮の値。確かめ方：律速の機種を 1 台足した時の 12 ゲーム時間分の増収（ライン WPH の増分 × 12 時間 × 製品単価）を、その機種の価格と比べてログに出す。増収が価格の 1% を超えるなら短くする。実機で「戻したい時に期限が切れている」と感じるかは本人の判断。
2. **つまみの見つけやすさ**：選択中の装置とレールカードにだけ出すので、まず装置をタップしないと見えない。ToolCard の「次工程」と同じく選択から始まる流れに揃えたが、初見で気づくかは実機で見る。
3. **工程順外を黄にすること**：摩擦監査は順番をエラーにしない方針で、ここでも確定は許す。ただ「つないだのに A のロットがこの道で B へ行かない」は、本人が「つないだつもりが流れない」と受け取る典型の 1 つなので、黄で止めずに出す。黄で十分か、赤（確定不可）にすべきかは実機での判断。
4. **長い接続**：範囲 ±6・新設 40 セルを超える接続は「経路なし」になる。区画をまたぐ長いループは、途中のレールを終点にして 2 回に分けるか、手動レールで描く。
5. **バナーの「戻す」を外すこと**：入口を 1 つにする判断。慣れた本人が戸惑うなら、バナー側に同じスタックの末尾を戻すボタンを戻す（実装は小さい）。
6. **段が消える見え方**：売却・移動・消しゴムのあと、丸ボタンの段数が急に減ることがある。理由は出さない（文字を増やさない）。分かりにくいと言われたら、減った瞬間に丸ボタンを 1 回点滅させる程度にとどめる。
7. **取り消しでの `railCellsBuilt`**：今の `removeRail` と同じく減らさない。敷いて戻すを繰り返すとマイルストーンの数は進むが、今の消しゴムでも同じことができるので、悪用の幅は増えない。
8. **計算はメインスレッド**：§2.4 の目安はこの VM の値。実機の重さは Codemagic の実ビルドの後に、ドラッグの手触りで確かめる。重ければ、間引きの閾値（50ms・100ms）を下げずに、ドラッグ中は判定を 1〜3（`LayoutAnalysis` 1 回）に絞り、4・5 は離した時だけにする。
9. **BRIEF との相違**：(a) 記録に移動の確定も入れる（§1.3 の理由）。(b) 改良・期限切れ・補助金申請後の購入は、無効化ではなく倉庫へ落とす（§1.5 の理由）。(c) レイアウト編集でスタックを全部は消さない（§1.6）。(d) ToolCard の `canUndoBuild` は現物に無い（§1.1）。

# つなぐドラッグ 作業記録（trackDRAG）

- 設計書：`design/connect-drag-plan-2026-12-07.md`
- 指示書：`BRIEF.md`

---

## S0：戻すの多段化と装置代の全額返金（2026-12-07）

- 実装モデル：claude-opus-5-5（Claude Code）
- 範囲：設計 §4.1 の S0 行と、§1.7 の確定の共通化（`applyRailPlan`・`commit`・`commitRailPlan`）。S1・S2 は未着手
- コンパイル：未確認。このセッションでは swiftc（`~/workspace/tools/swift-6.1.2`）が作業ディレクトリの外にあり、実行できなかった。HeadlessCheck の実行とコンパイルの確認は親側で行う

### 変更ファイル

| ファイル | 内容 |
|---|---|
| `FabTycoon/Models/Engine.swift` | 末尾に追加：`BuildRecord`・`BuildToolChange`・`BuildUndoPlan`・`BuildUndoBlock`・`BuildUndoFailure`、`extension Engine` に `buildRefundWindowGameHours`（12）・`applyRailPlan`・`makeBuildRecord`・`buildUndoCheck`・`undoBuild`・`refundPurchase`・`prunedBuildStack`。既存の関数は変えていない（中から呼ぶだけ） |
| `FabTycoon/ViewModels/GameStore.swift` | 旧 `BuildRecord` を削除。`lastBuild` → `buildStack`（最大 20 段）、`layoutRevision`、`BuildOutcome.railsOnly`。`buildAndConnect` を `commit` 経由に変え、`commitRailPlan`・`undoTopBuild`・`topBuildUndoPlan`・`topBuildDropsToStorage` を追加。`didEditLayout` を `invalidatePlanningCaches`／`pruneBuildStack` に分割。`canUndoBuild`・`undoLastBuild` を削除。`buildCost` の target を任意に |
| `FabTycoon/Views/ContentView.swift` | チップの行の左端に常設の丸ボタン（`undoVisible`・`undoTopBuild()`） |
| `FabTycoon/Views/QuickActionChips.swift` | `UndoStackButton`（↶＋段数、倉庫へ落ちる段は `archivebox.fill` を重ねる。a11y「戻す n」） |
| `FabTycoon/Views/BannerView.swift` | 「戻す」ボタン・`undoText`・`undoFailedText`・`showsUndo` を削除。a11y は常に `.combine` |
| `FabTycoon/Views/MapScene.swift` | `confirmPlacement` の switch に `.railsOnly` の 1 ケースだけ追加（下の逸脱 1） |
| `HeadlessCheck/main.swift` | DL 節の後に DR-S0 節を追加 |

セーブ形式（schemaVersion 4）、既存の数値の意味、pbxproj は変えていない。新しいファイルも作っていない。

### 実装の要点

- 記録は確定前後の state の差から作る（`makeBuildRecord`）。装置代の実績は `totalInvestedYen` の差なので、市場イベントの設備割引が入った実価格になる。
- 返金（`refundPurchase`）：所持金に装置代を戻し、`totalInvestedYen` から同額を引く（`max(0, …)`）。装置は倉庫に残さず取り除き、ポートのロットは既存の `evacuatePortLots` でストッカーへ移す。現場ノート用の記録は、今の値が記録の `memoAfter` と同じ時だけ `memoBefore` に戻す。`railCellsBuilt` は減らさない。
- 可否（`buildUndoCheck`）は設計 §1.5 の表を上から順に見る。購入の段は、改良・確定から 12 ゲーム時間超・補助金の申請／緊急交付（`totalReceivedYen + pendingGrantYen` が記録より増えた）のどれかで「倉庫へ」に落ちる。
- 照合（`prunedBuildStack`）は、作業用のコピーで末尾から 1 段ずつ実際に取り消しながら見る。最初に blocked になった段とそれより古い段を捨てる。
- 照合を呼ぶのは、スタック外の編集の後（設計 §1.6 の一覧すべて）と、取消が blocked で失敗した時。確定（`commit`）の後と tick では呼ばない。
- 常設ボタンを押すと、成功して返金があればバナーに「+金額」を出す。stockerFull なら「ストッカー満杯」（既存の語）。blocked の時は何も出さず、段数が減るだけ（設計 §5-6）。

### 設計からの逸脱と理由

1. **MapScene.swift に 1 ケース追加**：S0 の変更ファイルに無いが、`BuildOutcome.railsOnly` を足すと `confirmPlacement` の switch が網羅でなくなりコンパイルが通らない。`finishGhost()` を呼ぶだけの 1 ケースにした（装置の確定では来ない）。
2. **`prunedBuildStack` の照合のしかた**：設計の「末尾から照合」を、各段を今の state で独立に照合するのではなく、コピー上で新しい段から順に取り消しながら照合する形にした。新しい段が古い段の新設セルを描き替えていると、独立に照合した古い段は railsChanged になり、戻せる段を捨ててしまうため（DR-S0-7 で確認）。コピー上でストッカーが満杯になったら、それより古い段は確かめられないので残す。
3. **移動の段を戻せるかを `buildUndoCheck` で判定**：設計 §1.5 の「置けなければ toolMoved と同じ扱い」を、レールを戻した後のレイアウトのコピーで元の位置に置けるかを見て判定した。照合の段階で捨てられるようにするため。
4. **`refundPurchase` の引数**：設計の 3 引数に `memoBefore`・`memoAfter`（既定 nil）を足した。設計 §1.4 の現場ノートの戻し方に要るため。
5. **`BuildUndoBlock` を `Error` に準拠**：`Result<BuildUndoPlan, BuildUndoBlock>` の失敗側に置くため。
6. **12 ゲーム時間の境界**：「ちょうど 12 時間なら全額返金」が浮動小数の誤差で割れないよう、判定に 1e-9 時間の余裕を入れた。
7. **小さな追加**：`BuildRecord.isEmpty`（装置もレールも変わらない確定は積まない。同じ位置への移動など）、`BuildToolChange.toolId`・`placedAt`、GameStore の `topBuildUndoPlan`・`topBuildDropsToStorage`（ボタンの表示用）。`buy`・`switchNode` の後にも `invalidatePlanningCaches` を呼ぶ（旧 `didEditLayout` は呼んでいなかったが、どちらも装置の配置・ポートを変える）。
8. **倉庫のアイコンを重ねる条件**：「購入の段で、倉庫へ落ちる時」だけにした。倉庫から置いた段は戻すと倉庫へ行くのが当たり前なので重ねない。

### HeadlessCheck DR-S0 節

設計 §4.2 の DR-S0 1〜13 をすべて入れた。土台は S2 節の状態と計画（`s2Tut`・`s2Plan`、律速を空き地に置く自動レール）。

- 追加したチェック：61 件。ただし DR-S0-8 の「新設セルの撤去」の 3 件は、A の新設セルが B の描き替えたセル以外に無い時だけ省く（その時は 58 件。省いたら出力にその旨が出る）
- 既存の 1,205 件の判定帯は変えていない。異常の抽選と市場イベントは DL 節と同じく当たらない値に固定し、節の最後に戻す

内訳：

| 項目 | 件数 | 内容 |
|---|---|---|
| DR-S0-1 | 7 | 購入＋計画レール → 取消で所持金・`totalInvestedYen`・`totalReceivedYen`・placed の id・倉庫・レール・`paidRailPoints` が確定前と一致。装置は倉庫に残らない。`railCellsBuilt` は減らない |
| DR-S0-2 | 5 | 装置代の実績 = 所持金の減り − 新設セル × 200 万円。設備割引中は割引後の額で返る |
| DR-S0-3 | 2 | 購入→取消 × 5 回で `subsidyCapYen`・`totalInvestedYen` が変わらない |
| DR-S0-4 | 8 | 申請・緊急交付の後は倉庫へ。交付後も同じ。購入より前に申請した交付が後で交付されても全額返金のまま |
| DR-S0-5 | 3 | 改良後は倉庫へ、レベル 2 が残る |
| DR-S0-6 | 3 | 期限は 12、ちょうど 12 時間は全額返金、少し超えると倉庫へ |
| DR-S0-7 | 6 | 2 段を B → A で戻すと最初に戻る。B の前に A を照合すると railsChanged。`prunedBuildStack` は 2 段とも残す |
| DR-S0-8 | 8 | 移動 → toolMoved、売却 → toolMissing、新設セルの撤去 → railsChanged。どれも照合で A を捨て B を残す |
| DR-S0-9 | 3 | 関係の無いセルの撤去の後も段は残り、記録どおりの額が返る |
| DR-S0-10 | 8 | 倉庫から置いた段は倉庫へ（返金 0）、移動の段は元の位置へ。所持金・`totalInvestedYen` は動かない |
| DR-S0-11 | 3 | ストッカー満杯でポートのロットを移せない → stockerFull、state は 1 ビットも変わらず、照合でも段を捨てない |
| DR-S0-12 | 3 | 現場ノートの記録が購入前に戻る。後から書かれた値は残す |
| DR-S0-13 | 2 | `applyRailPlan` は総額が所持金を 1 円超えると何も変えない。ちょうどなら全部敷ける |

### 全額返金の期限 12 ゲーム時間（設計 §5-1）

コーディネーターの判断で 12 ゲーム時間のまま。確かめ方どおり、DR-S0 節の最後（「DR-S0 §5-1」）で、律速を 1 台足した時の 12 ゲーム時間分の増収の目安（ライン WPH の増分 × 12 時間 × ウェハ 1 枚の売上の目安）と装置代の比を出力する。判定にはしていない。このセッションでは実行できなかったので、数値は親側の実行結果をここに書き写すこと。

- 結果（親側で転記、2026-12-07）：律速 D1 を 1 台足すとライン WPH 8.500 → 10.200、ウェハ 1 枚の売上の目安 502,803 円。12 ゲーム時間の増収の目安 10,257,178 円 ／ 装置代 800,000,000 円 = **1.282%**。設計 §5-1 の目安（1%）をわずかに超えるが、これは目安の推定値であり判定ではないこと、超過幅が小さいことから、コーディネーター判断で期限は 12 ゲーム時間のまま据え置く。最終判断は実機での本人の感触（設計 §5-1）に委ねる申し送りとする。
- 親側検証（2026-12-07）：HeadlessCheck を swiftc -O でコンパイル成功・実行し **1,266 件 OK・0 FAIL・HEADLESS CHECK PASSED**（既存 1,205 ＋ DR-S0 61、条件分岐で省かれる 3 件は今回は発現せず 61 件全部が出た）。View／ViewModel のメンバー参照スイープ：削除したシンボル（lastBuild／undoLastBuild／canUndoBuild 等）への残存参照なし（lastBuildPreview は別物として現存）。

### 申し送り

- コンパイル未確認。親側で HeadlessCheck（Models＋SaveManager＋LinePlanner＋main.swift）と Xcode のビルドを通すこと。GameStore と Views は HeadlessCheck の対象外なので、Codemagic のビルドで確かめる。
- 手動レール（MapScene の `commitStroke`）は S0 ではまだ即時課金で、スタックに積まない。`store.setRail`・`removeRail` の後に照合が走るので、手動レールで段の新設セルを分岐に描き替えると、その段とそれより古い段は捨てられる。S2 で下書き → `commitRailPlan` に移す。
- MapScene 独自の 1 段ストローク取消（`undoLastStroke`）は残っている。S2 で統合する。

---

## S1：つなぐドラッグ（2026-12-07）

- 実装モデル：claude-opus-5-5（Claude Code）。前任のセッション（途中で中断）の続き
- 範囲：設計 §2 と §4.1 の S1 行。S2 は未着手
- コンパイル：未確認。このセッションでも swiftc（`~/workspace/tools/swift-6.1.2`）が作業ディレクトリの外にあり、実行できなかった。HeadlessCheck のコンパイルと実行、Xcode のビルドは親側で行う

### 済んでいた分と、このセッションで足した分

前任の分は、設計 §2 と 1 項目ずつ照らして確かめた。直すべき食い違いは見つからなかったので、本体のコードには手を入れていない。

| ファイル | 前任が入れていた分 | このセッション |
|---|---|---|
| `FabTycoon/ViewModels/LinePlanner.swift` | `searchLink` と `LinkBounds`・`LinkSeed`・`LinkGoal`・`LinkSearch`・`LinkCheck`・`LinkResult`。`planDetour` を `searchLink` 経由に。`ConnectEnd`・`ConnectRole`・`ConnectBlock`・`ConnectNote`・`ConnectVerdict`・`ConnectPlan`、`resolveConnectEnd`・`planConnection`・`evaluateConnection`（中身は `assessConnection`） | 確認のみ |
| `FabTycoon/ViewModels/GameStore.swift` | `ConnectPlanKey`、`connectionPlan(from:to:)` と 16 件のキャッシュ、`hasConnectionPlan`、`lastConnectPlanSeconds`、`evaluateConnection`、`RailPlanPreview`・`railPlanPreview(rails:)` | 確認のみ |
| `FabTycoon/ViewModels/UIModels.swift` | `MapMode.connecting` | 確認のみ |
| `FabTycoon/Views/MapScene.swift` | `TouchMode.connect`、つまみ（描画・当たり判定 44pt）、終点の強調・札・ゴム紐、計画レールの判定色（`FloorEditOverlay` の `connect*`）、間引き（50ms／100ms）、下書きのバーと上の 1 行、`.connecting`、確定直前の `evaluateConnection` と `commitRailPlan(kind: .connect)` | 確認のみ |
| `HeadlessCheck/main.swift` | なし | DR-0 節と DR-S1 節を DR-S0 節の後に追加 |
| `design/connect-drag-log.md` | なし | この節 |

新しいファイルは作っていない。前任が作業用に置いた `.s1-work/`（`planDetour-new.swift`・`connect-new.swift`・`splice.py`）が残っている。中身は LinePlanner.swift に取り込み済みなので、消してよい。

### 前任の実装で設計に無いもの（設計の範囲内の補足として残した）

1. `ConnectRole`（`.start`／`.end`）：設計の `resolveConnectEnd` の引数に型名だけあり、定義が無かった。
2. `LinkBounds`：設計では範囲をタプルで書いていたが、構造体にした。中身は同じ。
3. `ConnectPlan.canCommit`：確定ボタンを押せる判定（flows・flowsWithNote でレールがある時）。所持金はバー側で見る。
4. GameStore の `hasConnectionPlan`・`lastConnectPlanSeconds`：MapScene の間引き（§2.4）の判断に使う。
5. 確定の直前に、`evaluateConnection` に加えて `layoutRevision` も見る。下書きの後にレイアウトが変わっていて計画が変わるなら、確定せず下書きを作り直す。

### HeadlessCheck DR-0 節（8 件）

| 項目 | 件数 | 内容 |
|---|---|---|
| DR-0-1 | 1 | S2 節の自動レールの計画が、変更前のバイナリの出力（`verify/run-s0.log` の「原点 (2,9) 回転 0 計画 3 セル（新設 2）」）と同じ |
| DR-0-2 | 3 | 初期フロアの全原点 × D1・I1・L1 × 回転 0・90 で、`planDetour` が旧の写し `legacyPlanDetour` と全件一致し、`plan` が旧の基本計画と全件一致する。照合の対象に planned・notNeeded・notFound がそろう |
| DR-0-3 | 4 | 区画 (2,0) を買い、D1 を背骨つきで確定した後の区画（keepsCapacity の経路）で、`planDetour` が旧の写しと全件一致し、`plan` が旧の基本計画そのものか notFound に収まる |

### HeadlessCheck DR-S1 節（33 件）

土台はテンプレートの初期状態（`s2Tut`）。B は戻りレーンの内側の空き床 (6,10) に買って置いた D1（未接続）。A は成膜の 1 つ前の工程の装置（I1。ルートで注入の次に成膜が来ない場合は E1）。

| 項目 | 件数 | 内容 |
|---|---|---|
| 前提 | 2 | B を置け、未接続である |
| (1) レール → レール | 3 | S (15,10) → E (15,13)。flows、S を分岐に変え、足した後に S から E へ届き、新設セルから E へ入る |
| (2) レール → 装置 | 3 | S (7,15) → B。flows、`applyRailPlan` で敷くと B の未接続が無くなる |
| (3) 装置 → 装置 | 2 | A → B。flows、確定後に B の未接続が無く、ライン WPH が下がらない |
| (4) もう流れている | 1 | D1 (1,4) → L1。notNeeded、レールは空 |
| (5) 工程順外 | 1 | A → A の次に来ない工程の機種（Catalog の順で最初に (6,10) に置けるもの）。`outOfOrder` の順位が `stepRanks` と一致 |
| (6) 経路なし | 1 | 北岸の L1 → B。blocked(.noRoute)、レールは空 |
| (7) 未接続が残る | 2 | 孤立した 2 セルの区間 (10,13)→(11,13) を置き、B → (10,13)。blocked(.unconnected(B))、最初の候補のレールが入る |
| (8) 同じ装置 | 1 | B → B。blocked(.invalidEnd) |
| 不変条件 | 3 | 全シナリオで問題が増えない、`evaluateConnection` の呼び直しが同じ判定、2 回呼んで同じ結果 |
| 端の決め方 | 4 | 装置のフットプリントと脇、始点の装置は終点にならない、レールと 1 セル以内のレール、分岐の始点は 4 近傍へ寄せる |
| 確定 → 取消 | 4 | (2)(3) で、記録が kind .connect・装置なし・新設セル × 200 万円、`undoBuild` で確定前に戻る |
| フロー型搬送 | 4 | (2)(3) の確定後に 1 秒 × 1,800 回の tick。B の busyEMA > 0、デッドロックにならない |
| 性能 | 2 | A → 初期フロアの全空き床に置いた D1 で、問題が増えず判定の呼び直しが同じ。`planConnection` の最大が 250ms 以下 |

既存の 1,266 件の判定帯は変えていない。DR-0 と DR-S1 を合わせて 41 件増え、全部通れば 1,307 件になる見込み。異常の抽選と市場イベントは DR-S0 節と同じく当たらない値に固定し、節の最後に戻す。

### 設計からの逸脱と理由

1. **DR-0 の旧実装の写し**：設計 §4.2 は「旧 planDetour の写し」を求めているが、変更前の LinePlanner.swift がこの作業ディレクトリに残っていなかった（前任が `splice.py` で置き換え済み。本線のクローンは作業ディレクトリの外で読めない）。そこで `legacyPlanDetour` は、設計 §2.2 に書かれた旧実装の固定値（始点・通過条件・終点・検証の回数）をもとに、`searchLink` を使わず 1 つの関数として書き直した。これで確かめられるのは「一般化した部分（種の並び、source と branch の扱い、終点、検証の回数）が旧の形と同じ出力を出すこと」までで、旧のソースとの一字一句の一致ではない。その穴を埋めるため、変更前のバイナリが実際に出した値との照合（DR-0-1）を入れた。親側で、コーディネーターの A/B ハーネス（line-build-log §12.1、旧 LinePlanner と新 LinePlanner の `plan()` 全数ダンプの diff）も本線のクローンを旧として再実行すること（設計 §4.2 のとおり）。
2. **DR-0 の「(c) の手順を進めた後の区画」**：(c) の最初の 1 手（区画 (2,0) を買って D1 を背骨つきで置く）だけを再現した。keepsCapacity は private で写せないので、`plan` は旧の基本計画との完全一致ではなく、「旧の基本計画そのものか notFound」に収まるかで見た。
3. **(1)(2) の始点**：設計は「本線の直線セル」だが、テンプレートの本線 y=6 は両岸とも装置で埋まっていて分岐が出せない。戻りレーンの直線セルを使った。
4. **(6) の塞ぎ方**：設計は「装置で塞いだ配置」だが、本線のレールで隔てた北岸の L1 から南の B へつなぐ形にした。探索は交差を作らないので、本線を越える経路は無い。

### 性能（親側で転記）

DR-S1 の最後の行に `planConnection` の回数・中央値・最大が出る。設計 §2.4 の目安（中央値 15ms 以下・最大 88.7ms 以下）と比べてここに書き写すこと。

- 結果（親側で転記、2026-12-07）：planConnection 104 回（シナリオ (1)〜(8) を含む）で **中央値 2.1 ms・最大 34.5 ms**。設計の目安（中央値 15 ms 以下・最大 88.7 ms 以下）と判定（最大 250 ms 以下）の両方を十分に下回る。
- 親側検証（2026-12-07）：HeadlessCheck を swiftc -O でコンパイル成功・実行し **1,307 件 OK・0 FAIL・HEADLESS CHECK PASSED**（1,266 ＋ DR-0 8 ＋ DR-S1 33）。さらに A/B ハーネスを本線の旧 LinePlanner を旧として再実行：初期フロアの全原点 × 3 機種（D1・I1・L1）× 回転 0・90 のゴースト 409 件について、旧・新両バイナリの planDetour／plan 出力ダンプが **全行一致（diff 空）**。DR-0 の写しベースの照合の穴はこれで埋まった（ダンプは verify/ab-old.txt・ab-new.txt）。

### 申し送り

- コンパイル未確認。DR-0・DR-S1 のシナリオの期待値は、テンプレートの配置からの手での追跡で決めた。FAIL が出たら、実装の誤りかシナリオの前提の誤りかを出力（各シナリオの判定とセル数を print している）で切り分けること。
- MapScene・GameStore は HeadlessCheck の対象外なので、Codemagic のビルドで確かめる。
- つまみの見つけやすさ・工程順外を黄で出すことの是非は、設計 §5-2・§5-3 のとおり実機で見る。

---

## S2：手動レールのプレビュー → 確定（2026-12-07）

- 実装モデル：claude-opus-5-5（Claude Code）
- 範囲：設計 §3 と §4.1 の S2 行
- コンパイル：未確認。このセッションでも swiftc（`~/workspace/tools/swift-6.1.2`）が作業ディレクトリの外にあり、実行できなかった。HeadlessCheck のコンパイルと実行、Xcode のビルドは親側で行う

### 変更ファイル

| ファイル | 内容 |
|---|---|
| `FabTycoon/ViewModels/LinePlanner.swift` | `draftRailCells(strokes:layout:tools:erased:)` を `plannedRailCells` の後に追加 |
| `FabTycoon/Views/MapScene.swift` | 下書き `railDraft`（`RailDraftStroke` の列）と結果のキャッシュ `RailDraftCache`。`commitStroke`・`railTap` を下書きへ。`confirmRailDraft`・`undoRailStep`・`eraseFromDraft`・`draftEraseTargets`・`railNotice` を追加。レールバーを §3.2 の並びに。`lastStrokeNewCells`・`undoLastStroke()`・`railPreview` を削除 |
| `HeadlessCheck/main.swift` | DR-S1 節の後に DR-S2 節 |

新しいファイルは作っていない（pbxproj は変えていない）。Models・GameStore は変えていない（S0 の `commitRailPlan`・`undoTopBuild`・`topBuildUndoPlan`・`layoutRevision` をそのまま使う）。新しい表示文言も無い（「資金不足」「敷けない ×n」「ストッカー満杯」「完了」「キャンセル」は既存の語）。

### 実装の要点

- 下書き：敷くなぞりは指を離した時に 1 ストロークとして `railDraft` に足すだけで、お金は動かない。1 セルのタップは 1 セルのストロークとして足す（空きセルだけ。既存レールと下書きのセルのタップは何もしない）。1 セルだけのなぞりは今までどおり何もしない。
- 敷くセルは毎回 `LinePlanner.draftRailCells` で今のレイアウトから作り直す。ストロークを順に `plannedRailCells` で変換して作業用のレイアウトに足すので、後のストロークが前のストロークの途中から出ると、そのセルが分岐になる。置けないセルは `blocked` に入れて赤で描く。
- 確定（✓）：`store.commitRailPlan(rails:kind: .manualRails)`。総額が所持金を超える時はボタンを押せず、バーの上に「資金不足」。`Engine.applyRailPlan` が全-or-nothing なので、一部だけ敷く旧挙動は無くなった。確定するとスタックに 1 段積まれ、常設の丸ボタンからも戻せる。
- レールバー：敷く／消す（各 56×44）→ ↶（44×44）→ ✕（44×44、下書きがある時だけ。下書きを全部捨てる）→ ✓（下書きが無ければ「完了」で 88×44、あれば ✓＋総額、最小 88×44）。
- ↶：下書きにストロークがあれば最後のストロークを外す。空なら `store.undoTopBuild()` でスタックの末尾を戻す（返金があればバナーに「+金額」、ストッカー満杯ならバーの上に「ストッカー満杯」。常設の丸ボタンと同じ扱い）。下書きが空でスタックに段がある時は、↶ に段数のバッジを付ける。下書きもスタックも空なら押せない。
- 消しゴム：今のまま即時に撤去・全額返金で、取消の対象外。通ったセルが下書きにあれば、そのセルを下書きから外す（全部のセルが外れたストロークは捨てる）。
- レールモードに入る時・抜ける時（完了・配置の開始・ドック等）は下書きを捨てる。課金していないので何も失わない。
- バーの上の 1 行：なぞり中は数字（敷く：下書き全体の「+新設セル数 総額」で、所持金を超えれば赤。消す：「−撤去数 +返金」）。なぞっていない間は、失敗の語 → 資金不足 → 敷けない ×n の順に 1 つ。

### 設計からの逸脱と理由

1. **下書きの型**：設計 §3.1 は `[[GridPoint]]` だが、`RailDraftStroke`（points と、消しゴムで外した erased の組）の列にした。消しゴムで途中のセルを外す時に、ストロークを割ると残りの 1 セルが「タップ（東向き）」に化けて向きが変わる。ストロークは割らずに外したセルだけを持てば、残りのセルの向き・角はそのままで済む。合わせて `draftRailCells` に `erased: [Set<GridPoint>] = []`（ストロークごとに外すセル）を足した。既定値があるので、設計の 3 引数の呼び方もそのまま使える。
2. **1 セルのストロークの扱いを `draftRailCells` に入れた**：`plannedRailCells` は 2 セル未満で空を返すので、タップ（設計 §3.1 の「1 セルのストローク（東向きの直線）」）は `draftRailCells` の中で東向きの直線にした。既存（下書きを含む）レールの上なら何もしない。
3. **キャッシュのキー**：設計の「(railDraft.count, 最後のストロークの長さ, layoutRevision)」では、消しゴムで下書きからセルを外した時（本数も長さも変わらない）に古い結果が返る。下書きの中身・なぞり中のストローク・`layoutRevision` の全体で比べる形にした。件数は 1 件のまま。
4. **なぞり中の数字の置き場**：設計 §3.2 の並び（敷く／消す・↶・✕・✓＋総額）で幅が埋まり、iPhone の幅ではバーの中央に数字の入る余地がほぼ無い（約 20pt）。なぞり中の数字は、バーの上の 1 行（エラーや案内と同じ場所）に出すようにした。なぞっていない間はそこに資金不足・敷けない ×n が出る。

### HeadlessCheck DR-S2 節（16 件）

土台はテンプレートの初期状態（`s2Tut`）。tick は回さない。空き床の 4 セルの列（1 本目、東向き）、その 2 セル目から南へ 1 セル（2 本目）、戻りレーンの直線から西へ 2 セル（既存レールから出る 1 本）を、初期フロアから走査で選ぶ。

| 項目 | 件数 | 内容 |
|---|---|---|
| DR-S2-1 | 2 | 1 本のストロークは `plannedRailCells` と同じセル（空き床の 1 本、既存レールから出る 1 本。後者は始点を向きを変えず分岐に） |
| DR-S2-2 | 2 | 2 本目が 1 本目の途中から直交に出ると、そのセルが分岐（向きは東のまま、セルは 1 回だけ）。対照：2 本目だけを元のレイアウトで変換すると分岐にならない |
| DR-S2-3 | 1 | 装置に重なるセルは blocked に入り、cells と新設セル数に入らない |
| DR-S2-4 | 1 | 空きセルのタップは東向きの直線 1 セル。既存レール・下書きのセルのタップは何も変えない |
| DR-S2-5 | 1 | erased のセルは下書きから外れ、ほかのセルは残る |
| DR-S2-6 | 2 | 総額 − 1 円では `applyRailPlan` が false で、所持金・レール・paidRailPoints・railCellsBuilt が変わらない。対照：旧方式（セルごとの setRail）なら同じ所持金で一部だけ敷かれていた |
| DR-S2-7 | 5 | 確定できる。記録は kind .manualRails・装置なし・新設 × 200 万円。既存レールを分岐に変えたセルは描き替えとして記録。`undoBuild` で確定前に戻り、分岐にしたセルも直線に戻る |
| DR-S2-8 | 2 | railCellsBuilt は確定した新設セル数だけ増える。下書きの間は state が変わらず、first_rail は確定で成立する |

既存の 1,307 件の判定帯は変えていない。全部通れば 1,323 件になる見込み。

### 申し送り

- コンパイル未確認。親側で HeadlessCheck と Xcode のビルドを通すこと。MapScene は HeadlessCheck の対象外なので、Codemagic のビルドで確かめる。
- DR-S2 のセルは走査で選ぶ。前提が崩れたら `fail` で止まり、選んだセルは節の頭の 1 行に出る。
- 実機で見ること：下書きは今までのなぞりのプレビュー（ゴーストの計画レールと同じ描き方）のまま残るので、「まだ払っていない」ことが ✓＋総額のボタンだけで伝わるか。伝わらなければ、下書きのセルを薄くする等の描き分けを検討する（文字は増やさない）。

## 最終検証（親側、2026-12-08）

- HeadlessCheck（S0〜S2 全部入り）：swiftc -O でコンパイル成功・実行し **1,323 件 OK・0 FAIL・HEADLESS CHECK PASSED**（既存 1,205 ＋ DR-S0 61 ＋ DR-0 8 ＋ DR-S1 33 ＋ DR-S2 16）。既存の判定帯は変更していない。
- View／ViewModel のメンバー参照スイープ：削除したシンボル（lastBuild／undoLastBuild／canUndoBuild／undoLastStroke／lastStrokeNewCells）への残存参照なし。新規 API（draftRailCells／commitRailPlan／connectionPlan／UndoStackButton）は定義と呼び出しの両方を確認。pbxproj は本線と完全一致（新規ファイルなし）。Swift 全 38 ファイルの parse は失敗 0。
- 既存セーブ互換：セーブ形式（schemaVersion 4）に触れる変更は無し（GameState.swift は無変更、BuildRecord は保存しないメモリ上の型）。HeadlessCheck の P3 節（セーブ v4 の往復）が全通過。
- プランナーシナリオ：DR-0（初期フロア全原点＋背骨区画、旧写しと全件一致）＋親側 A/B ハーネス（本線の旧 LinePlanner との出力ダンプ 409 件全行一致）で (25) の計画の非退行を確認。DR-S1 の新規シナリオ (1)〜(8)（接続成功・notNeeded・工程順外・経路なし・未接続・invalidEnd、確定→取消、tick 1,800 回のフロー実走でデッドロックなし）も全通過。
- 未判定（実機でしか分からない）：つまみの見つけやすさ、ドラッグ中の指への追随感と間引きの体感、下書きが「未課金」と伝わるか（S2 の申し送り）、常設の戻すボタンの見た目、工程順外を黄で出すことの受け取られ方、12 ゲーム時間の返金期限の体感。

## シボ判定（2026-12-08）

- 予測 verdict：**条件付き**（確度は低い。見込みの割れ 合格2：条件付き4：却下4 が大きいため「要本人判定」として出す扱い）。レビュアーは独立セッション、実 ID claude-opus-5-5。予測ファイル：~/workspace/projects/persona-review/predictions/2026-12-08-fab-tycoon-connect-drag.md
- 予測された本人の一言：「戻せるようになったんはええな。けど、つなぐやつ、装置タップしてからやないと出てこんのやろ？ マップ自体は前と一緒やし、これで直感的になったかは触らんと分からんわ」
- 通る側の根拠：戻すの多段化と全額返金は触ればすぐ分かる得（C）。新しい語は「経路なし」1つだけ（B1）。
- 落ちる側の根拠：画が0枚で体感が未確認（A1・弱点7）。本人の不満は「構成・マップ」で、今回は入力を1つ足しただけで盤面は不変（D1・D2）。つまみが選択中の装置にしか出ず、気づかれなければ機能が無いのと同じ（C1・C2）。手動レールは2手になった（C）。工程順外の黄と72秒の返金期限も実機判断に回された。
- 条件（直し案）：(1) (27) として渡す前にビルドを通し、操作の動画を撮る。(2) 未接続の装置には選択なしでつまみを常時出す（切断プラグを引ける形に）。(3) レールを作る道が4つに増えたので、どれを消すか本人に選んでもらう。(4) 本人の「ダメダメ」が入力の話か盤面の話かを一言で確かめる。(5) 返金期限は延ばすか、倉庫落ちへの変化を色で見せる。(6) 工程順外の黄は実機の1回で決める。
- コーディネーターの扱い：却下ではないため、トラック内での直し・再検証は行わない。条件は申し送りとして親へ上げる（(2) は実装可能な改善だが、本人の (27) 実機判定と (3)(4) の回答を待つのが順序として正しいと判断）。

## 仕上げ追加：シボ条件(2)（未接続の装置へのつまみ常時表示）

- 実装モデル：claude-opus-5-5（2026-12-08）
- 指示書：`BRIEF-cond2.md`

### 設計判断と根拠

- **対象の定義**：`store.layoutProblems` に `.unconnectedInput` か `.unconnectedOutput` がある装置（入口・出口のどちらか一方でも未接続なら対象）。`FloorDrawData` がランプをグレーにし、切断プラグを出すのと同じ問題リストから同じ書き方で導いており、独自の再計算は足していない。
- **常時表示を未接続に限る理由**：接続済みの装置にまでつまみを出すと、(24) のマップ整理（常時表示は最小限にし、問題がある時だけ出す）と衝突する。未接続のつまみは切断プラグと同じ「問題時」の表示で、切断プラグの脇から引ける形になる。
- **見た目と当たり判定を選択時のつまみと揃える理由**：操作が同じ（引けばつなぐドラッグ）なので、色や形を変えると別の機能に見える。直径（`connectKnobDiameter`）・当たり半径（`connectKnobHitRadius`）・色・アイコンは単独のつまみと共通にした。
- **消え方**：つないで確定すると `layoutProblems` から未接続の問題が消えるので、その装置のつまみも次の描画で消える。専用の状態は持たない。
- 選択中の装置は既存の単独つまみ（`connectKnob`）で出るので、未接続つまみ群からは除いた（二重描画の防止）。掴んでも選択は変えず、既存の `.connect` の流れにそのまま乗る。
- 出す条件のガードは単独つまみと同じ（レールモードでない・ゴーストが無い・つなぐ下書きが無い）。設定は `applyConnectOverlay` の idle 分岐だけなので、ドラッグ中・下書き中は出ない。

### 変更ファイルと実装の要点

変更は `FabTycoon/Views/MapScene.swift` だけ（このログの追記を除く）。新しいファイル・新しい表示文言は無く、Models・ViewModels・HeadlessCheck は変えていない。

- `FloorEditOverlay` に `unconnectedKnobs: [CGPoint] = []`（セル単位）を足した。`connectKnob` はそのまま。
- `unconnectedToolKnobs(layout:) -> [(end: LinePlanner.ConnectEnd, unit: CGPoint)]` を足した。単独つまみと同じガードの後、問題リストから未接続の装置 ID を集め、`store.state.fab.placed` の順に、選択中の装置を除いて `connectKnobUnit(tool:layout:)` で位置を求める（位置が求まらない装置は除く）。
- `applyConnectOverlay` の idle 分岐：単独つまみの設定に加えて `overlay.unconnectedKnobs` を設定する。
- `connectGrab(at:geometry:layout:)`：下書きの終点の印 → 単独つまみ → 未接続つまみ群の順に見る。未接続つまみは同じ当たり判定（中心からの距離が `connectKnobHitRadius` 以下）で、当たった装置の `.tool(id)` を返す。
- 描画：つまみ 1 個の描画を `drawConnectKnob(_:at:)` に切り出し、未接続つまみの全件と単独つまみを同じ見た目で描く（単独つまみは後に描いて上に重ねる）。`drawFloor` 側で `drawConnectOverlay` を呼ぶ条件に `!overlay.unconnectedKnobs.isEmpty` を足した。

### 検証（親側、2026-12-08）

- HeadlessCheck：swiftc -O でコンパイル成功・実行し **1,323 件 OK・0 FAIL・HEADLESS CHECK PASSED**（判定帯は変更していない。今回の変更は View のみで、対象の集合は既存の `layoutProblems` から導くため、追加チェックは無し）。
- View／ViewModel のメンバー参照スイープ：新規シンボル（`unconnectedKnobs`・`unconnectedToolKnobs`・`drawConnectKnob`）は定義と参照が MapScene.swift 内で一致し、不一致ゼロ。削除したシンボルへの残存参照なし。pbxproj は無変更（新規ファイルなし）。
- Swift 全 38 ファイルの parse は失敗 0。
- 未判定（実機でしか分からない）：未接続つまみの見つけやすさ、つまみが複数並んだ時のうるささ、掴み損ねの有無。

## 本線統合の最終検証（親側、2026-12-08）

- trackDRAG（S0〜S2＋シボ条件(2)）の累積差分を変更9ファイル・新規2ファイルで本線（b8b20fa＝(26)）へ統合し、全ファイルが trackDRAG 側とバイト一致することを確認。
- 統合後の本線で HeadlessCheck を実行：**1,323 件 OK・0 FAIL・HEADLESS CHECK PASSED**（完全なログで確認。判定帯は変更していない）。
- design/sprites/generated/ の PNG は trackDRAG 側と完全一致。Swift 全 38 ファイルの parse は失敗 0。pbxproj 全数照合：未登録は残置 2 ファイル（FieldNoteToast.swift／MarketEventToast.swift）のみで、統合前と同状態。

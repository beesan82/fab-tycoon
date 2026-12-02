# UI 再設計 実装ログ

設計書：`design/ui-redesign-2026-12-02.md`。段ごとに追記する。

---

## U1（2026-12-02）

範囲は設計書 §5.3 の U1 行。UIModels・GameStore、MapCard 共通部品、HUD、ドック（4 ボタン）、目標ストリップ、クイックチップ、バナー、経営カードを入れた。カードがまだ無い行き先（研究・製品・販売・補助金・欠陥）は既存シートを開く。

この VM では SwiftUI をコンパイルできないため、確認は下の「機械チェック」までで、実ビルドはしていない。

### ファイルごとの変更

| ファイル | 種別 | 内容 |
|---|---|---|
| `ViewModels/UIModels.swift` | 新規 | §5.1 の型 `MapCard`・`MapMode`・`QuickAction`・`GoalDisplay`・`Banner` を設計書の定義どおりに置いた |
| `ViewModels/GameStore.swift` | 変更 | §5.1 の表どおり。`activeCard`（didSet で装置選択と追跡を外す。装置選択・追跡開始では逆に `activeCard = nil`）、`mapMode`、`quickActions`、`goal`、`banner`／`bannerQueue`／`enqueue`／`dismissBanner`、`sessionFieldNoteCount`。`evaluateR2AfterTick` は現場ノートを `enqueue(.fieldNote)` に替え、マイルストーンと研究完了の差分をバナーへ積む。`detectMarketEventChanges` と `recordPlacementFeedback` も `enqueue` へ。`activeFieldNote`・`dismissFieldNote`・`marketEventNotice`・`dismissMarketEventNotice`・`MarketEventNotice`・`lineEstablishedSignal` を削除。`resetGame` で追加分を初期化 |
| `Views/MapCard.swift` | 新規 | `MapCardContainer`（グラバー、右上の閉じる 44×44pt、下スワイプ 60pt で閉じる）、`MetricCell`、`IconButton44`、`FromTo`。`mapCardBackground()` と `MapCardText` を LotCard.swift から中身を変えずに移した |
| `Views/LotCard.swift` | 変更 | 移設した 2 つを削除し、移設先を示すコメントを 1 行足しただけ。本体は U3 |
| `Views/HUDView.swift` | 書き直し | §3.1。2 段・64pt。引数は `state`・`derived`・`problems`・近道 4 つ。`showNumbers` と設定シートを外した。`clockText` は残した |
| `Views/DockView.swift` | 書き直し | §3.4。建設／問題／経営／資料の 4 ボタン、選択中の強調、ミッション段 3・4 で「建設」を橙に脈動。行き先は `DockItem` で ContentView に返す |
| `Views/GoalStrip.swift` | 新規 | §3.2。`GoalStrip`（40pt のカプセル）と `GoalCard`。ミッション短文 5 件は `MissionText.steps` に置いた |
| `Views/QuickActionChips.swift` | 新規 | §3.3。先頭 3 件、44pt のカプセル、表示はアイコンと数値だけ |
| `Views/BannerView.swift` | 新規 | §3.14。1 行 36pt、5 秒で次へ。種別ラベルは出さない |
| `Views/ManageCard.swift` | 新規 | §3.5。2×2 タイル（72pt）と下段の事務所・数字・設定 |
| `Views/ContentView.swift` | 変更 | §1.2 のレイアウトに組み替えた。下部カードは `store.activeCard` の switch。`facilityRow`・`bubbleArea`・`placementFeedbackChip`・アドバイザー関連・トースト・各 `*Presented` を削除。設定シートと欠陥分析シートの入口を ContentView に移した。`ResearchView`・`SettingsView`・`OfflineReportSheet` は手を付けていない（U2） |
| `Views/MapScene.swift` | 変更 | `hudHeight` 56→64、`goalStripHeight` 40 と `topChromeHeight` を追加し、`fitIfNeeded`・レールバーの上端・ゴースト確定ボタンの上限位置をそれに合わせた。`mapMode` の書き込みと、空き床タップで経営・目標カードを閉じる処理を足した |
| `Views/FieldNoteToast.swift`・`Views/MarketEventToast.swift` | 削除 | BannerView へ統合 |
| `FabTycoon.xcodeproj/project.pbxproj` | 変更 | 新規 6 ファイル（ID `…24`〜`…29`）を追加、削除 2 ファイル（`…22`・`…23`）を外した |

### 判断したこと・設計書からの逸脱

1. **`BuildDrawerTab.remove` を残した。** §5.1 では削除だが、BuildDrawer.swift（U3）が `.remove` を switch と Picker で使っている。今消すと BuildDrawer がコンパイルできないので、BuildDrawer を書き直す U3 で消す。
2. **カードの無い行き先の振り分け。** 投入口・ノード移行→投入口シート、出荷口→出荷口シート、研究→研究棟シート、補助金（緊急も）→事務所シート（国庫補助金節がある）、欠陥→`DefectAnalysisSheet`。どこかで `activeCard` にこれらが入っても、ContentView の `onChange` がシートへ回して `activeCard` を nil に戻す。
3. **マップの事務所タップは経営カードを開く。** §3.11 のタップ先差し替えのうち、MapScene のコールバック先（ContentView 側）で済む事務所だけ U1 で替えた。事務所シートへは経営カードの `chart.bar.doc.horizontal` から入る。投入口・出荷口・研究棟は既存シートのまま。
4. **レールモード中はバナーを隠す。** U1 ではレールバーがまだ上端（目標ストリップの下）にあり、バナーと重なる。待ちは消えず、モードを抜けると出る。レールバーを下端へ移す U3 で外す。
5. **ドックは配置中・レールモード中も出したまま。** §1.2 では専用バーに置き換えるが、配置バーとレールバーが下端へ来るのは U3。U1 で隠しても代わりのバーが無く、下端が空くだけなので触らなかった。クイックチップは §3.3 どおり `mapMode != .normal` で隠す。
6. **マップの空き床タップで閉じるのは経営カードと目標カードだけ。** `MapCardContainer` を使っているのがこの 2 枚だけのため。建設ドロワーは「表示中もマップを触れる」現行の挙動を保ち、問題・レール・ストッカーのカードも現行どおり閉じない（U3 でコンテナへ移す時に揃える）。
7. **WPH タップのバナーに律速工程のアイコンを出していない。** §3.1 は「実測 8.3／上限 8.5」＋律速工程のアイコンだが、§5.1 の `Banner.info(String, isError:)` にアイコンを渡す口が無い。型を変えるのは設計書の範囲外なので、文字だけ出した。U3 で `Banner` に口を足すか判断が要る。
8. **バナーの待ちの捨て方。** 4 件を超えたら `marketEnd` から捨て、無ければいちばん古い待ちを捨てる（後者は設計書に無いので、古い通知ほど価値が低いと判断した）。同じ内容が表示中か待ち中なら積まない。これで同じバナーが続けて出ることが無くなり、`task(id: banner)` だけで表示時間を数え直せる。
9. **現場ノートは 1 件ずつ。** 現場ノートのバナーが表示中・待ち中の間は次のノートを積まない。現行の「1 件出ている間は次を待つ」と同じで、既読にするのは積んだ時点。
10. **詰まり解消の結果**は §3.7 の「→ストッカー n／廃棄 n」を汎用バナーで出した（廃棄 0 でも同じ形）。ProblemsPopover の書き直しは U3 だが、呼び出し元の ContentView でトーストを廃止したため先に替えた。
11. **バナーの現場ノートをタップすると資料室を開くが、そのノートは展開しない。** `LibrarySheet` の `expandNoteId` は U2（§3.16）。
12. **律速の増設チップの評価を省く条件。** `lineWPHAfterAdding` は機種ごとに派生状態を作り直すので、上位の 6 条件で 3 件埋まっている時と、チップを隠している時は評価しない。表示は変わらない。
13. **経営カードの補助金タイル**は、申請可・審査中・待ちのどれでもない時（交付可能額が最低額未満など）に申請可能額を灰色で出した。§3.5 にこの状態の表示が無いため、文字を足さずに済む形にした。
14. **HUD の問題ボタンと 2 段目のセルは 44pt 未満**（1 段 32pt）。§1.2 で上半分は「見るだけ」の領域とされ、同じ入口がドックにあるので、設計書どおりの高さにした。

### 機械チェック（§5.4 のうち U1 で見たもの）

- Models・Persistence・HeadlessCheck：全 10 ファイルの SHA-256 が作業前と一致。
- pbxproj：Swift ファイル 27 件、ファイル参照 27 件、Sources 登録 27 件で過不足なし。削除した 2 ファイルの ID は残っていない。
- 削除したシンボル（`activeFieldNote`、`marketEventNotice`、`MarketEventNotice`、`lineEstablishedSignal`、`FieldNoteToast`、`MarketEventToast`、`facilityRowPresented` ほか）への参照：0 件。
- U1 で作ったファイルの日本語リテラル（a11y 含む）：HUD 9、Dock 4、GoalStrip 10、QuickActionChips 8、BannerView 3、ManageCard 7。いずれも §2.4 の上限内。ContentView のうち U1 で書いた部分は 2 件。句点を含むリテラルは 0 件。
- 句点を含むリテラルが ContentView に 4 件残っている。研究の脚注（`ResearchView`、U2 で ResearchCard へ移す）と設定の脚注・確認文（`SettingsView`、§3.17 で U2）。
- `controlSize(.small)` は ProblemsPopover 1・FacilitySheets 1・MapScene 2 が残っている。どれも U2・U3 で書き直す箇所。
- 文字量の全体計測・`.sheet(` の種類数・`struct X: View` の生成確認は、シートの整理（U2）が済んでから回す。

### 残課題

- 実ビルドでの確認（コンパイル、表示崩れ）。特に設計書 §7 の 1（HUD 2 段が 375pt に収まるか）、6（目標ストリップが目に入るか）、9（バナー 5 秒で現場ノートに気づけるか）。
- U2：EntryCard・ShippingCard・ResearchCard・SubsidyCard・DefectCard を作ったら、ContentView の `isSheetBacked` と `open(_:)` のシート振り分けを消す。`FacilitySheetKind` を office・library に絞る。`LibrarySheet` に `expandNoteId` を足してバナーから渡す。StatsView の `missionTexts` を消す（GoalStrip が置き換え済み）。
- U3：`BuildDrawerTab.remove` の削除、配置バー・レールバーを下端へ移した後にドックを隠す処理とバナーの非表示条件の見直し、MapScene のタップ先（投入口・出荷口・研究棟）と 44pt 判定、`Banner` に律速アイコンの口を足すかの判断。

---

## U2（2026-12-02）

範囲は設計書 §5.3 の U2 行。シートから下部カードへ 5 つ（投入口・出荷口・研究・補助金・欠陥分析）を移し、事務所・資料室を縮め、おかえり・ようこそ・設定の脚注を §3.17 にした。U1 で「既存シートを開く」にしていた行き先は、すべて新しいカードを開く。

U1 と同じく、この VM では SwiftUI をコンパイルできない。今回は python と sed の実行許可も無かったため、確認は grep と目視で回せた「機械チェック」の範囲だけで、実ビルドはしていない。

### ファイルごとの変更

| ファイル | 種別 | 内容 |
|---|---|---|
| `Views/EntryCard.swift` | 新規 | §3.6(a)。面 1（ノード行・学習バー・製品タイル・「切替」）と面 2（2×2 の `FromTo`、学習、停止、排出／廃棄の 2 択、戻る・移行）。旧 EntrySheet・NodeSwitchSheet のロジックを移した。面 2 は `MapCard.nodeSwitch(nodeId:)` で表し、ContentView が `targetNodeId` を渡す |
| `Views/ShippingCard.swift` | 新規 | §3.6(b)。在庫バー＋個数、単価・市況の `MetricCell`、自動販売トグルと「売却 +◯円」。歩留まり 4 行と脚注は削除 |
| `Views/ResearchCard.swift` | 新規 | §3.6(c)。研究中の見出し、系統のセグメント、60pt の行（状態アイコン・名前・効果・費用／時間・「開始」）。`learningText` は行の `book` で開く。無効の行をタップした時だけ `researchBlockReason` を出す。`focusId` があれば系統を合わせてその行へスクロールし、薄く強調する。高さは ToolCard の展開段と同じ `containerRelativeFrame` で 56% |
| `Views/SubsidyCard.swift` | 新規 | §3.6(d)。`MetricCell` 3 つと `book`、状態で 1 つだけ出す 2 行目（緊急・審査中・待ち・不可理由・申請）。国庫補助金の解説は文面を変えず、`book` で開く折りたたみに置いた |
| `Views/DefectCard.swift` | 新規 | §3.6(e)。影響 `−2.3pt`・外した回数・Q バッジ、症状、開示済みヒント、「分析 ◯円」、候補チップ（44pt）、「対策 ◯円」と「外すと費用だけ失う」。外れは候補チップを赤くして横に振り、触覚フィードバックと「解消せず」。当たりは原因名・対策名・`learningNote`。ヒント 3 段目かつ Q3 の名指しは `scope`＋装置名だけ。高さ 56% |
| `Views/FacilitySheets.swift` | 変更 | `FacilitySheetKind` を `office`・`library` の 2 種に。`EntrySheet`・`ShippingSheet`・`NodeSwitchSheet`・`DefectAnalysisSheet` を削除。`LibrarySheet` に `expandNoteId`（そのノートを展開して既読にし、棚の中でスクロール）と、棚の下の「いまのライン」（旧 `littleLawSection` を `LittleLawSection` として移した。読み方の 2 文は文面そのまま）。`WelcomeCardView` を §3.17 に。現場ノートの図鑑チップの `controlSize(.small)` を外した |
| `Views/StatsView.swift` | 変更 | §3.15。節の順を 現在 → 歩留まり → 期間損益 → 目標 → 累計 → 市場イベント に。ミッション節・`missionTexts`・国庫補助金節・異常の案内 2 文を削除。「現在」に時刻（`HUDView.clockText`）と「製品」（`ProductsView` への `NavigationLink`）。「歩留まり」に学習の進みと学習の脚注。期間損益を 3 列の表に。`ProductsView` から切替ボタンと不可理由を外した |
| `Views/ContentView.swift` | 変更 | `isSheetBacked` とシートへの振り分け、`defectSheetPresented` と欠陥分析シート、`onChange(of: activeCard)` を削除。`bottomCard` に 5 枚のカードを足した。バナーの現場ノートは `libraryNoteId` 経由で資料室に渡す。`ResearchView` を削除（ResearchCard へ移設）。`OfflineReportSheet` を §3.17 に。設定の脚注を短くした |
| `Views/MapCard.swift` | 変更 | `FromTo` に `format`（円・% などの書式）を足した。省略時は従来どおり小数 |
| `Views/ToolCard.swift` | 最小変更 | `DefectAnalysisSheet` を削除したため、`showsDefectAnalysis` とシートを外し、`onOpenDefect` で DefectCard を開くようにした。ほかは U3 |
| `Views/MapScene.swift` | 最小変更 | 空き床タップで閉じるカードに U2 の 5 枚を足した（`handleTap` の 1 か所） |
| `Views/ManageCard.swift` | 変更 | 冒頭コメントだけ（行き先が新カードになったこと） |
| `FabTycoon.xcodeproj/project.pbxproj` | 変更 | 新規 5 ファイル（ID `…2A`〜`…2E`）を追加 |

### 判断したこと・設計書からの逸脱

1. **マップの投入口・出荷口・研究棟のタップ先は、MapScene を触らずに新カードへ替わった。** MapScene のコールバックは ContentView の `open(.entry)`／`open(.shipping)`／`open(.research)` を呼んでいるので、`open` を「常に `activeCard` に入れる」にした時点で §3.11 のタップ先差し替えは済んだ。44pt の判定は U3 のまま。
2. **空き床タップで閉じるカードに 5 枚を足した（MapScene）。** U1 の判断 6「`MapCardContainer` を使うカードは空き床で閉じる」に合わせるため。参照が壊れる変更ではないが、1 か所の条件を広げただけなので U2 で入れた。
3. **`FromTo` に書式の口を足した（MapCard.swift）。** §3.6(a) の収入/分・歩留まり・検出率は円や % で出す必要があり、小数だけの `FromTo` では「850000.0→900000.0」になる。既存の呼び出しは変わらない。
4. **面 2 は `MapCard.nodeSwitch(nodeId:)` で表した。** §5.1 の列挙にこの case があるため、カード内の `@State` ではなくこれを使った。面を差し替える時はアニメーションを付けない。「移行」が通ったら面 1 に戻し、排出中の表示を見せる。
5. **排出中は戻すボタンと次ノードのボタンを出さない。** §3.6(a) は排出中の表示だけを書いており、旧シートは排出中でも移行ボタンを出していた。排出中に別の移行を選べると状態が読みにくいので、中止してから選ぶ形にした。
6. **製品タイルの「製造中」には `FromTo` を出さない。** 自分との比較になるため。作れない製品はタイルをグレースケールにして `lock.fill` を付けた。
7. **ノードの警告文。** 止まる工程がある時は `nodeSwitchWarnings` を「／」でつないで 2 行まで、止まらないが警告だけある時は橙で 2 行まで出した。
8. **研究の無効行のタップ。** 無効のボタンはタップを拾わないので、行全体のタップで不可理由を出し入れする。もう一度タップすると消える。費用は資金不足なら赤。
9. **研究の状態アイコン「前提不足」** は `prerequisiteId` が未完了の時だけ。資金不足など他の理由の行はアイコン無しで、ボタンが無効になる。
10. **補助金の状態の並び**は旧 `subsidyStatus` と同じ（緊急 → 審査中 → 待ち → 不可理由 → 申請）。§3.6(d) の箇条の順とは違うが、判定の結果は同じになる。
11. **欠陥分析の「資金不足」。** 対策ボタンは資金不足で無効になるので通常は出ないが、`.insufficientCash` が返った時だけ §3.12 と同じ語で 1 行出す。異常が無い時は緑の `checkmark.circle.fill` だけを出す（旧シートの文は削除）。
12. **ノード移行の学習 2 文（§2.3）を事務所の歩留まり脚注へ移した時の読み替え。** 文面は旧 NodeSwitchSheet のまま、移行先を「次のノード」（`Catalog.nextNode` が遊べる時だけ）、移行元を「いまのノード」として値を埋めた。次のノードが無いか未実装なら、移行先の 1 文は出さない。
13. **事務所の学習の進みは数値とバーだけにした。** 旧 `learningSection` の「学習中／学習完了」と「学習による歩留まり …（初期 … → 上限 …）」の文は、学習歩留まり（色で学習中か分かる）と「初期 → 上限」の数値に置き換えた。「累計投入ウェハ（全ノード）」は累計節と重なるので外した。
14. **`ProductsView` から切替ボタンを外した。** §3.15「操作を 0 に」と §1.1「C 層に残る操作は新規開始だけ」に合わせた。比較（単価・歩留まりの前後、要件の ✓／✗）は残した。切替は EntryCard で行う。
15. **「いまのライン」の項は、未解放の用語なら押せない。** 旧版は未解放でも資料室を開いて一覧を見せていたが、今は資料室の中にあるので、図鑑詳細を重ねるのは解放済みだけにした。脚注「各項をタップすると図鑑が開きます…」は削除。
16. **ようこその 2 行目のアイコン。** §3.17 は文言だけで、アイコンの指定が無い。「長押し：移動」には ToolCard §3.8 の移動ボタンと同じ `arrow.up.and.down.and.arrow.left.and.right` を使った。旧 3 行目（建物の場所）は削除。
17. **設定の脚注は「自動保存、新規開始でセーブは消える」にした。** §3.17 は「自動保存。新規開始でセーブは消える」（1 文、句点なし）と書いており、文面と注記が食い違う。注記を優先し、句点を読点にして 1 文につないだ。確認アラートの 2 文（句点あり）は §3.17「ほかは現行のまま」に従って残した。
18. **おかえりの問題行は、ContentView の `problemSummary` の件数**を渡している。「見る」で報告を閉じ、ProblemsCard を開く。不在時間の隣の効率は `×50%` の形、上限時間は出さない。

### 機械チェック（§5.4）

- Models・Persistence・HeadlessCheck：全 9 ファイルの SHA-256 が作業前と一致（U1 ログの「10 ファイル」は数え違いと思われる。今あるのは Models 7、Persistence 1、HeadlessCheck 1）。
- pbxproj：Swift ファイル 32 件、ファイル参照 32 件、Sources 登録 32 件で一致。新規 ID `…2A`〜`…2E` は既存と重ならない。
- 削除したシンボル（`EntrySheet`、`ShippingSheet`、`NodeSwitchSheet`、`DefectAnalysisSheet`、`ResearchView`、`missionTexts`、`isSheetBacked`、`defectSheetPresented`、`showsDefectAnalysis`）への参照：コメント以外 0 件。
- `.sheet(`：ContentView 4 か所（事務所・資料室、設定、おかえり、ようこそ）と LibrarySheet の図鑑詳細 1 か所で、§4 の 6 種と一致。
- `controlSize(.small)`：ProblemsPopover 1・MapScene 2 が残る。どちらも U3。
- 句点を含むリテラル（U2 で触ったファイル）：SubsidyCard の解説 1 件（例外として許可）、設定の確認アラート 2 件（判断 17）、区分 D の学習本文（資料室 2、事務所 4、図鑑の脚注 1）。U3 のファイル（BuildDrawer・LotCard・RailCard・ToolCard・MapScene）には残っている。
- 日本語リテラル：「ひらがな・カタカナ・漢字を 1 字以上含む文字列リテラル」を grep で数え、字数はその中の非 ASCII 文字の数で数えた（補間の式は数えない）。ベースラインの計測方法は記録が無く、同じ物差しかどうかは確かめていない。

| ファイル | 件 | 字 | 上限（§2.4） |
|---|---|---|---|
| EntryCard | 16 | 4 枚合計 103 | 16/110 |
| ShippingCard | 4 | （同上） | 6/30 |
| ResearchCard | 6 | （同上） | 8/40 |
| DefectCard | 10 | （同上） | 12/110 |
| SubsidyCard | 8 | 165 | 7/220 |
| ContentView | 22 | 140 | 22/250 |
| FacilitySheets | 28 | 213 | 30/600 |
| StatsView | 98 | 639 | 95/1,450 |

- 上限を超えたのは件数の 2 か所。SubsidyCard は §3.6(d) の部品（`MetricCell` 3 つの a11y、`book` の a11y、受け取る・申請・キャプション、解説）を全部置くと 8 件になり、設計の見積もり 7 件より 1 件多い。StatsView は §3.15 で足す物（時刻、学習の進み、学習の脚注 4 件、表の「当期」「前期」）が増えた分で 3 件多い。字数はどちらも上限内。
- 構文パース、メンバー参照照合、`struct X: View` の生成確認のうちスクリプトで回す物は、python の実行許可が無く回せていない。新規の View（EntryCard・ShippingCard・ResearchCard・SubsidyCard・DefectCard・`LittleLawSection`）がどこかで生成されていることは grep で確かめた。

### 残課題

- 実ビルドでの確認（コンパイル、表示崩れ）。コンパイラを通していないので、型推論まわり（`FromTo` の `format` に `MoneyFormat.signedYen` を渡す所、`Grid` の 3 列表、`ShakeEffect`）は特に最初に見る。
- 実機での判定：ResearchCard・DefectCard を 56% にした時のマップの見え方、EntryCard の面 1 が約 250pt に収まるか、資料室で棚＋「いまのライン」＋図鑑が縦に詰まりすぎないか、おかえりの数値 3 つが幅に収まるか。
- 要判断：SubsidyCard と StatsView の件数超え（上の表）を許すか、どこかを削るか。設定の確認アラート 2 文の句点（判断 17）。
- U3：ProblemsPopover の異常行から DefectCard を開く（§3.7）。今は検査装置へカメラを寄せるだけ。ToolCard の `waveform.path.ecg` を §3.8 の形に直す時は `onOpenDefect` をそのまま使える。

---

## U3（2026-12-02）

範囲は設計書 §5.3 の U3 行（最終段）。ToolCard・BuildDrawer・ProblemsCard・LotCard・RailCard／StockerCard を書き直し、MapScene の配置バーとレールバーを下端へ移し、マップ上の新規描画（在庫バー・吹き出し・事務所の旗・投入口のノード名）と §3.12 の文言短縮を入れた。U1・U2 の残課題のうち U3 に回していたもの（`BuildDrawerTab.remove` の削除、ドックの非表示、バナーの非表示条件、タップ先と 44pt 判定、ProblemsCard から DefectCard、ToolCard の欠陥分析の導線）もこの段で片づけた。

U1・U2 と同じく、この VM では SwiftUI をコンパイルできず、実ビルドはしていない。python の実行許可も無かったため、機械チェックは grep で回した。

### ファイルごとの変更

| ファイル | 種別 | 内容 |
|---|---|---|
| `Views/ToolCard.swift` | 書き直し | §3.8。段は 2 つ（コンパクト 168pt／展開 56%）。コンパクト面は 見出し（サムネ 48pt・ID #連番・Lv・状態ランプ＋アイコン・律速の `flame.fill`、2 行目に機種名）、`MetricCell` 3 つ（稼働率・待ち FOUP・工程 WPH）、固定 5 ボタン（改良・移動・回転・倉庫・その他）。改良は prominent で、下に価格（資金不足は赤）とライン WPH の `FromTo`、最大 Lv は「MAX」。検査装置で異常中は先頭に `waveform.path.ecg`（橙）を足して 6 個、平常時は「その他」のメニューに入れる。展開面は数値だけの 2 列グリッド（工程WPH・台数（待機は `+n`）・パス・歩留まり・検出率（検査のみ）・1台・ポート）。売却は `confirmationDialog` をやめ、下段を確認の行（戻る・ライン WPH の `FromTo`・「売却 +◯円」）に差し替え、「ライン停止」「買い戻し不可」を添える。回転・倉庫の失敗はカードを横に振り、触覚フィードバックと 1 行（「回転できない」「ストッカー満杯」）。学ぶ面は現行のまま。`ToolCardInfo` と状態の判定は変えず、`ToolCardStatus.label` だけ §3.8 の表に短縮し、アイコン（`symbolName`）を足した。`ToolCardDetent.full`・`siblingSection`・`sellMessage`・`DefectAnalysisButtonStyle`・`unconnectedText` を削除 |
| `Views/BuildDrawer.swift` | 書き直し | §3.9。高さ 240pt 固定。ヘッダは 装置／倉庫（台数）／レール のアイコンセグメントと閉じる（44pt）。レールは選んだ時点でドロワーを閉じてレールモードへ。フィルタは工程アイコンのチップ（44×40pt、先頭は「全て」、律速の工程に赤い点）。タイルは横スクロールの 104×124pt（スプライト 56pt、ID＋工程色の帯、価格、公称 WPH と `×所持`）。律速の工程で買うとライン WPH が上がる機種に緑の `↑+1.8`、「全て」の時は律速の工程の機種を先頭に。ロック中はグレースケール＋`lock.fill`、タップでバナーに `lockReasons`。長押しで機種名と `FromTo`（ライン WPH・工程歩留まり、検査は検出率も）の吹き出し。倉庫も同じタイル列で、空なら `archivebox`＋「空」。`BuildRailTab`・`BuildRemoveTab`・「i」ボタンと `infoBlock`・案内文 3 件を削除。`EquipmentThumbnail` は残した |
| `Views/ProblemsPopover.swift` | 書き直し | §3.7。構造体名を `ProblemsCard` に改め、`MapCardContainer` に入れた。行全体を 1 つのボタン（52pt）にし、色帯・種別アイコン・短いラベル＋数値・右端の `chevron.right`。詰まりは右端の「解消」（prominent、44pt）だけが実行。ライン停止は「停止」＋工程アイコン列で建設へ、緊急補助金が出る時は右に `cross.case.fill` → SubsidyCard。寸断は `成膜→露光`（端は IN／OUT）、未接続は機種 ID＋入口／出口のアイコン、異常は「異常 −2.3pt」で DefectCard、満杯は「満杯 12/12」でストッカーへカメラ。0 件は緑の `checkmark.circle.fill` だけ。アドバイザー行と `LayoutProblem.message` は出さない。`problemRows()` の条件と `lineBreakPoint` は流用 |
| `Views/LotCard.swift` | 書き直し | §3.13。1 行目（`shippingbox.fill`・ノード名・枚数・画面外の方向・`book`（44pt）・追跡終了（44pt））、2 行目（工程アイコン＋短名＋パス・進捗バー・ステップ）、3 行目（`MetricCell`：経過・うち待ち・良品率。検査後に赤帯なら不良率を赤で）、4 行目（行き先。処理中は `gearshape.2`）。完成は「完成」を出し、3 秒後に追跡を終える。文 2 件と文字ボタン 2 つを削除 |
| `Views/RailCard.swift` | 書き直し | §3.13。RailCard は `MapCardContainer` に `hourglass`＋`×6`（熱色）と先頭ロットの行き先。行き先が装置なら右に `plus.circle.fill`＋工程アイコン（44pt）で BuildDrawer をその工程で開く。助言の文と空の時の文を削除（空は緑のチェックだけ）。StockerCard はバー＋`12/12`（満杯は赤＋警告アイコン）と、ノード別の「`28nm` ×5」。文 3 件と平均ステップを削除。`headLot` は流用 |
| `Views/MapCard.swift` | 変更 | `MapCardText.toolName` を「E1 #2」（機種名なし、§3.13）に、撤去済みの装置を「撤去済み」に、`hoursText` を「12.5h」に。RailCard 用に `toolProcess` と `destinationToolId` を足した |
| `Views/MapScene.swift` | 変更 | §3.10〜§3.12。配置バーとレールバーをドックの位置（下端、64pt）に出す（`bottomBarLayer`）。配置バーは キャンセル（56×52）・回転（56×52）・確定（残り全幅、52pt、`checkmark`＋価格／「置く」／「移動」）、置けない時は確定を無効にしてバーの上に `ghost.error` を 1 行。レールバーは 敷く／消す（各 56×44）・プレビュー数値（`+3 600万円`／`−2 +400万円`、資金不足は赤）・戻す（44）・完了（prominent、56×44）。説明文 2 件を削除し、初回だけ「なぞって敷く・2本指で移動」を 4 秒（`@AppStorage("railCoachShown")`）。浮動ツールバーと上端のレールバーを削除。投入口・出荷口・ストッカーのタップを中心から 44pt 四方に広げた判定（装置・FOUP の後、混雑レールの前）。`MapDecor` に在庫比・吹き出しの有無・目標進捗・ノード名を足し、出荷口の在庫バー（幅 2 セル）、出荷口・事務所・研究棟の SF Symbol の吹き出し、事務所屋上の旗＋進捗バー、投入口のノード名を描いた。§3.12 の文言短縮。通常時の失敗（区画の資金不足）はバナーへ |
| `Views/ContentView.swift` | 変更 | `ProblemsCard` への改名と、異常行・緊急補助金の行き先（`onOpenDefect`・`onOpenSubsidy`）。RailCard に `onOpenBuild`。配置中・レールモード中はドックとカードを出さず、ドックの位置を空けてその枠を測り、`MapScene(bottomBarFrame:)` に渡す。レールモード中にバナーを隠す条件を外した。設定の確認アラート 2 文の句点を外した |
| `ViewModels/GameStore.swift` | 変更 | `BuildDrawerTab.remove` を削除（U1 判断 1 の持ち越し） |

### 判断したこと・設計書からの逸脱

1. **ToolCard のコンパクト面は「最小 168pt」にした。** 改良ボタンの下に価格と `FromTo` の 2 行が入るため、固定 168pt だと切れる計算になる。中身が収まらない時だけ伸びる。
2. **ToolCard の展開面のアイコン**は設計書に指定が無いので、台数 `square.stack`、パス `repeat`、1台 `gauge.with.dots.needle.33percent`、ポート `tray.full` を選んだ。ラベルはどれも 4 字以内。
3. **売却確認の「ライン停止」は旧 `sellMessage` と同じ 2 条件**（工程の稼働台数が 0 になる、またはライン WPH が 0 になる）。「買い戻し不可」は前者の時だけ見る（旧判定と同じ）。
4. **回転の失敗の振り分け。** `rotateFailureReason` は配置エラーなら「回転できない」、ロットの退避先が無ければ「ストッカー満杯」を返す。倉庫の失敗は「ストッカー満杯」。
5. **ToolCard の「その他」は SwiftUI の `Menu`。** 売却はメニューで確認の行へ切り替えるだけで、お金はカード側の「売却 +◯円」で確定する（§3.3 の「お金はカード側で確定」と同じ考え方）。
6. **`BuildDrawerTab.rail` は残した。** §5.1 で消すのは `.remove` だけ。`.rail` が入っていても装置の面を出す。
7. **建設タイルの長押しの吹き出しはドロワーの上端に重ねた。** 指を離すと消える。タイルの位置に追従させると横スクロールと座標の変換が要るため、置き場所を固定した。
8. **ロック中のタイルのタップ**は `lockReasons` を「／」でつないでエラーのバナー（赤）に出す。§1.3-3 で Engine の文はそのまま使ってよい扱い。
9. **ミッション段 4 の「ドロワーのレール区分に橙の点」**（§3.2）をヘッダのレールのセグメントに付けた。
10. **ProblemsCard の右端の動作アイコンは `chevron.right` で統一した。** §3.7 は「右に動作のアイコン」としか書いておらず、カメラ移動とカードを開くで絵を分ける指定も無いため。
11. **ストッカー満杯の行はストッカーへカメラを寄せる**（§3.7 の表どおり。旧版は投入口へ寄せていた）。
12. **マップの空き床タップで閉じるカードに、問題・レール・ストッカーを足した。** どれも `MapCardContainer` に入ったので U1 判断 6 に揃えた。建設ドロワーは閉じない（表示中もマップを触れる現行の挙動）。
13. **配置バー・レールバーの位置は ContentView が測る。** MapScene は `ignoresSafeArea` の中にあり、ホームインジケータの高さを自分では知れない。ContentView はドックの位置を空けたまま残してその枠（グローバル座標）を測り、MapScene はその枠の下端にバーの下端を合わせる。未計測（`.zero`）なら画面下端。
14. **配置中・レールモード中は下部カードも出さない。** 持ち上げ移動では装置が選択されたままになり、ToolCard がバーの上に重なるため。チップは U1 どおり隠している。
15. **レールモード中もバナーを出す**ようにした（U1 判断 4 の解消）。レールバーが下端へ移り、上端で重ならなくなった。
16. **マップの吹き出しの条件はクイックチップ 4・6 の条件そのもの**で、「先頭 3 件に入っているか」は見ていない。`quickActions` は律速の増設候補の評価が重く、state の更新ごとに MapScene でも回したくないため。チップが 4 件目以降に押し出された時は、吹き出しだけ出る。
17. **事務所の補助金の「￥」の文字吹き出しを `yensign.circle.fill` に替えた**（§3.11「同じ絵柄に統一」）。吹き出しの色は 出荷口＝青（90% 以上は橙）、事務所＝緑、研究棟＝紫（完了未読は緑）。
18. **事務所の旗**はミッション中・目標中は橙、全達成は緑。ミッション中の進捗は「段/5」。出荷口の吹き出しを上下させるため、出荷できる在庫がある間は描画の TimelineView を止めない。
19. **投入口の文字の置き場所。** §3.11 の「投入口のプレート：ノード名」と §3.12 の「投入口 IN → IN」を、上のラベルは「IN」、投入口の板の中はノード名（旧「IN」の位置）と読んだ。
20. **配置中の資金不足は「資金不足」だけにした**（旧「資金不足（あと◯円）」）。§3.12 の語に揃え、不明な機種は「購入できない」にした。
21. **レールのプレビューはなぞっている間だけ出す。** なぞる前の「新規 1セル ◯円」は説明文の一部だったので出さない。
22. **設定の確認アラート 2 文の句点を外した**（U2 判断 17 の要判断）。区分 G の句点 0 件（§1.3-1）を優先し、文面は変えず文末の「。」だけ外した。
23. **HUD の WPH タップのバナーに律速工程のアイコンは足さなかった**（U1 判断 7 の持ち越し）。`Banner` は §5.1 で型が決まっており、口を足すと設計書の型から外れる。今は「実測 8.3／上限 8.5」の文字だけ。
24. **DefectCard の Q3 の名指しも「E1 #2」の形になった。** `MapCardText.toolName` を §3.13 に合わせて短くしたため。§3.6(e) の「scope＋装置名だけ」とは、機種名が ID に替わる点だけ違う。
25. **LotCard の `book` の読み上げは工程名**（Models の文字列）、方向の矢印には読み上げラベルを付けていない（矢印の文字がそのまま読まれる）。どちらも件数の上限に合わせた。

### 機械チェック（§5.4）

1. 文字量（U2 と同じ物差し：ひらがな・カタカナ・漢字を 1 字以上含む文字列リテラルを grep で数え、字数はその中の非 ASCII 文字。補間の中に引用符がある 1 件（「代表メーカー：」）は分割されるので数えは近似）

| 範囲 | 件 | 字 | 目標 |
|---|---|---|---|
| 全体（Views 全部） | 327 | 1,736 | 350/3,800 以下 |
| 区分 G | 203 | 884 | 230/1,750 以下 |
| 区分 D（StatsView・FacilitySheets） | 124 | 852 | 125/2,050 以下 |

| ファイル（U3 で触った物） | 件 | 字 | 上限（§2.4） |
|---|---|---|---|
| ToolCard | 38 | 135 | 34/260 |
| BuildDrawer | 8 | 19 | 12/70 |
| ProblemsPopover（ProblemsCard） | 9 | 22 | 10/50 |
| LotCard（`MapCardText` の 4 件を含む） | 11 | 31 | 12/70 |
| RailCard・StockerCard | 4 | 11 | 6/30 |
| MapScene | 27 | 104 | 26/200 |
| ContentView | 20 | 138 | 22/250 |

   - 件数の上限を超えたのは 2 ファイル。字数はどちらも上限内。
   - ToolCard（+4）：a11y ラベルが 9 件（高さ切替・閉じる・律速・その他・稼働率・改良・移動・回転・倉庫）あり、設計書の見積もり「約 5」より多い。残りは §3.8 で指定された物（状態 7、グリッド 7、メニュー、売却確認、失敗 2）と学ぶ面 6 件（§2.3 で変えない）。同じ語の重複（「戻る」「売却」「欠陥分析」「工程WPH」「待ち」）は 1 件にまとめた。a11y は §1.3-5・§2.3 で削らない扱いなので、これ以上は削っていない。
   - MapScene（+1）：配置バーのアイコン 2 つの a11y（キャンセル・回転）が §3.12 の内訳に無い。重複（売地・キャンセル・資金不足・ストッカー満杯・置けない）は 1 件にまとめ、配置中の「資金不足（あと◯円）」は「資金不足」に寄せた。
   - U2 から持ち越しの SubsidyCard（8/7）と StatsView（98/95）は今回触っていない。
2. 区分 G のファイルで句点「。」を含むリテラル：SubsidyCard の国庫補助金の解説 1 件だけ。
3. Views 内の `controlSize(.small)`：0 件。
4. `.sheet(`：ContentView 4 か所（事務所・資料室、設定、おかえり、ようこそ）と LibrarySheet の図鑑詳細 1 か所。§4 の 6 種と一致。
5. `struct X: View` の生成確認：View 構造体 46 個すべてに生成箇所がある（新規の `BuildShopRow`・`BuildStorageRow`・`BuildModelTile`・`BuildModelInfoBubble`・`BuildProcessChip`・`ProblemsCard` を含む）。
6. 構文パースとメンバー参照照合はコンパイラが無く回せていない。pbxproj は Swift ファイル 32 件・ファイル参照 32 件・Sources 登録 32 件で一致（U3 はファイルの追加・削除なし。ProblemsCard はファイル名 `ProblemsPopover.swift` のまま）。削除したシンボル（`ProblemsPopover`、`DefectAnalysisButtonStyle`、`siblingSection`、`sellMessage`、`ToolCardDetent.full`、`BuildRailTab`、`BuildRemoveTab`、`BuildDrawerTab.remove`、`ghostToolbar`、`railModeBar`、`railStatus`、`drawBubble`、`unconnectedText`）への参照はコメント以外 0 件。
7. `FabTycoon/Models`（7）・`FabTycoon/Persistence`（1）・`HeadlessCheck`（`main.swift` と `fixture-v4.json` の 2）の全 10 ファイルの SHA-256 が作業前と一致。U2 ログの「9 ファイル」は fixture を数えていない（U1 の 10 が正しい）。

### 残課題

- 実ビルドでの確認（コンパイル、表示崩れ）。最初に見る所：ToolCard の `Menu` と `IconButton44` の並び、BuildDrawer の `onTapGesture` と `onLongPressGesture` の併用（横スクロールの中）、MapScene の `context.resolve(Image(systemName:))` と `shading`、ContentView の `GeometryReader` によるドック枠の計測。
- 実機での判定（§7 の 3・4・8・11 に当たる）
  - 配置バー・レールバーがホームインジケータに掛からず、ドックと同じ高さに出るか（判断 13）。
  - ゴーストから離れた下端の確定ボタンで置きやすいか（§7-8）。キャンセルと確定の離れ方。
  - ToolCard のコンパクト面が 168pt 前後に収まるか、5〜6 ボタンが 375pt 幅で 8pt 間隔を保てるか。
  - 建設タイルの長押しが横スクロールと競合しないか。スプライト＋ID で機種を見分けられるか（§7-3）。
  - 在庫バー・吹き出し・旗が初期ズーム（1 セル約 15pt）で読めるか、出荷口の「OUT」ラベルと在庫バーが重ならないか、ドット絵と馴染むか（§7-11）。
  - 投入口・出荷口・ストッカーの 44pt の判定が、隣の装置やレールのタップを奪わないか。
- 要判断
  - ToolCard（38/34）と MapScene（27/26）の件数超えを許すか。どちらも超過分は a11y ラベル。
  - マップの吹き出しを「チップの先頭 3 件に入っている時だけ」にするか（判断 16）。
  - HUD の WPH バナーに律速工程のアイコンを出すために `Banner` の型を広げるか（判断 23）。
  - U2 から持ち越しの SubsidyCard（8/7）と StatsView（98/95）の件数超え。

---

## シボレビュー対応（2026-12-02）

### レビュー予測（条件付き・要本人判定）

擬似佐事レビューの予測は、実機を見ていない条件での読みで、当たるかどうかは本人の実機判定で決める。

予測ファイル：`~/workspace/projects/persona-review/predictions/2026-12-02-fab-tycoon-ui-redesign.md`（レビュアー実 ID `claude-fable-5-2`、事前登録済み）。
予測 verdict は **条件付き（要本人判定・確度は低い）**。見込みの割れ方は 合格 2：条件付き 4.5：却下 3.5。
本人が言いそうな一言（予測）：「文字は減ったな、だいぶマシや。でもこのアイコン何の数字なん？　あとマップはそのまんまやん。触ってみな分からんわ」。
主な根拠：文の排除とカード化は物差し B1 の合格形に沿う／ただし開いた瞬間の要素数は減っておらず「文字多い」が「ごちゃごちゃ」に言い換わる恐れ／アイコンだけの数値（HUD 2 段目・建設タイルの ID 表示）が読めるかは未判定／「スマホでできない」の原因がマップ側（セル 15.6pt・ジェスチャ・絵）にある場合は今回の範囲外で却下に倒れる／学習コンテンツが奥に沈み「学習どこ行ったん」の恐れが中くらい／View 層ほぼ全部を未コンパイルで書いており、初回ビルドが落ちれば枠の減りが先に気になる。
直し案のうち、このトラックで対応したのは「＋」表記の不整合（下記）のみ。他の案（渡す前にコンパイルと画面 3 枚の撮影、HUD 2 段目への 2 字ラベル、建設タイルへの機種名、初回表示の削減、学習を本流に 1 か所）は、設計書 §7 の「外れた時の逃げ道」にあたるため実機判定の結果を受けて判断するものとして申し送る。

### 不整合の修正（1 件）

ミッションとようこその案内が「＋」で建設を指していたが、実際の建設ボタンはドックの金づち（`DockView.swift` の `dockButton(.build, …, systemImage: "hammer.fill")`）で、常時表示の「＋」は画面に無い。文言とアイコンをドックに合わせた。

| ファイル | 変更前 | 変更後 |
|---|---|---|
| `Views/GoalStrip.swift`（`MissionText.steps` 段 3） | 「＋で装置を置く」 | 「建設で装置を置く」（8 字、9 字以内の制約内） |
| `Views/FacilitySheets.swift`（`WelcomeCardView` の guideRow） | `plus.circle.fill`／「＋：建設」 | `hammer.fill`／「建設：装置を置く」 |
| `Views/FacilitySheets.swift`（同じ箇所の §3.17 コメント） | 「＋：建設」 | 「建設：装置を置く」 |

ほかのミッション文言、ようこその他の 2 行、アイコンは変えていない。この VM ではコンパイルできないため、実ビルドでの確認は未実施。

---

## コーディネーター検証（2026-12-02、実装セッションとは独立に実施）

### 検証結果（全段完了後＋シボ対応の修正後）
- **HeadlessCheck：886 件全通過**（HEADLESS CHECK PASSED、exit 0）。実行は 3 回：1 回目は学習曲線チェック「実30分後のライン歩留まり」が 70.68%（帯 76〜81%）で停止したが、Models が変更前とバイト一致のため実装起因ではありえず、2 回目で同チェックを通過（非決定性のフレークと判定）。2 回目は実行時の作業ディレクトリ違いで fixture を読めず停止（検証側のミス）。3 回目で全通過。判定帯の変更はなし。
- **View 層メンバー参照スイープ：503 セグメント照合・不一致 0**。負テスト（存在しないメンバー参照を注入したファイル）で検出できることも確認済み。
- **pbxproj：ディスク上 32 ファイル＝参照 32 件で全数一致**。全 Swift ファイルの構文パース通過。
- **Models・Persistence・HeadlessCheck：全 9 ファイルが変更前とバイト一致**（md5 照合）。schemaVersion 4 の互換に影響なし。
- 補助チェック：Views 内の `controlSize(.small)` は 0 件。`.sheet(` は 6 種（事務所・資料室・図鑑詳細・設定・おかえり・ようこそ）のみ。ゲーム画面（区分 G）で句点を含むリテラルは SubsidyCard の学習本文 1 件のみ（他は区分 D の学習本文）。定義した View 構造体 46 個すべてに生成箇所あり（実装側 grep 確認）。

### 文字量の実績（コーディネーター計測。変更前後で同一の物差し）
計測方法：Views 内の文字列リテラルのうち日本語を 1 字以上含むものを抽出（補間の式も文字列として数える）。

| 指標 | 変更前 | 変更後 | 増減 |
|---|---|---|---|
| リテラル件数 | 543 | 337 | −38%（設計目標 350 以下を達成） |
| 総文字数（補間の式を含む） | 11,370 | 4,118 | −64%（設計目標 3,800 以下には 318 字超過） |
| 可視テキスト文字数（補間を除いた実テキスト） | 5,403 | 1,884 | −65% |
| 日本語文字数 | 4,815 | 1,722 | −64% |

- 総文字数の目標超過は、a11y ラベルや書式文字列に含まれる補間の式（`\(...)` のソースコード部分）が中心で、画面に出る文字ではない。可視テキストでは設計の狙い（−66%）とほぼ一致する削減になっている。物差しの食い違いとして記録し、数値合わせのためのコード変更はしない。
- ファイル別の件数上限を超過したのは 4 ファイル（ToolCard・MapScene・SubsidyCard・StatsView）。超過分はいずれも a11y ラベルで、設計書 §2.3 が「削らない」とした区分。字数は全ファイル上限内。

### 申し送り（未判定・要判断）
- **実機判定が前提**：SwiftUI の実コンパイルはこの VM では不可能で、初回ビルドの成否・表示崩れ・片手操作感・誤タップ率はすべて未判定。設計書 §7 の 12 項目がそのまま判定リストになる。ビルドには Codemagic の月次枠を使うため、枠を何回分使ってよいかは本人の判断が要る（シボレビューの直し案の筆頭も同じ点）。
- シボ予測は「条件付き（要本人判定）」。条件と直し案は本ログの「シボレビュー対応」の節と予測ファイルに記録済み。マップそのもの（セルの小ささ・ジェスチャ・絵）は今回の範囲外で、「スマホでできない」の原因がそこにあれば次の作り直し対象になる。
- 本線（~/workspace/projects/fab-tycoon）へは未統合・未 push（このトラックの範囲外）。

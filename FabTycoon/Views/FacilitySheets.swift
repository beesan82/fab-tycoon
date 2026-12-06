import SwiftUI

// MARK: - 施設シート（C 層：詳細に沈める物）
// 設計書 design/ui-redesign-2026-12-02.md §1.1・§3.15・§3.16。シートは事務所（StatsView）と資料室（GlossaryView＋現場ノート）の 2 種。
// 研究棟・投入口・出荷口・ノード移行・欠陥分析は下部カードへ移した（ResearchCard・EntryCard・ShippingCard・DefectCard、§3.6）。

enum FacilitySheetKind: String, Identifiable, Hashable {
    case office, library

    var id: String { rawValue }

    var title: String {
        switch self {
        case .office: return "事務所"
        case .library: return "資料室"
        }
    }
}

/// シートの出し分け対象に使う文字列 ID の包み（.sheet(item:) 用）
private struct FacilityStringTarget: Identifiable {
    let id: String
}

struct FacilitySheetView: View {
    @EnvironmentObject private var store: GameStore

    let kind: FacilitySheetKind
    /// 資料室を開くときに詳細を出す図鑑エントリ（ToolCard の「図鑑で読む」から）
    var glossaryTargetId: String? = nil
    /// 資料室を開くときに展開しておく現場ノート（バナーから、§3.16）
    var expandNoteId: String? = nil

    var body: some View {
        switch kind {
        case .office:
            FacilityNavigation(title: kind.title) {
                StatsView()
            }
        case .library:
            LibrarySheet(targetId: glossaryTargetId, expandNoteId: expandNoteId)
        }
    }
}

/// NavigationStack＋見出し＋「閉じる」の共通枠
private struct FacilityNavigation<Content: View>: View {
    @Environment(\.dismiss) private var dismiss

    let title: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        NavigationStack {
            content()
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("閉じる") { dismiss() }
                    }
                }
        }
    }
}

// MARK: - 資料室

/// GlossaryView は自前の NavigationStack を持ち、パスを外から渡せない（遷移先は navigationDestination(for: String)）。
/// GlossaryView を変えずに済ませるため、建物名と「閉じる」は上に帯で出し、
/// 開くエントリの指定があれば図鑑の上に詳細をもう 1 枚シートで重ねる（閉じると図鑑一覧に戻る）
private struct LibrarySheet: View {
    @EnvironmentObject private var store: GameStore
    @Environment(\.dismiss) private var dismiss

    let targetId: String?
    /// 開いた時に展開しておく現場ノート（バナーから開いた時、§3.16）
    var expandNoteId: String? = nil

    @State private var detailTarget: FacilityStringTarget?
    @State private var didOpenTarget = false
    /// このセッションで開いた現場ノート（未読バッジ用）。
    /// 割り切り：保存はしない。seenFieldNoteIds は「トーストで出た＝棚に並ぶ」の意味で使い、
    /// 「資料室で読んだか」はセーブに持たないため、アプリを再起動すると棚の全ノートが未読に戻る
    @State private var openedNoteIds: Set<String> = []
    /// 展開して本文を表示中のノート
    @State private var expandedNoteId: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(FacilitySheetKind.library.title)
                    .font(.headline)
                Spacer()
                Button("閉じる") { dismiss() }
            }
            .padding(.horizontal)
            .padding(.vertical, 10)
            .background(.bar)
            fieldNoteShelf
            // 棚の下に「いまのライン」（旧 EntrySheet のリトルの法則ライブ、§3.16）
            LittleLawSection { termId in
                detailTarget = FacilityStringTarget(id: termId)
            }
            .background(Color(.secondarySystemBackground))
            GlossaryView()
        }
        .task {
            guard !didOpenTarget else { return }
            didOpenTarget = true
            // バナーから開いた時は、そのノートを展開して既読にする（棚に並んでいるノートだけ）
            if let expandNoteId, store.state.stats.seenFieldNoteIds.contains(expandNoteId) {
                expandedNoteId = expandNoteId
                openedNoteIds.insert(expandNoteId)
            }
            // 未解放のエントリは本文を見せない（GlossaryView の一覧と同じ扱い）
            guard let targetId,
                  Engine.glossaryEntries(state: store.state).contains(where: { $0.id == targetId && $0.unlocked })
            else { return }
            // 資料室シートの表示アニメーションが終わってから重ねる
            try? await Task.sleep(for: .seconds(0.35))
            detailTarget = FacilityStringTarget(id: targetId)
        }
        .sheet(item: $detailTarget) { target in
            GlossaryDetailSheet(entryId: target.id)
                .environmentObject(store)
        }
    }

    // MARK: 現場ノートの書棚（§4.3）

    /// トーストで出た（seenFieldNoteIds に入った）ノートをカタログ順に。0 件なら棚ごと出さない。
    /// GlossaryView が自前の NavigationStack を持つので List には混ぜず、上に高さを抑えた棚として置く
    @ViewBuilder
    private var fieldNoteShelf: some View {
        let seen = store.state.stats.seenFieldNoteIds
        let notes = Catalog.fieldNotes.filter { seen.contains($0.id) }
        if !notes.isEmpty {
            let unreadCount = notes.filter { !openedNoteIds.contains($0.id) }.count
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 6) {
                    Label("現場ノート", systemImage: "note.text")
                        .font(.subheadline.bold())
                        .foregroundStyle(.orange)
                    Text("\(notes.count) 件")
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    Spacer()
                    if unreadCount > 0 {
                        Text("未読 \(unreadCount)")
                            .font(.caption2.bold())
                            .monospacedDigit()
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Color.orange))
                    }
                }
                .padding(.horizontal)
                .padding(.vertical, 8)
                ScrollViewReader { reader in
                    ScrollView {
                        VStack(spacing: 0) {
                            ForEach(notes) { note in
                                fieldNoteRow(note)
                                    .id(note.id)
                                Divider()
                                    .padding(.leading)
                            }
                        }
                    }
                    .onChange(of: expandedNoteId) { _, noteId in
                        // バナーから開いた時は、展開したノートが棚の中で見えるようにする
                        guard let noteId, noteId == expandNoteId else { return }
                        reader.scrollTo(noteId, anchor: .top)
                    }
                }
                // 図鑑一覧が隠れないように棚の高さを抑える（展開中は少し広げる）
                .frame(maxHeight: expandedNoteId == nil ? 180 : 300)
            }
            .background(Color(.secondarySystemBackground))
        }
    }

    private func fieldNoteRow(_ note: FieldNoteSpec) -> some View {
        let isExpanded = expandedNoteId == note.id
        let isUnread = !openedNoteIds.contains(note.id)
        // fn.little は実数値入りの見出し
        let title = Engine.fieldNoteTitle(id: note.id, state: store.state, derived: store.derived)
        return VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(.easeOut(duration: 0.2)) {
                    if isExpanded {
                        expandedNoteId = nil
                    } else {
                        expandedNoteId = note.id
                        openedNoteIds.insert(note.id)
                    }
                }
            } label: {
                HStack(spacing: 8) {
                    Text(title)
                        .font(.subheadline.weight(isUnread ? .bold : .regular))
                        .foregroundStyle(.primary)
                        .multilineTextAlignment(.leading)
                        .lineLimit(isExpanded ? nil : 2)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    if isUnread {
                        Text("未読")
                            .font(.caption2.bold())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Color.orange))
                    }
                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if isExpanded {
                Text(note.body)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                fieldNoteGlossaryChips(note.relatedGlossaryIds)
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
    }

    /// 関連図鑑のチップ（FieldNoteToast と同じ見た目）。タップで detailTarget 経由で図鑑詳細を重ねる。
    /// 未解放の用語は本文を見せない扱い（.task の targetId と同じ）なので、鍵つきで無効にする
    private func fieldNoteGlossaryChips(_ ids: [String]) -> some View {
        let terms = ids.compactMap { Catalog.glossaryTerm(id: $0) }
        let unlockedIds = Set(Engine.glossaryEntries(state: store.state).filter { $0.unlocked }.map { $0.id })
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(terms) { term in
                    let unlocked = unlockedIds.contains(term.id)
                    Button {
                        detailTarget = FacilityStringTarget(id: term.id)
                    } label: {
                        Label(term.term, systemImage: unlocked ? "books.vertical" : "lock.fill")
                            .font(.caption.bold())
                    }
                    .buttonStyle(.bordered)
                    .tint(.orange)
                    .disabled(!unlocked)
                }
            }
        }
    }
}

private struct GlossaryDetailSheet: View {
    @Environment(\.dismiss) private var dismiss

    let entryId: String

    var body: some View {
        NavigationStack {
            GlossaryDetailView(entryId: entryId)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("図鑑へ") { dismiss() }
                    }
                }
        }
    }
}

// MARK: - 資料室「いまのライン」（リトルの法則ライブ、§4.4。ui-redesign §3.16 で旧 EntrySheet から移した）

/// 実測の 3 値で WIP ＝ スループット × サイクルタイム を見せる。
/// 値は Engine.fieldNoteTitle の fn.little と同じ出どころ（ロット数・throughputEMA ÷ 25・cycleTimeEMA ÷ 60）。
/// 各項をタップすると対応する図鑑エントリを開く（未解放の用語は押せない）
private struct LittleLawSection: View {
    @EnvironmentObject private var store: GameStore
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var onOpenTerm: (String) -> Void

    var body: some View {
        let sim = store.state.fab.sim
        let wip = sim?.lots.count ?? 0
        // throughputEMA はウェハ／ゲーム時間 → 1 FOUP ＝ 25 枚で FOUP／時に
        let throughput = (sim?.throughputEMA ?? 0) / 25
        // cycleTimeEMA はゲーム分 → ゲーム時間に
        let cycleTime = (sim?.cycleTimeEMA ?? 0) / 60
        VStack(alignment: .leading, spacing: 6) {
            Text("いまのライン")
                .font(.subheadline.bold())
            if dynamicTypeSize.isAccessibilitySize {
                VStack(spacing: 2) {
                    littleTerm(value: "\(wip)", label: "WIP", unit: "FOUP", termId: "term.wip")
                    littleOperator("＝")
                    littleTerm(value: MoneyFormat.decimal(throughput, digits: 2), label: "スループット", unit: "FOUP／時", termId: "term.little")
                    littleOperator("×")
                    littleTerm(value: MoneyFormat.decimal(cycleTime, digits: 1), label: "サイクルタイム", unit: "時間", termId: "term.cycletime")
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
            } else {
                HStack(alignment: .top, spacing: 4) {
                    littleTerm(value: "\(wip)", label: "WIP", unit: "FOUP", termId: "term.wip")
                    littleOperator("＝")
                    littleTerm(value: MoneyFormat.decimal(throughput, digits: 2), label: "スループット", unit: "FOUP／時", termId: "term.little")
                    littleOperator("×")
                    littleTerm(value: MoneyFormat.decimal(cycleTime, digits: 1), label: "サイクルタイム", unit: "時間", termId: "term.cycletime")
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
            }
            if cycleTime > 0 {
                Text("ライン上の行列（WIP）が伸びたら、出荷ペースが落ちたのか、1 個が出るまでの時間が延びたのかを見比べよう。装置を足してスループットが上がると、同じ WIP でもサイクルタイムは縮む。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("最初の FOUP が出荷されると、サイクルタイムが測れるようになります。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
    }

    /// 数式の 1 項（大きな値＋名前＋単位）。タップで対応する図鑑エントリを開く
    private func littleTerm(value: String, label: String, unit: String, termId: String) -> some View {
        let unlocked = Engine.glossaryEntries(state: store.state).contains { $0.id == termId && $0.unlocked }
        return Button {
            onOpenTerm(termId)
        } label: {
            VStack(spacing: 2) {
                Text(value)
                    .font(.title.bold())
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .foregroundStyle(.primary)
                Text(label)
                    .font(.caption2.bold())
                    .foregroundStyle(.blue)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Text(unit)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        // 未解放の用語は本文を見せない（GlossaryView の一覧と同じ扱い）
        .disabled(!unlocked)
        .accessibilityLabel(Text("\(label) \(value) \(unit)"))
        .accessibilityHint(Text("図鑑で読む"))
    }

    private func littleOperator(_ symbol: String) -> some View {
        Text(symbol)
            .font(.title2.bold())
            .foregroundStyle(.secondary)
            .padding(.top, 4)
    }
}

// MARK: - ようこそカード（新規開始の導入カード／旧セーブ初回の移行告知、§5.3・改善設計 §2.2.1）

enum WelcomeCardKind: String, Identifiable {
    /// 新規開始の初回起動に出す導入カード
    case intro
    /// R1 より前のセーブに 1 回だけ出す、マップ中心化の移行告知
    case mapRebuild

    var id: String { rawValue }
}

struct WelcomeCardView: View {
    var kind: WelcomeCardKind = .mapRebuild
    var onClose: () -> Void
    @ScaledMetric(relativeTo: .largeTitle) private var iconSize: CGFloat = 40

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: kind == .intro ? "building.2.fill" : "map.fill")
                .font(.system(size: iconSize))
                .foregroundStyle(.blue)
            Text(kind == .intro ? "第1ファブへようこそ" : "マップ中心になりました")
                .font(.title3.bold())
                .multilineTextAlignment(.center)
            VStack(alignment: .leading, spacing: 12) {
                switch kind {
                case .intro:
                    // 改善設計 §2.2.1【案、本人判定】：ゲーム画面の句点なしの規則（ui-redesign §1.3-1）で各行に句点を付けない
                    guideRow("exclamationmark.triangle.fill", "赤枠の装置がラインの速さを決める")
                    guideRow("hammer.fill", "建設で装置を置いて流れを増やす")
                    guideRow("magnifyingglass", "異常が出たら欠陥分析で原因を探す")
                case .mapRebuild:
                    // ui-redesign §3.17：3 行を「タップ：情報」「長押し：移動」「建設：装置を置く」に
                    guideRow("hand.tap.fill", "タップ：情報")
                    guideRow("arrow.up.and.down.and.arrow.left.and.right", "長押し：移動")
                    guideRow("hammer.fill", "建設：装置を置く")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: onClose) {
                Text(kind == .intro ? "始める" : "見て回る")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
        }
        .padding(22)
        .background(RoundedRectangle(cornerRadius: 20).fill(Color(.secondarySystemBackground)))
        .padding(16)
        .presentationDetents([.medium])
        .interactiveDismissDisabled()
    }

    private func guideRow(_ systemImage: String, _ text: String) -> some View {
        Label {
            Text(text)
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: systemImage)
                .foregroundStyle(.blue)
                .frame(width: 24)
        }
    }
}

// MARK: - 装置イラスト

/// 見下ろし視点の装置イラスト。内部は 100×100 座標系で描き、正方形にスケーリングする。
struct EquipmentIllustration: View {
    let model: EquipmentModel

    var body: some View {
        Canvas { context, size in
            let side = min(size.width, size.height)
            context.translateBy(x: (size.width - side) / 2, y: (size.height - side) / 2)
            context.scaleBy(x: side / 100, y: side / 100)
            EquipmentPainter(context: context, accent: model.process.accent)
                .draw(modelId: model.id, process: model.process)
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityLabel(Text(model.name))
    }
}

/// 装置グリフの描画（100×100 座標系）。EquipmentIllustration と FloorGridView の Canvas が共用する
struct EquipmentPainter {
    let context: GraphicsContext
    let accent: Color

    static let housingColor = Color(white: 0.9)
    static let waferColor = Color(red: 0.72, green: 0.76, blue: 0.86)
    static let waterColor = Color(red: 0.2, green: 0.55, blue: 1.0)
    static let laserColor = Color.red

    // MARK: 基本部品

    private func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect {
        CGRect(x: x, y: y, width: w, height: h)
    }

    private func housing(_ r: CGRect, radius: CGFloat = 6) {
        let path = Path(roundedRect: r, cornerRadius: radius)
        context.fill(path, with: .color(Self.housingColor))
        context.fill(path, with: .color(accent.opacity(0.15)))
        context.stroke(path, with: .color(accent.opacity(0.7)), lineWidth: 1.5)
    }

    private func panel(_ r: CGRect, color: Color, radius: CGFloat = 2) {
        let path = Path(roundedRect: r, cornerRadius: radius)
        context.fill(path, with: .color(color))
        context.stroke(path, with: .color(Color.black.opacity(0.25)), lineWidth: 0.8)
    }

    private func circle(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat, fill: Color? = nil, stroke: Color? = nil, lineWidth: CGFloat = 1.5) {
        let path = Path(ellipseIn: rect(x - r, y - r, r * 2, r * 2))
        if let fill {
            context.fill(path, with: .color(fill))
        }
        if let stroke {
            context.stroke(path, with: .color(stroke), lineWidth: lineWidth)
        }
    }

    private func line(_ x1: CGFloat, _ y1: CGFloat, _ x2: CGFloat, _ y2: CGFloat, color: Color, width: CGFloat = 1.5, dash: [CGFloat] = []) {
        var path = Path()
        path.move(to: CGPoint(x: x1, y: y1))
        path.addLine(to: CGPoint(x: x2, y: y2))
        context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: width, lineCap: .round, dash: dash))
    }

    private func wafer(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat) {
        circle(x, y, r, fill: Self.waferColor, stroke: Color.gray, lineWidth: 1)
        circle(x - r * 0.3, y - r * 0.3, r * 0.3, fill: Color.white.opacity(0.5))
    }

    private func glow(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat, strength: Double) {
        let path = Path(ellipseIn: rect(x - r, y - r, r * 2, r * 2))
        let gradient = Gradient(colors: [Color.purple.opacity(strength), Color.blue.opacity(strength * 0.5), Color.blue.opacity(0)])
        context.fill(path, with: .radialGradient(gradient, center: CGPoint(x: x, y: y), startRadius: 0, endRadius: r))
    }

    private func concentric(_ x: CGFloat, _ y: CGFloat, radii: [CGFloat], color: Color, lineWidth: CGFloat = 1.2) {
        for r in radii {
            circle(x, y, r, stroke: color, lineWidth: lineWidth)
        }
    }

    // MARK: 振り分け

    func draw(modelId: String, process: ProcessType) {
        switch modelId {
        case "L1": drawL1()
        case "L2": drawL2()
        case "L3": drawL3()
        case "L4": drawL4()
        case "D1": drawD1()
        case "D2": drawD2()
        case "D3": drawD3()
        case "E1": drawE1()
        case "E2": drawE2()
        case "E3": drawE3()
        case "I1": drawI1()
        case "I2": drawI2()
        case "C1": drawC1()
        case "C2": drawC2()
        case "Q1": drawQ1()
        case "Q2": drawQ2()
        case "Q3": drawQ3()
        case "P1": drawP1()
        case "P2": drawP2()
        case "P3": drawP3()
        default: drawDefault()
        }
    }

    private func drawDefault() {
        housing(rect(12, 22, 76, 56))
        circle(50, 50, 16, fill: accent.opacity(0.3), stroke: accent)
    }

    // MARK: 露光

    private func drawL1() {
        housing(rect(10, 22, 80, 56))
        concentric(50, 40, radii: [13, 8.5, 4], color: accent)
        circle(50, 40, 13, fill: accent.opacity(0.15))
        wafer(50, 64, 8)
    }

    private func drawL2() {
        housing(rect(5, 14, 90, 72))
        circle(50, 33, 14, fill: accent.opacity(0.15))
        concentric(50, 33, radii: [14, 9, 4.5], color: accent)
        // 水滴
        var drop = Path()
        drop.move(to: CGPoint(x: 50, y: 49))
        drop.addLine(to: CGPoint(x: 54, y: 56))
        drop.addLine(to: CGPoint(x: 46, y: 56))
        drop.closeSubpath()
        context.fill(drop, with: .color(Self.waterColor))
        circle(50, 57.5, 4.5, fill: Self.waterColor)
        wafer(50, 73, 9)
    }

    private func drawL3() {
        // 光源部
        housing(rect(3, 28, 28, 44), radius: 5)
        circle(17, 50, 7, fill: Color.orange.opacity(0.6), stroke: Color.orange)
        line(31, 50, 36, 50, color: accent, width: 3)
        // 本体
        housing(rect(36, 6, 60, 88), radius: 6)
        line(36, 50, 96, 50, color: accent.opacity(0.4), width: 1)
        // ミラー
        line(44, 18, 60, 36, color: accent, width: 4)
        line(60, 36, 74, 22, color: Color.purple.opacity(0.5), width: 1, dash: [2, 2])
        wafer(70, 72, 12)
    }

    private func drawL4() {
        // 光源部
        housing(rect(1, 22, 24, 56), radius: 5)
        circle(13, 40, 6, fill: Color.orange.opacity(0.6), stroke: Color.orange)
        circle(13, 60, 6, fill: Color.orange.opacity(0.6), stroke: Color.orange)
        line(25, 50, 28, 50, color: accent, width: 3)
        // 本体（分割多め）
        housing(rect(28, 1, 71, 98), radius: 6)
        line(28, 34, 99, 34, color: accent.opacity(0.4), width: 1)
        line(28, 66, 99, 66, color: accent.opacity(0.4), width: 1)
        line(63, 1, 63, 34, color: accent.opacity(0.4), width: 1)
        line(63, 66, 63, 99, color: accent.opacity(0.4), width: 1)
        // ミラー2枚
        line(34, 10, 50, 26, color: accent, width: 4)
        line(70, 26, 88, 8, color: accent, width: 4)
        line(50, 26, 70, 26, color: Color.purple.opacity(0.5), width: 1, dash: [2, 2])
        concentric(63, 50, radii: [10, 5], color: accent)
        wafer(80, 82, 11)
    }

    // MARK: 成膜

    private func drawD1() {
        housing(rect(6, 28, 88, 44))
        circle(30, 50, 15, fill: accent.opacity(0.2), stroke: accent)
        circle(70, 50, 15, fill: accent.opacity(0.2), stroke: accent)
        wafer(30, 50, 8)
        wafer(70, 50, 8)
    }

    private func drawD2() {
        let chambers: [CGPoint] = [
            CGPoint(x: 27, y: 27), CGPoint(x: 73, y: 27),
            CGPoint(x: 27, y: 73), CGPoint(x: 73, y: 73),
        ]
        for c in chambers {
            line(50, 50, c.x, c.y, color: accent.opacity(0.6), width: 5)
        }
        for c in chambers {
            circle(c.x, c.y, 14, fill: Self.housingColor, stroke: accent)
            circle(c.x, c.y, 14, fill: accent.opacity(0.2))
            wafer(c.x, c.y, 6)
        }
        circle(50, 50, 12, fill: Self.housingColor, stroke: accent, lineWidth: 2)
        line(50, 50, 58, 42, color: accent, width: 2.5)
    }

    private func drawD3() {
        housing(rect(26, 4, 48, 92))
        circle(50, 22, 11, fill: accent.opacity(0.25), stroke: accent)
        wafer(50, 22, 5)
        var y: CGFloat = 42
        while y <= 88 {
            line(33, y, 67, y, color: accent.opacity(0.8), width: 1.5)
            y += 6
        }
    }

    // MARK: エッチング

    private func drawE1() {
        housing(rect(14, 64, 72, 26), radius: 6)
        glow(50, 42, 36, strength: 0.55)
        circle(50, 42, 22, fill: Self.housingColor, stroke: accent, lineWidth: 2)
        circle(50, 42, 22, fill: accent.opacity(0.15))
        wafer(50, 42, 12)
    }

    private func drawE2() {
        housing(rect(5, 66, 90, 24), radius: 6)
        glow(28, 42, 26, strength: 0.55)
        glow(72, 42, 26, strength: 0.55)
        for x in [CGFloat(28), CGFloat(72)] {
            circle(x, 42, 17, fill: Self.housingColor, stroke: accent, lineWidth: 2)
            circle(x, 42, 17, fill: accent.opacity(0.15))
            wafer(x, 42, 9)
        }
    }

    private func drawE3() {
        housing(rect(14, 70, 72, 22), radius: 6)
        glow(50, 42, 36, strength: 0.25)
        circle(50, 42, 27, fill: Self.housingColor, stroke: accent, lineWidth: 2)
        concentric(50, 42, radii: [22, 18, 14, 10, 6], color: accent.opacity(0.75), lineWidth: 1)
        circle(50, 42, 2.5, fill: accent)
    }

    // MARK: イオン注入

    private func drawI1() {
        housing(rect(4, 34, 18, 32), radius: 4)
        housing(rect(22, 43, 54, 14), radius: 3)
        line(14, 50, 76, 50, color: accent, width: 1.5, dash: [4, 3])
        circle(13, 50, 4, fill: accent)
        wafer(86, 50, 11)
    }

    private func drawI2() {
        housing(rect(2, 28, 22, 44), radius: 5)
        housing(rect(24, 36, 54, 28), radius: 4)
        line(14, 50, 78, 50, color: accent, width: 2.5, dash: [5, 3])
        line(26, 40, 78, 40, color: Self.laserColor, width: 2)
        line(26, 60, 78, 60, color: Self.laserColor, width: 2)
        circle(13, 50, 5, fill: accent)
        wafer(87, 50, 12)
        circle(87, 50, 3, fill: Self.laserColor.opacity(0.8))
    }

    // MARK: CMP

    private func drawC1() {
        housing(rect(4, 4, 92, 92), radius: 10)
        circle(46, 54, 34, fill: accent.opacity(0.3), stroke: accent, lineWidth: 2)
        circle(46, 54, 4, fill: accent.opacity(0.6))
        line(92, 8, 62, 40, color: Color.gray, width: 4)
        wafer(60, 42, 11)
        circle(30, 66, 3, fill: Color.white.opacity(0.7))
    }

    private func drawC2() {
        housing(rect(3, 8, 94, 84), radius: 10)
        circle(28, 56, 22, fill: accent.opacity(0.3), stroke: accent, lineWidth: 2)
        circle(72, 56, 22, fill: accent.opacity(0.3), stroke: accent, lineWidth: 2)
        line(50, 12, 34, 48, color: Color.gray, width: 3.5)
        line(50, 12, 66, 48, color: Color.gray, width: 3.5)
        circle(50, 12, 4, fill: Color.gray)
        wafer(34, 48, 8)
        wafer(66, 48, 8)
    }

    // MARK: 検査

    private func drawQ1() {
        housing(rect(8, 10, 84, 80))
        wafer(50, 64, 18)
        panel(rect(43, 14, 14, 34), color: Self.housingColor, radius: 3)
        circle(50, 46, 7, fill: accent.opacity(0.6), stroke: accent)
        circle(50, 46, 3, fill: Color.white.opacity(0.8))
    }

    private func drawQ2() {
        housing(rect(20, 62, 60, 34), radius: 6)
        wafer(50, 79, 13)
        panel(rect(41, 2, 18, 62), color: Self.housingColor, radius: 4)
        concentric(50, 16, radii: [7, 4], color: accent)
        concentric(50, 38, radii: [6, 3], color: accent)
        line(50, 44, 50, 70, color: Color.cyan, width: 1.5, dash: [2, 2])
    }

    private func drawQ3() {
        panel(rect(6, 6, 66, 50), color: Color(white: 0.15), radius: 4)
        var graph = Path()
        graph.addLines([
            CGPoint(x: 12, y: 46), CGPoint(x: 22, y: 38), CGPoint(x: 32, y: 42),
            CGPoint(x: 42, y: 26), CGPoint(x: 52, y: 30), CGPoint(x: 64, y: 14),
        ])
        context.stroke(graph, with: .color(Color.green), lineWidth: 1.5)
        for p in [CGPoint(x: 18, y: 18), CGPoint(x: 30, y: 24), CGPoint(x: 56, y: 44), CGPoint(x: 46, y: 14)] {
            circle(p.x, p.y, 2, fill: Color.orange)
        }
        housing(rect(56, 60, 40, 36), radius: 6)
        wafer(76, 78, 13)
        circle(71, 74, 1.8, fill: Color.red)
        circle(81, 82, 1.8, fill: Color.red)
        line(40, 56, 40, 66, color: Color.gray, width: 3)
    }

    // MARK: ダイシング/パッケージング

    private func drawP1() {
        wafer(44, 56, 36)
        var clipped = context
        clipped.clip(to: Path(ellipseIn: rect(8, 20, 72, 72)))
        var grid = Path()
        var v: CGFloat = 14
        while v <= 80 {
            grid.move(to: CGPoint(x: v, y: 20))
            grid.addLine(to: CGPoint(x: v, y: 92))
            v += 10
        }
        var h: CGFloat = 26
        while h <= 92 {
            grid.move(to: CGPoint(x: 8, y: h))
            grid.addLine(to: CGPoint(x: 80, y: h))
            h += 10
        }
        clipped.stroke(grid, with: .color(accent), lineWidth: 1)
        circle(84, 16, 12, fill: Self.housingColor, stroke: Color.gray, lineWidth: 2)
        circle(84, 16, 3, fill: Color.gray)
        line(84, 4, 84, 28, color: Color.gray.opacity(0.6), width: 1)
    }

    private func drawP2() {
        wafer(42, 58, 34)
        for y in [CGFloat(42), CGFloat(58), CGFloat(74)] {
            line(12, y, 72, y, color: Self.laserColor, width: 1.8, dash: [1.5, 3])
        }
        // 裏返しチップ
        panel(rect(74, 6, 20, 20), color: accent.opacity(0.7), radius: 2)
        for p in [CGPoint(x: 79, y: 11), CGPoint(x: 89, y: 11), CGPoint(x: 79, y: 21), CGPoint(x: 89, y: 21)] {
            circle(p.x, p.y, 1.6, fill: Color.yellow)
        }
        var arrow = Path()
        arrow.addArc(center: CGPoint(x: 84, y: 34), radius: 8, startAngle: .degrees(200), endAngle: .degrees(340), clockwise: true)
        context.stroke(arrow, with: .color(accent), lineWidth: 1.5)
    }

    private func drawP3() {
        panel(rect(4, 12, 92, 76), color: Color(red: 0.55, green: 0.75, blue: 0.55), radius: 4)
        panel(rect(12, 22, 76, 56), color: Self.housingColor, radius: 2)
        panel(rect(34, 30, 32, 40), color: accent.opacity(0.85), radius: 2)
        let hbm: [CGRect] = [
            rect(17, 30, 13, 18), rect(17, 52, 13, 18),
            rect(70, 30, 13, 18), rect(70, 52, 13, 18),
        ]
        for r in hbm {
            panel(r, color: Color.gray.opacity(0.7), radius: 1.5)
        }
    }
}

// MARK: - 工程の色・アイコン

extension ProcessType {
    var accent: Color {
        switch self {
        case .lithography: return .orange
        case .deposition: return .teal
        case .etching: return .purple
        case .implant: return .green
        case .cmp: return .blue
        case .inspection: return .indigo
        case .packaging: return .brown
        }
    }

    var symbolName: String {
        switch self {
        case .lithography: return "sun.max.fill"
        case .deposition: return "square.stack.3d.up.fill"
        case .etching: return "scissors"
        case .implant: return "bolt.fill"
        case .cmp: return "arrow.triangle.2.circlepath"
        case .inspection: return "magnifyingglass"
        case .packaging: return "shippingbox.fill"
        }
    }
}

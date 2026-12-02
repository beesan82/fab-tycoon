import SwiftUI

// MARK: - ProblemsCard（ドック「問題」）
// 設計書 design/ui-redesign-2026-12-02.md §3.7。MapCardContainer に入れた下部カード。
// 行全体を 1 つのボタン（高さ 52pt）にし、左に重大度の色帯、種別アイコン、短いラベル＋数値、右に動作のアイコンを置く。
// 行の内訳は ContentView.problemSummary(store:) と同じ数え方（詰まり＋ライン停止＋layoutProblems＋歩留まり異常＋ストッカー満杯）。
// カメラ移動・カードの差し替え・詰まり解消の実行と結果のバナーは呼び出し側。アドバイザーの行は出さない。

struct ProblemsCard: View {
    @EnvironmentObject private var store: GameStore

    let onClose: () -> Void
    let onFocusTool: (UUID) -> Void
    let onFocusPoint: (GridPoint) -> Void
    let onOpenBuild: (ProcessType?) -> Void
    let onOpenSubsidy: () -> Void
    let onOpenDefect: () -> Void
    let onResolveDeadlock: () -> Void

    /// これより多いと行の部分だけスクロールにする（ドックの上に収めるため）
    private static let maxRowsWithoutScroll = 4
    private static let rowHeight: CGFloat = 52
    private static let rowSpacing: CGFloat = 6

    /// 行のラベル部分（アイコン列か文字列）
    private enum RowLabel {
        case text(String)
        /// 「停止」＋止まった工程のアイコン列
        case stopped([ProcessType])
        /// 機種 ID ＋ 入口／出口のアイコン
        case unconnected(modelId: String, input: Bool)
    }

    /// 1 行分の表示内容。action が nil なら行タップは無効
    private struct ProblemRow: Identifiable {
        let id: String
        let systemImage: String
        let label: RowLabel
        var value: String? = nil
        let critical: Bool
        var action: (() -> Void)? = nil
        /// 右端に置く別のボタン（詰まりの「解消」、ライン停止の緊急補助金）
        var trailing: Trailing? = nil
    }

    private enum Trailing {
        case resolve(() -> Void)
        case emergencySubsidy(() -> Void)
    }

    var body: some View {
        let rows = problemRows()
        MapCardContainer(onClose: onClose) {
            if rows.isEmpty {
                Image(systemName: "checkmark.circle.fill")
                    .font(.largeTitle)
                    .foregroundStyle(.green)
                    .frame(maxWidth: .infinity, minHeight: Self.rowHeight)
                    .accessibilityLabel(Text("問題なし"))
            } else if rows.count > Self.maxRowsWithoutScroll {
                ScrollView {
                    rowList(rows)
                }
                .frame(height: CGFloat(Self.maxRowsWithoutScroll) * (Self.rowHeight + Self.rowSpacing))
            } else {
                rowList(rows)
            }
        }
    }

    // MARK: 行

    private func rowList(_ rows: [ProblemRow]) -> some View {
        VStack(spacing: Self.rowSpacing) {
            ForEach(rows) { row in
                rowView(row)
            }
        }
    }

    private func rowView(_ row: ProblemRow) -> some View {
        let color: Color = row.critical ? .red : .orange
        return HStack(spacing: 8) {
            Button {
                row.action?()
            } label: {
                HStack(spacing: 10) {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(color)
                        .frame(width: 5)
                    Image(systemName: row.systemImage)
                        .font(.title3)
                        .foregroundStyle(color)
                        .frame(width: 28)
                    labelView(row.label)
                    if let value = row.value {
                        Text(value)
                            .font(.subheadline.bold().monospacedDigit())
                            .foregroundStyle(row.critical ? Color.red : Color.primary)
                    }
                    Spacer(minLength: 4)
                    if row.action != nil {
                        Image(systemName: "chevron.right")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: Self.rowHeight, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(row.action == nil)
            .accessibilityElement(children: .combine)

            switch row.trailing {
            case .resolve(let action)?:
                Button(action: action) {
                    Text("解消")
                        .font(.headline)
                        .frame(minWidth: 64, minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
            case .emergencySubsidy(let action)?:
                IconButton44(systemImage: "cross.case.fill", label: "補助金", tint: .red, action: action)
            case nil:
                EmptyView()
            }
        }
        .padding(.trailing, 4)
        .background(RoundedRectangle(cornerRadius: 10).fill(color.opacity(0.08)))
    }

    @ViewBuilder
    private func labelView(_ label: RowLabel) -> some View {
        switch label {
        case .text(let text):
            Text(text)
                .font(.subheadline.bold())
                .lineLimit(1)
        case .stopped(let processes):
            HStack(spacing: 6) {
                Text("停止")
                    .font(.subheadline.bold())
                ForEach(processes, id: \.self) { process in
                    Image(systemName: process.symbolName)
                        .font(.subheadline)
                        .foregroundStyle(process.accent)
                        .accessibilityLabel(Text(process.displayName))
                }
            }
            .lineLimit(1)
        case .unconnected(let modelId, let input):
            HStack(spacing: 4) {
                Text(modelId)
                    .font(.subheadline.bold().monospacedDigit())
                Image(systemName: input ? "arrow.down.to.line" : "arrow.up.to.line")
                    .font(.subheadline)
                    .accessibilityLabel(Text(input ? "入口" : "出口"))
            }
        }
    }

    // MARK: 行の組み立て（ContentView.problemSummary と同じ条件）

    private func problemRows() -> [ProblemRow] {
        let state = store.state
        let derived = store.derived
        var rows: [ProblemRow] = []

        // 1. 詰まり（赤）。実行は右端の「解消」だけ。行タップは無効
        if store.simDeadlocked {
            rows.append(ProblemRow(id: "deadlock",
                                   systemImage: "exclamationmark.octagon.fill",
                                   label: .text("詰まり"),
                                   critical: true,
                                   trailing: .resolve(onResolveDeadlock)))
        }

        // 2. ライン停止（赤）：稼働台数 0 の工程。行タップで建設（先頭の工程で絞り込み）、緊急補助金が出る時は右に入口
        if derived.lineWPH <= 0 && !state.fab.placed.isEmpty {
            let stopped = ProcessType.allCases.filter { derived.units($0) == 0 }
            var row = ProblemRow(id: "lineStopped",
                                 systemImage: "stop.circle.fill",
                                 label: .stopped(stopped),
                                 critical: true,
                                 action: { onOpenBuild(stopped.first) })
            if Engine.emergencyGrantYen(state: state) != nil {
                row.trailing = .emergencySubsidy(onOpenSubsidy)
            }
            rows.append(row)
        }

        // 3. レイアウトの問題（橙）。LayoutProblem.message は出さない（§1.3-6）
        for (index, problem) in store.layoutProblems.enumerated() {
            switch problem {
            case .lineBreak(let from, let to):
                var row = ProblemRow(id: "layout-\(index)",
                                     systemImage: "point.topleft.down.to.point.bottomright.curvepath",
                                     label: .text("\(from?.shortName ?? "IN")→\(to?.shortName ?? "OUT")"),
                                     critical: false)
                if let point = lineBreakPoint(from: from, to: to) {
                    row.action = { onFocusPoint(point) }
                }
                rows.append(row)
            case .unconnectedInput(let toolId, let modelId):
                rows.append(ProblemRow(id: "layout-\(index)", systemImage: "powerplug",
                                       label: .unconnected(modelId: modelId, input: true),
                                       critical: false, action: { onFocusTool(toolId) }))
            case .unconnectedOutput(let toolId, let modelId):
                rows.append(ProblemRow(id: "layout-\(index)", systemImage: "powerplug",
                                       label: .unconnected(modelId: modelId, input: false),
                                       critical: false, action: { onFocusTool(toolId) }))
            }
        }

        // 4. 歩留まり異常（橙）。行タップで DefectCard
        if state.activeExcursion != nil {
            rows.append(ProblemRow(id: "excursion",
                                   systemImage: "waveform.path.ecg",
                                   label: .text("異常"),
                                   value: "−\(MoneyFormat.decimal(derived.excursionYieldLoss * 100, digits: 1))pt",
                                   critical: false,
                                   action: onOpenDefect))
        }

        // 5. ストッカー満杯（橙）。行タップでストッカーへカメラ
        if let stocker = state.fab.sim?.stocker, stocker.capacity > 0, stocker.lotIds.count >= stocker.capacity {
            var row = ProblemRow(id: "stockerFull",
                                 systemImage: "square.stack.3d.up.fill",
                                 label: .text("満杯"),
                                 value: "\(stocker.lotIds.count)/\(stocker.capacity)",
                                 critical: false)
            if let layout = state.fab.layout, let point = Self.centroid(layout.stockerCells()) {
                row.action = { onFocusPoint(point) }
            }
            rows.append(row)
        }

        return rows
    }

    /// ライン寸断の両端（工程の装置群、nil は投入口／出荷口）の中間点。片側しか無ければその中心
    private func lineBreakPoint(from: ProcessType?, to: ProcessType?) -> GridPoint? {
        guard let layout = store.state.fab.layout else { return nil }
        let tools = Engine.installedTools(state: store.state)
        func cells(of process: ProcessType?, port: [GridPoint]) -> [GridPoint] {
            guard let process else { return port }
            return tools
                .filter { Catalog.model(id: $0.modelId)?.process == process }
                .flatMap { layout.cells(of: $0) }
        }
        let a = Self.centroid(cells(of: from, port: layout.entryCells()))
        let b = Self.centroid(cells(of: to, port: layout.shippingCells()))
        switch (a, b) {
        case let (a?, b?):
            return GridPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
        case let (a?, nil):
            return a
        case let (nil, b?):
            return b
        default:
            return nil
        }
    }

    private static func centroid(_ cells: [GridPoint]) -> GridPoint? {
        guard !cells.isEmpty else { return nil }
        let x = Double(cells.reduce(0) { $0 + $1.x }) / Double(cells.count)
        let y = Double(cells.reduce(0) { $0 + $1.y }) / Double(cells.count)
        return GridPoint(x: Int(x.rounded(.down)), y: Int(y.rounded(.down)))
    }
}

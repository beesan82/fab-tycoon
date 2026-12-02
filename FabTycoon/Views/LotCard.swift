import SwiftUI

// MARK: - LotCard（FOUP 追跡カード）
// 設計書 design/ui-redesign-2026-12-02.md §3.13。FOUP をタップすると store.trackLot(id) で追跡が始まり、
// ContentView の自前オーバーレイで出す（高さ約 140pt）。表示は Engine.lotProgress(state:lotId:) を正とする。
// nil（出荷・消滅でロットが sim から消えた）なら「完成」を出し、3 秒後に追跡を終える。
// 時間はゲーム内時間（実 1 秒＝ゲーム 10 分）を時間換算して出す。MapCardText と mapCardBackground() は MapCard.swift。

struct LotCard: View {
    @EnvironmentObject private var store: GameStore

    /// 追跡中の FOUP が画面外にあるときの方向矢印（↑↗→↘↓↙←↖）。画面内なら nil（MapScene が通知）
    var trackedDirection: String? = nil
    /// 現工程の図鑑 id（Catalog.processGlossaryId）を渡す
    var onLearn: (String) -> Void = { _ in }

    /// 完成を出してから追跡を終えるまでの秒数
    static let completedSeconds: Double = 3

    var body: some View {
        if let lotId = store.trackedLotId {
            card(lotId: lotId)
        } else {
            EmptyView()
        }
    }

    private func card(lotId: UUID) -> some View {
        let state = store.state
        let progress = Engine.lotProgress(state: state, lotId: lotId)
        let lot = state.fab.sim?.lots.first { $0.id == lotId }
        return VStack(alignment: .leading, spacing: 8) {
            header(lot: lot, process: progress?.currentProcess)
            if let progress {
                progressRow(progress)
                metricsRow(progress)
                destinationRow(progress, lot: lot)
            } else {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.seal.fill")
                    Text("完成")
                }
                .font(.headline)
                .foregroundStyle(.green)
            }
        }
        .mapCardBackground()
        .task(id: progress == nil) {
            // 完成（ロットが消えた）なら 3 秒後に追跡を終える
            guard progress == nil else { return }
            try? await Task.sleep(for: .seconds(Self.completedSeconds))
            guard !Task.isCancelled, store.trackedLotId == lotId else { return }
            store.trackLot(nil)
        }
    }

    // MARK: 1 行目：FOUP・ノード・枚数・方向・図鑑・追跡終了

    private func header(lot: Lot?, process: ProcessType?) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "shippingbox.fill")
                .foregroundStyle(.yellow)
            if let lot {
                Text(Catalog.node(id: lot.nodeId)?.displayName ?? lot.nodeId)
                    .font(.caption.bold())
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(Color.accentColor.opacity(0.15)))
                Text("\(lot.wafers)枚")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            // 画面外にいる間だけ、FOUP のいる方向を出す
            if let trackedDirection {
                Text(trackedDirection)
                    .font(.title3.bold())
                    .foregroundStyle(.yellow)
                    .padding(.horizontal, 6)
                    .background(Capsule().fill(Color.yellow.opacity(0.15)))
            }
            if let process {
                IconButton44(systemImage: "book", label: process.displayName, tint: .secondary) {
                    onLearn(Catalog.processGlossaryId(process))
                }
            }
            Button {
                store.trackLot(nil)
            } label: {
                Image(systemName: "xmark")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("追跡終了"))
        }
        .frame(height: 44)
    }

    // MARK: 2 行目：現工程（アイコン＋短名＋パス）・進捗バー・ステップ

    private func progressRow(_ progress: LotProgress) -> some View {
        let total = max(progress.totalSteps, 1)
        let done = min(max(progress.stepIndex, 0), total)
        return HStack(spacing: 8) {
            if let process = progress.currentProcess {
                HStack(spacing: 4) {
                    Image(systemName: process.symbolName)
                    Text(process.shortName)
                    if progress.totalPasses > 0 {
                        Text("\(progress.passNumber)/\(progress.totalPasses)")
                            .monospacedDigit()
                    }
                }
                .font(.subheadline.bold())
                .foregroundStyle(process.accent)
                .lineLimit(1)
                .fixedSize()
            }
            ProgressView(value: Double(done), total: Double(total))
                .tint(.yellow)
            Text("\(min(progress.stepIndex + 1, progress.totalSteps))/\(progress.totalSteps)")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .fixedSize()
        }
    }

    // MARK: 3 行目：経過・うち待ち・予想良品率（赤帯なら推定不良率）

    private func metricsRow(_ progress: LotProgress) -> some View {
        HStack(spacing: 14) {
            MetricCell(systemImage: "clock", value: MapCardText.hoursText(progress.elapsedGameMin), label: "経過")
            MetricCell(systemImage: "hourglass", value: MapCardText.hoursText(progress.waitedGameMin), label: "待ち")
            MetricCell(systemImage: "checkmark.seal.fill",
                       value: MoneyFormat.percent(progress.expectedGoodFraction, digits: 0), label: "良品率")
            if let defectRate = progress.lastInspectionDefectRate, progress.qualityBand == .red {
                MetricCell(systemImage: "exclamationmark.triangle.fill",
                           value: MoneyFormat.percent(defectRate, digits: 0), label: "不良率",
                           tint: .red, valueColor: .red)
            }
            Spacer(minLength: 0)
        }
    }

    // MARK: 4 行目：行き先（処理中は gearshape.2）

    /// ポートで処理中ならその装置、それ以外は行き先の装置（無ければロットの destination）
    private func destinationRow(_ progress: LotProgress, lot: Lot?) -> some View {
        let state = store.state
        let processing = progress.currentToolId.map {
            Self.isProcessing(state: state, toolId: $0, lotId: progress.lotId)
        } ?? false
        let text: String
        if processing, let toolId = progress.currentToolId {
            text = MapCardText.toolName(state: state, toolId: toolId)
        } else if let toolId = progress.destinationToolId ?? progress.currentToolId {
            text = MapCardText.toolName(state: state, toolId: toolId)
        } else if let lot {
            text = MapCardText.destinationText(state: state, lot: lot)
        } else {
            text = "—"
        }
        return HStack(spacing: 6) {
            Image(systemName: processing ? "gearshape.2" : "arrow.turn.up.right")
                .foregroundStyle(.secondary)
            Text(text)
                .monospacedDigit()
                .lineLimit(1)
        }
        .font(.subheadline)
    }

    private static func isProcessing(state: GameState, toolId: UUID, lotId: UUID) -> Bool {
        guard let tool = state.fab.sim?.tools.first(where: { $0.id == toolId }) else { return false }
        return tool.ports.contains { $0.lotId == lotId && $0.state == .processing }
    }
}

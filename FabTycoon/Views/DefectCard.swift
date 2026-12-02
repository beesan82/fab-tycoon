import SwiftUI

// MARK: - 欠陥分析カード（下部カード、高さは画面の 56% まで。マップは上半分に見えたまま）
// 設計書 design/ui-redesign-2026-12-02.md §3.6(e)。旧 DefectAnalysisSheet（FacilitySheets.swift）のロジックを移した。
// 入口：クイックチップ（異常）、ProblemsCard の異常行（U3）、検査装置の ToolCard の waveform.path.ecg。
// 症状・ヒント・原因・対策・学習ノートは Models の文をそのまま出す。検査グレードの説明文は削除し、右上の Q バッジだけにした。

struct DefectCard: View {
    @EnvironmentObject private var store: GameStore

    var onClose: () -> Void

    @State private var selectedProcess: ProcessType?
    /// 解決直後に表示する異常（解決すると activeExcursion が消えるので保持しておく）
    @State private var resolvedSpec: ExcursionSpec?
    /// 外した工程（候補チップを赤く振る）
    @State private var wrongProcess: ProcessType?
    @State private var shakeCount: CGFloat = 0
    @State private var insufficientCash = false

    static let maxHeightFraction: CGFloat = 0.56

    var body: some View {
        MapCardContainer(onClose: onClose) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let resolvedSpec {
                        resolvedView(resolvedSpec)
                    } else if let excursion = store.state.activeExcursion,
                              let spec = Catalog.excursion(id: excursion.specId) {
                        overview(excursion: excursion, spec: spec)
                        hints(excursion: excursion, spec: spec)
                        candidates
                        countermeasure(spec: spec)
                    } else {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.largeTitle)
                            .foregroundStyle(.green)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .accessibilityLabel(Text("異常なし"))
                    }
                }
            }
        }
        .containerRelativeFrame(.vertical, alignment: .bottom) { length, _ in
            length * Self.maxHeightFraction
        }
    }

    // MARK: 解決

    private func resolvedView(_ spec: ExcursionSpec) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Image(systemName: "checkmark.seal.fill")
                .font(.title2)
                .foregroundStyle(.green)
            Label {
                Text(spec.causeName)
                    .font(.subheadline.bold())
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "scope")
                    .foregroundStyle(.red)
            }
            .accessibilityLabel(Text("原因 \(spec.causeName)"))
            Label {
                Text(spec.countermeasureTitle)
                    .font(.subheadline.bold())
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "wrench.and.screwdriver.fill")
                    .foregroundStyle(.green)
            }
            Text(spec.learningNote)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: 1 行目：症状・影響・外した回数・Q バッジ

    private func overview(excursion: ActiveExcursion, spec: ExcursionSpec) -> some View {
        let loss = "−\(MoneyFormat.decimal(store.derived.excursionYieldLoss * 100, digits: 1))pt"
        let grade = Engine.bestInspectionGrade(state: store.state)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: "waveform.path.ecg")
                    .foregroundStyle(.orange)
                Text(loss)
                    .font(.headline.monospacedDigit())
                    .foregroundStyle(.red)
                    .accessibilityLabel(Text("影響 \(loss)"))
                if excursion.wrongGuesses > 0 {
                    HStack(spacing: 2) {
                        Image(systemName: "xmark")
                        Text("\(excursion.wrongGuesses)")
                            .monospacedDigit()
                    }
                    .font(.subheadline.bold())
                    .foregroundStyle(.secondary)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text("外した回数 \(excursion.wrongGuesses)"))
                }
                Spacer(minLength: 0)
                if grade > 0 {
                    Text("Q\(grade)")
                        .font(.caption.bold())
                        .foregroundStyle(.indigo)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(Color.indigo.opacity(0.15)))
                }
            }
            Text(spec.symptom)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: ヒント

    @ViewBuilder
    private func hints(excursion: ActiveExcursion, spec: ExcursionSpec) -> some View {
        let all = [spec.stage1Hint, spec.stage2Hint, spec.stage3Hint]
        let revealed = min(max(excursion.hintsRevealed, 0), all.count)
        let hintCost = Engine.excursionHintCostYen(state: store.state)
        VStack(alignment: .leading, spacing: 6) {
            ForEach(0..<revealed, id: \.self) { index in
                Label(all[index], systemImage: "\(index + 1).circle.fill")
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
            }
            // ヒント 3 段目かつ Q3 稼働時は、原因装置を scope＋装置名だけで名指しする
            if excursion.hintsRevealed >= 3, Engine.bestInspectionGrade(state: store.state) == 3,
               let causeToolId = excursion.causeToolId,
               Engine.installedTools(state: store.state).contains(where: { $0.id == causeToolId }) {
                let name = MapCardText.toolName(state: store.state, toolId: causeToolId)
                Label(name, systemImage: "scope")
                    .font(.subheadline.bold())
                    .foregroundStyle(.red)
                    .accessibilityLabel(Text("原因装置 \(name)"))
            }
            if excursion.hintsRevealed < 3 {
                Button {
                    store.revealExcursionHint()
                } label: {
                    Text("分析 \(MoneyFormat.yen(hintCost))")
                        .font(.subheadline.bold().monospacedDigit())
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.bordered)
                .disabled(store.state.cashYen < hintCost)
            }
        }
    }

    // MARK: 候補

    private var candidates: some View {
        let list = Engine.excursionCandidates(state: store.state)
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(list) { process in
                    candidateChip(process)
                }
            }
        }
        .onChange(of: list) { _, newList in
            // ヒントで候補から外れた工程の選択は外す
            if let selected = selectedProcess, !newList.contains(selected) { selectedProcess = nil }
        }
    }

    private func candidateChip(_ process: ProcessType) -> some View {
        let isSelected = selectedProcess == process
        let isWrong = wrongProcess == process
        let color: Color = isWrong ? .red : process.accent
        return Button {
            selectedProcess = process
            insufficientCash = false
        } label: {
            HStack(spacing: 6) {
                Image(systemName: process.symbolName)
                Text(process.shortName)
                    .lineLimit(1)
            }
            .font(.subheadline.bold())
            .padding(.horizontal, 12)
            .frame(minHeight: 44)
            .foregroundStyle(isSelected ? Color.white : color)
            .background(Capsule().fill(isSelected ? color : color.opacity(0.15)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .modifier(ShakeEffect(animatableData: isWrong ? shakeCount : 0))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    // MARK: 対策

    private func countermeasure(spec: ExcursionSpec) -> some View {
        let candidates = Engine.excursionCandidates(state: store.state)
        let cost = Engine.excursionCountermeasureCostYen(state: store.state)
        return VStack(alignment: .leading, spacing: 4) {
            if let wrongProcess {
                Label {
                    Text("解消せず")
                } icon: {
                    Image(systemName: wrongProcess.symbolName)
                }
                .font(.subheadline.bold())
                .foregroundStyle(.red)
            } else if insufficientCash {
                Text("資金不足")
                    .font(.subheadline.bold())
                    .foregroundStyle(.red)
            }
            Button {
                guard let selected = selectedProcess else { return }
                switch store.applyExcursionCountermeasure(selected) {
                case .resolved:
                    wrongProcess = nil
                    insufficientCash = false
                    resolvedSpec = spec
                case .wrongProcess:
                    insufficientCash = false
                    wrongProcess = selected
                    selectedProcess = nil
                    withAnimation(.linear(duration: 0.4)) { shakeCount += 1 }
                    UINotificationFeedbackGenerator().notificationOccurred(.error)
                case .insufficientCash:
                    insufficientCash = true
                case .noActiveExcursion:
                    break
                }
            } label: {
                Text("対策 \(MoneyFormat.yen(cost))")
                    .font(.headline.monospacedDigit())
                    .frame(maxWidth: .infinity, minHeight: 50)
            }
            .buttonStyle(.borderedProminent)
            // ヒントで候補から外れた工程の選択は無効扱いにする
            .disabled(selectedProcess.map { !candidates.contains($0) } ?? true || store.state.cashYen < cost)
            Text("外すと費用だけ失う")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

/// 横に振る（外れた候補チップ）
private struct ShakeEffect: GeometryEffect {
    var animatableData: CGFloat

    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: 8 * sin(animatableData * .pi * 4), y: 0))
    }
}

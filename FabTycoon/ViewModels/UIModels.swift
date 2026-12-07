import Foundation
import SwiftUI

// MARK: - UI の実行時モデル（design/ui-redesign-2026-12-02.md §5.1）
// どれもセーブには入れない。Models の型は読むだけ。

/// 下部カード。同時に 1 枚
enum MapCard: Equatable {
    case build, problems, manage, goal
    case entry, nodeSwitch(nodeId: String), shipping
    case research(focusId: String?), subsidy, defect
    case rail(GridPoint), stocker
}

/// マップの操作状態。配置中・レールモード中・つなぐの下書き中はクイックチップを隠す。
/// connecting：つなぐドラッグ（trackDRAG S1）で離した後の下書き。ドックの位置に下書きのバーを出す
enum MapMode {
    case normal, placing, rail, connecting
}

/// クイックチップ（§3.3 の 7 種）。並びが優先順
enum QuickAction: Equatable {
    case emergencySubsidy(Double), deadlock, excursion(lossPt: Double)
    case sell(valueYen: Double, nearFull: Bool), subsidy(Double)
    case research(completed: Bool), buyBottleneck(ProcessType, modelId: String, priceYen: Double)
}

/// 目標ストリップの表示内容（§3.2）
enum GoalDisplay: Equatable {
    case mission(step: Int)                         // 0...4
    case milestone(id: String, title: String, progress: Double)
    case allDone
}

/// 上部のバナー（§3.14 の 7 種）
enum Banner: Equatable {
    case fieldNote(id: String), marketStart(specId: String), marketEnd(specId: String)
    case milestone(id: String), researchDone(id: String)
    case placement(PlacementFeedback), info(String, isError: Bool)
}

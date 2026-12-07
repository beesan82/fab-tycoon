import Foundation

// MARK: - ライン作りの計画（design/line-build-redesign-2026-12-05.md §4.1・§4.2・§6 U1／U5）
// Foundation だけで書く（SwiftUI を import しない）。Models の公開 API（FloorLayout・RailGraph・LayoutAnalysis・
// RouteStepOrder・Engine・Catalog）だけを使い、HeadlessCheck からも同じ関数を呼んで検証できるようにする。
// ここは計画とプレビューのためだけの純関数で、state もお金も動かさない（課金は GameStore.buildAndConnect だけ）。

enum LinePlanner {
    /// 自動レールの探索範囲：ゴーストのフットプリントの外接矩形から何セル外まで見るか（§4.1）
    static let searchRadius = 12
    /// 自動レールで新しく敷くセルの上限（§4.1）
    static let maxNewCells = 24
    /// 1 回の計画で LayoutAnalysis にかける経路候補の上限（探索の重さを抑える）
    static let maxValidations = 8
    /// 置き場の候補探索で、つながる空きが無い時に迂回レールを試す位置の数の上限（U5）
    static let maxDetourCandidates = 12

    /// 自動レールの計画結果
    enum DetourPlan: Equatable {
        /// その位置のままで入口・出口ともつながる（レールは要らない）
        case notNeeded
        /// 迂回レールの計画（始点の分岐への変換セルを含む。課金されるのは新設セルだけ）
        case planned([RailCell])
        /// 範囲内で見つからない（ゴーストは「未接続」表示へ回す）
        case notFound

        var rails: [RailCell] {
            if case .planned(let cells) = self { return cells }
            return []
        }
    }

    /// 置き場の候補（U5）
    struct PlacementSuggestion: Equatable {
        var origin: GridPoint
        var rotation: Int
        /// つながる空きが無く、迂回レールを付けて初めてつながる位置
        var needsDetour: Bool
    }

    // MARK: なぞり → レールセル（MapScene から移設。手動レールと自動レールで共通）

    /// なぞったセル列から敷くセルを決める。向きは移動方向、方向が変わるセルは角。
    /// 既存レールを壊さないよう、始点が既存レールで直交方向へ出るなら分岐、終点が既存レールなら合流として触らない、
    /// 途中で既存レールを直交に横切るなら交差にする。同じセルを複数回なぞったら最後のものを使う。
    /// 既存セルの向き（direction）は決して変えない：結果に含めるのは分岐・交差への kind 変換だけで、
    /// それ以外（同軸の逆向き・通過・折れ曲がり）は触らない（無言・無償・取り消し不能の向き上書きを防ぐ）
    static func plannedRailCells(stroke: [GridPoint], layout: FloorLayout) -> [RailCell] {
        guard stroke.count >= 2 else { return [] }
        let existing = layout.railIndex
        var result: [RailCell] = []
        var indexByPoint: [GridPoint: Int] = [:]
        let last = stroke.count - 1
        for i in stroke.indices {
            let point = stroke[i]
            let incoming: RailDirection? = i > 0 ? RailDirection.between(stroke[i - 1], point) : nil
            let outgoing: RailDirection? = i < last ? RailDirection.between(point, stroke[i + 1]) : incoming
            guard let direction = outgoing else { continue }
            var cell: RailCell
            if let old = existing[point] {
                cell = old
                let perpendicular = old.direction.isVertical != direction.isVertical
                if i == last {
                    continue
                } else if i == 0 {
                    if old.direction == direction { continue }
                    if perpendicular {
                        // 直交方向へ出るなら分岐に変えるだけ（向きは既存のまま）
                        cell.kind = .branch
                    } else {
                        // 同軸の逆方向：向きを反転させず、セル自体に触らない
                        continue
                    }
                } else if perpendicular && incoming == outgoing {
                    // 直交に横切るなら交差に変えるだけ（向きは既存のまま）
                    cell.kind = .cross
                } else {
                    // 同方向・逆方向の通過や折れ曲がり：既存の向きを上書きしないよう触らない
                    continue
                }
            } else {
                let kind: RailCellKind = (incoming != nil && incoming != direction) ? .corner : .straight
                cell = RailCell(point: point, direction: direction, kind: kind)
            }
            if let index = indexByPoint[point] {
                result[index] = cell
            } else {
                indexByPoint[point] = result.count
                result.append(cell)
            }
        }
        return result
    }

    // MARK: 手動レールの下書き（trackDRAG S2、design/connect-drag-plan-2026-12-07.md §3.1）

    /// 下書きのストローク列から敷くセルを作る。ストロークを順に plannedRailCells で変換し、
    /// 作業用のレイアウトに足していく（後のストロークは前のストロークのセルを既存レールとして扱う）。
    /// 置けないセル（railPlacementError）は blocked に入れ、cells には入れない。
    /// 1 セルだけのストロークはタップ：空きセルなら東向きの直線、既存（下書きを含む）レールなら何もしない。
    /// erased[i] はストローク i から外すセル（消しゴムが下書きの上を通った分。お金は動かない）。
    /// newCount は layout に無かったセルの数（確定で課金されるセル）。cells は同じセルを 1 回だけ持ち、
    /// 後のストロークが描き替えたセルは後の値になる
    static func draftRailCells(strokes: [[GridPoint]], layout: FloorLayout, tools: [ToolInstance],
                               erased: [Set<GridPoint>] = [])
        -> (cells: [RailCell], blocked: [GridPoint], newCount: Int) {
        let original = layout.railIndex
        var working = layout
        var cells: [RailCell] = []
        var indexByPoint: [GridPoint: Int] = [:]
        var blocked: [GridPoint] = []
        var blockedSet = Set<GridPoint>()
        for (i, stroke) in strokes.enumerated() {
            let drop = i < erased.count ? erased[i] : []
            let planned: [RailCell]
            if stroke.count == 1 {
                guard let point = stroke.first, working.railIndex[point] == nil else { continue }
                planned = [RailCell(point: point, direction: .east, kind: .straight)]
            } else {
                planned = plannedRailCells(stroke: stroke, layout: working)
            }
            for cell in planned where !drop.contains(cell.point) {
                if working.railPlacementError(at: cell.point, among: tools) != nil {
                    if blockedSet.insert(cell.point).inserted { blocked.append(cell.point) }
                    continue
                }
                working.setRail(cell, among: tools)
                if let index = indexByPoint[cell.point] {
                    cells[index] = cell
                } else {
                    indexByPoint[cell.point] = cells.count
                    cells.append(cell)
                }
            }
        }
        let newCount = cells.filter { original[$0.point] == nil }.count
        return (cells, blocked, newCount)
    }

    // MARK: 接続の判定（LayoutAnalysis をそのまま使う。§1-4）

    /// tool（位置を決めたコピー）を others と並べたとき、tool に未接続（入口・出口）が無いか
    static func isConnected(_ tool: ToolInstance, layout: FloorLayout, others: [ToolInstance],
                            nodeId: String, lithoClass: LithoClass) -> Bool {
        let problems = LayoutAnalysis.analyze(layout: layout, tools: others + [tool],
                                              nodeId: nodeId, lithoClass: lithoClass).problems
        return !problems.contains { problem in
            switch problem {
            case .unconnectedInput(let id, _), .unconnectedOutput(let id, _):
                return id == tool.id
            case .lineBreak:
                return false
            }
        }
    }

    /// ゴーストの位置での自動レールの計画。つながっていれば notNeeded、迂回が見つかれば planned、無ければ notFound。
    /// 買い足した区画（初期フロア以外の区画。フットプリントが 1 区画に収まる時）では、行き止まりを作らないよう 2 点を足す
    /// （第2段b）：
    /// - レールが 1 本も無い区画（未開区画）：1 台ごとの迂回ではなく、後続の装置も使い回せる背骨を計画する（planSpine）。
    ///   区画に付けられる工程の数（収容力）を落とす位置には計画を出さず notFound にする
    ///   （つながっている位置でも同じ。例：既存レールへの出入口を装置で塞ぐ位置）
    /// - レールのある区画：従来の判定（notNeeded／迂回）のあと、その位置に置くとルートの残りの工程が
    ///   付かなくなる場合は notFound にする（keepsCapacity）
    /// notFound は「自動レールの計画は出さない」という意味で、置くこと自体は止めない（手動レールは従来どおり使える）
    static func plan(tool: ToolInstance, layout: FloorLayout, others: [ToolInstance],
                     nodeId: String, lithoClass: LithoClass) -> DetourPlan {
        planWithSpine(tool: tool, layout: layout, others: others, nodeId: nodeId, lithoClass: lithoClass).plan
    }

    /// plan の本体（第2段c）。計画に加えて、計画が背骨の時だけ、その新設セルのうち戻り側のセルを返す
    /// （描き分け用。規則は spineReturnPoints）。背骨でない計画（迂回・notNeeded・notFound・初期フロア）では空。
    /// plan が返す値は、この関数の plan と常に同じ
    static func planWithSpine(tool: ToolInstance, layout: FloorLayout, others: [ToolInstance],
                              nodeId: String, lithoClass: LithoClass)
        -> (plan: DetourPlan, spineReturnCells: Set<GridPoint>) {
        /// 背骨でない計画（戻り側は空）
        func plain(_ plan: DetourPlan) -> (plan: DetourPlan, spineReturnCells: Set<GridPoint>) {
            (plan: plan, spineReturnCells: [])
        }
        let footprint = layout.cells(of: tool)
        guard let parcel = managedParcel(of: footprint, layout: layout) else {
            return plain(basicPlan(tool: tool, layout: layout, others: others, nodeId: nodeId, lithoClass: lithoClass))
        }
        let reach = reachSets(layout: layout)
        let process = Catalog.model(id: tool.modelId)?.process
        let frame = parcelFrame(parcel, layout: layout, others: others, rails: layout.railIndex,
                                fromEntry: reach.fromEntry, toExit: reach.toExit,
                                process: process, nodeId: nodeId, lithoClass: lithoClass)
        let ghostMask = frame.mask(of: footprint)
        let ghostItem = placementMasks(size: FloorLayout.footprintSize(modelId: tool.modelId, rotation: 0))

        if frame.railMask == 0 {
            switch planSpine(layout: layout, others: others, tool: tool, nodeId: nodeId, lithoClass: lithoClass,
                             frame: frame, ghostMask: ghostMask, ghostItem: ghostItem) {
            case .planned(let cells, let returnCells):
                return (plan: .planned(cells), spineReturnCells: returnCells)
            case .refused:
                return plain(.notFound)
            case .unavailable:
                // 背骨の候補が 1 つも作れない区画（既存レールに接していない等）は従来の計画に任せる
                return plain(basicPlan(tool: tool, layout: layout, others: others, nodeId: nodeId, lithoClass: lithoClass))
            }
        }

        let basic = basicPlan(tool: tool, layout: layout, others: others, nodeId: nodeId, lithoClass: lithoClass)
        switch basic {
        case .notFound:
            return plain(.notFound)
        case .notNeeded:
            return plain(keepsCapacity(before: frame, after: frame, ghostMask: ghostMask, ghostItem: ghostItem)
                ? .notNeeded : .notFound)
        case .planned(let cells):
            // 迂回レールを足した後のレイアウトで、残りの工程が付くかを見る
            var test = layout
            let allTools = others + [tool]
            for cell in cells {
                guard test.setRail(cell, among: allTools) else { return plain(.notFound) }
            }
            let testReach = reachSets(layout: test)
            let after = parcelFrame(parcel, layout: test, others: others, rails: test.railIndex,
                                    fromEntry: testReach.fromEntry, toExit: testReach.toExit,
                                    process: process, nodeId: nodeId, lithoClass: lithoClass)
            return plain(keepsCapacity(before: frame, after: after, ghostMask: ghostMask, ghostItem: ghostItem)
                ? basic : .notFound)
        }
    }

    /// 従来の計画（第2段）：つながっていれば notNeeded、1 台ぶんの迂回が見つかれば planned、無ければ notFound
    private static func basicPlan(tool: ToolInstance, layout: FloorLayout, others: [ToolInstance],
                                  nodeId: String, lithoClass: LithoClass) -> DetourPlan {
        if isConnected(tool, layout: layout, others: others, nodeId: nodeId, lithoClass: lithoClass) {
            return .notNeeded
        }
        guard let rails = planDetour(layout: layout, tools: others, tool: tool, nodeId: nodeId, lithoClass: lithoClass)
        else { return .notFound }
        return .planned(rails)
    }

    // MARK: U1 自動レールの計画

    /// 迂回レールを幅優先で探す（§4.1・§6 U1）。
    /// - 形：既存レールのうち直交方向へ出られるセル（直線・角）を始点 S に 1 か所だけ分岐し、空きセルだけを通って
    ///   ゴーストのフットプリントに 4 近傍で接し、既存レール E に 1 か所だけ入って合流する。交差は作らない
    ///   （新設セルは既存レールの無い空きセルだけ）。始点の反対側や途中のセルに、既存レールからの意図しない
    ///   分岐・合流ができる経路は捨てる
    /// - 範囲：フットプリントの外接矩形から searchRadius セル以内、新設 maxNewCells セルまで
    /// - 検証：計画を足した仮のレイアウトで LayoutAnalysis を通し、新しい装置に未接続が無く、
    ///   既存の問題（others だけの時の問題）に無い問題が出ないものだけを返す
    /// - 実装（trackDRAG S1）：探索の本体は 2 点間探索 searchLink に一般化した。ここでは今までの固定値
    ///   （始点＝範囲内の直線・角の全セルから (y, x) 順・各セルで CCW → CW、通過条件＝フットプリントに接するセル、
    ///   終点＝既存の直線・角・合流のどれか）で searchLink を呼ぶだけで、探索の順序と出力は旧実装と同じ
    ///   （HeadlessCheck DR-0 で旧実装の写し legacyPlanDetour と全数照合する）
    /// - Parameters:
    ///   - tools: ゴースト以外の設置中の装置（移動中の装置は除いて渡す）
    ///   - tool: 位置と回転を決めたゴーストの装置（id は他と重ならないこと）
    /// - Returns: 敷くセル（S の分岐への変換＋新設セル。E は触らない）。見つからなければ nil
    static func planDetour(layout: FloorLayout, tools others: [ToolInstance], tool: ToolInstance,
                           nodeId: String, lithoClass: LithoClass) -> [RailCell]? {
        let footprint = layout.cells(of: tool)
        guard !footprint.isEmpty else { return nil }

        // 占有（他の装置・ゴースト・固定設備）
        var occupied = layout.facilityCells()
        for other in others {
            occupied.formUnion(layout.cells(of: other))
        }
        occupied.formUnion(footprint)

        // 探索範囲（外接矩形 ± searchRadius）
        let bounds = LinkBounds.around(footprint, margin: searchRadius)

        // 始点：範囲内の直線・角を (y, x) 順に、直交の 2 方向（CCW → CW）。
        // 残りの条件（進行方向の先がレール・隣が空き・反対側に意図しない分岐を作らない）は searchLink が見る
        var seeds: [LinkSeed] = []
        let starts = layout.rails
            .filter { bounds.contains($0.point) && ($0.kind == .straight || $0.kind == .corner) }
            .sorted { ($0.point.y, $0.point.x) < ($1.point.y, $1.point.x) }
        for cell in starts {
            seeds.append(.branch(start: cell.point, direction: cell.direction.rotatedCCW))
            seeds.append(.branch(start: cell.point, direction: cell.direction.rotatedCW))
        }

        let search = LinkSearch(seeds: seeds,
                                // フットプリントに 4 近傍で接するセル（ここを 1 つでも通れば新しい装置のポートになる）
                                mustTouch: outline(of: footprint),
                                goal: .anyMergeableRail,
                                bounds: bounds,
                                occupied: occupied,
                                maxNewCells: maxNewCells,
                                maxValidations: maxValidations)
        let allTools = others + [tool]
        let baseline = LayoutAnalysis.analyze(layout: layout, tools: others, nodeId: nodeId, lithoClass: lithoClass).problems
        let result = searchLink(layout: layout, search: search) { cells in
            passesAnalysis(cells, layout: layout, allTools: allTools, tool: tool, baseline: baseline,
                           nodeId: nodeId, lithoClass: lithoClass)
                ? .pass : .fail(.unconnected(toolId: tool.id))
        }
        if case .found(let cells) = result { return cells }
        return nil
    }

    /// フットプリントに 4 近傍で接するセル（フットプリント自身は含めない）
    static func outline(of footprint: [GridPoint]) -> Set<GridPoint> {
        let inside = Set(footprint)
        var result = Set<GridPoint>()
        for cell in footprint {
            for d in RailDirection.ordered {
                let next = cell.moved(d)
                if !inside.contains(next) { result.insert(next) }
            }
        }
        return result
    }

    // MARK: trackDRAG S1 2 点間探索（design/connect-drag-plan-2026-12-07.md §2.2）

    /// 探索範囲（両端を含む矩形）
    struct LinkBounds: Equatable {
        var minX: Int
        var maxX: Int
        var minY: Int
        var maxY: Int

        func contains(_ p: GridPoint) -> Bool {
            p.x >= minX && p.x <= maxX && p.y >= minY && p.y <= maxY
        }

        /// cells の外接矩形を margin セル広げたもの（cells は空でないこと）
        static func around(_ cells: [GridPoint], margin: Int) -> LinkBounds {
            let xs = cells.map { $0.x }
            let ys = cells.map { $0.y }
            return LinkBounds(minX: (xs.min() ?? 0) - margin, maxX: (xs.max() ?? 0) + margin,
                              minY: (ys.min() ?? 0) - margin, maxY: (ys.max() ?? 0) + margin)
        }
    }

    /// 2 点間探索の始点の種
    enum LinkSeed: Equatable {
        /// 既存の直線・角 start から direction へ出る（start は分岐に変える。planDetour の始点）
        case branch(start: GridPoint, direction: RailDirection)
        /// 空きセル first から始める（装置の脇の新しいポート。既存セルは変えない）
        case source(first: GridPoint)
    }

    /// 2 点間探索の終点
    enum LinkGoal: Equatable {
        /// 既存の直線・角・合流のどれかへ合流する（planDetour と同じ）
        case anyMergeableRail
        /// そのセルにだけ合流する
        case rail(GridPoint)
    }

    /// 2 点間探索の条件
    struct LinkSearch {
        /// この順に積む（探索の順になる）
        var seeds: [LinkSeed]
        /// 経路はこの集合のセルを 1 つ以上通る（空なら条件なし）
        var mustTouch: Set<GridPoint>
        var goal: LinkGoal
        var bounds: LinkBounds
        /// 通れないセル（装置・固定設備）
        var occupied: Set<GridPoint>
        var maxNewCells: Int
        var maxValidations: Int
    }

    /// 候補 1 つの検証の結果
    enum LinkCheck: Equatable {
        case pass
        case fail(ConnectBlock)
    }

    /// 2 点間探索の結果
    enum LinkResult: Equatable {
        case found([RailCell])
        /// 経路は見つかったが検証を 1 つも通らなかった。最初の候補と、その失敗の理由
        case rejected(first: [RailCell], reason: ConnectBlock)
        /// 候補が 1 つも無い
        case none
    }

    /// 2 点間の幅優先探索（旧 planDetour の本体を、始点の種・通過条件・終点・検証を引数に出したもの）。
    /// - 種 branch：start が範囲内の直線・角で、進行方向の先がレール。最初のセル（start の direction 隣）が空きで、
    ///   始点以外の既存レールが流れ込まず、start の反対側（direction の逆）に流れ込めるレールが無いこと
    /// - 種 source：first が空きで、既存レールが流れ込まないこと
    /// - 空きセルだけを通り（交差は作らない）、mustTouch を通った後、goal のレール（直線・角・合流）へ逆向きでなく入る。
    ///   branch の種では、始点そのものへは戻らず、始点の反対側のセルを通る経路は捨てる
    /// - 候補ごとに validate を呼び、通った最初の候補を返す。検証は maxValidations 回まで
    private static func searchLink(layout: FloorLayout, search: LinkSearch,
                                   validate: ([RailCell]) -> LinkCheck) -> LinkResult {
        let rails = layout.railIndex
        let bounds = search.bounds
        func isFree(_ p: GridPoint) -> Bool {
            bounds.contains(p) && rails[p] == nil && !search.occupied.contains(p) && layout.isPurchased(cell: p)
        }
        func touches(_ p: GridPoint) -> Bool {
            search.mustTouch.isEmpty || search.mustTouch.contains(p)
        }

        // 既存レール x の出口が p を向いているか（RailGraph.exits と同じ候補の取り方）
        func exitsInto(_ x: RailCell, _ p: GridPoint) -> Bool {
            let directions: [RailDirection]
            switch x.kind {
            case .straight, .corner, .merge:
                directions = [x.direction]
            case .branch, .cross:
                directions = [x.direction, x.direction.rotatedCW, x.direction.rotatedCCW]
            }
            return directions.contains { x.point.moved($0) == p }
        }
        // 空きセル p に、始点以外の既存レールが流れ込む（意図しない合流になる）。source の種では start は nil
        func receivesStray(_ p: GridPoint, start: GridPoint?) -> Bool {
            for d in RailDirection.ordered {
                let neighbor = p.moved(d)
                guard neighbor != start, let x = rails[neighbor] else { continue }
                if exitsInto(x, p) { return true }
            }
            return false
        }

        // 幅優先の状態：セルと「通過条件のセルを通ったか」
        struct Node: Hashable {
            let point: GridPoint
            let touched: Bool
        }
        var parent: [Node: Node] = [:]
        var seedOf: [Node: Int] = [:]
        var depth: [Node: Int] = [:]
        var queue: [Node] = []

        for (index, seed) in search.seeds.enumerated() {
            let first: GridPoint
            switch seed {
            case .branch(let start, let d):
                // 範囲内の直線・角で、進行方向の先がレール（行き止まりでない）
                guard bounds.contains(start), let cell = rails[start],
                      cell.kind == .straight || cell.kind == .corner,
                      rails[start.moved(cell.direction)] != nil
                else { continue }
                first = start.moved(d)
                guard isFree(first), !receivesStray(first, start: start) else { continue }
                // 分岐に変えると反対側（d.opposite）へも出口ができる。そこへ流れ込めるレールがあれば使わない
                if let other = rails[start.moved(d.opposite)], other.direction != d { continue }
            case .source(let cell):
                first = cell
                guard isFree(first), !receivesStray(first, start: nil) else { continue }
            }
            let node = Node(point: first, touched: touches(first))
            guard depth[node] == nil else { continue }
            depth[node] = 1
            seedOf[node] = index
            queue.append(node)
        }

        func pathCells(to node: Node) -> [GridPoint] {
            var cells = [node.point]
            var cursor = node
            while let previous = parent[cursor] {
                cells.append(previous.point)
                cursor = previous
            }
            return cells.reversed()
        }

        var firstRejected: (cells: [RailCell], reason: ConnectBlock)?
        var validations = 0
        var head = 0
        while head < queue.count {
            let node = queue[head]
            head += 1
            guard let seedIndex = seedOf[node], let currentDepth = depth[node] else { continue }
            // branch の種だけが始点セル（分岐に変える）と、通ってはいけない反対側のセルを持つ
            var start: GridPoint?
            var forbidden: GridPoint?
            if case .branch(let s, let d) = search.seeds[seedIndex] {
                start = s
                forbidden = s.moved(d.opposite)
            }
            for d in RailDirection.ordered {
                let next = node.point.moved(d)
                // 合流：通過条件を満たした後、既存レール（直線・角・合流）へ逆向きでなく入る。始点そのものには戻らない
                if let end = rails[next] {
                    guard node.touched, next != start, bounds.contains(next),
                          end.kind == .straight || end.kind == .corner || end.kind == .merge,
                          end.direction != d.opposite
                    else { continue }
                    if case .rail(let goal) = search.goal, next != goal { continue }
                    let path = pathCells(to: node)
                    // 同じセルを 2 度通る経路、始点の反対側を通る経路（意図しない分岐）は捨てる
                    guard Set(path).count == path.count else { continue }
                    if let forbidden, path.contains(forbidden) { continue }
                    let stroke = (start.map { [$0] } ?? []) + path + [next]
                    let cells = plannedRailCells(stroke: stroke, layout: layout)
                    switch validate(cells) {
                    case .pass:
                        return .found(cells)
                    case .fail(let reason):
                        if firstRejected == nil { firstRejected = (cells, reason) }
                    }
                    validations += 1
                    if validations >= search.maxValidations { break }
                    continue
                }
                guard currentDepth < search.maxNewCells, isFree(next), !receivesStray(next, start: start) else { continue }
                let child = Node(point: next, touched: node.touched || touches(next))
                guard depth[child] == nil else { continue }
                depth[child] = currentDepth + 1
                parent[child] = node
                seedOf[child] = seedIndex
                queue.append(child)
            }
            if validations >= search.maxValidations { break }
        }
        if let firstRejected {
            return .rejected(first: firstRejected.cells, reason: firstRejected.reason)
        }
        return .none
    }

    /// 計画の検証（迂回・背骨で共通）：cells を足した仮のレイアウトで LayoutAnalysis を通し、新しい装置に未接続が無く、
    /// baseline（ゴーストを置く前の問題）に無い問題が出ないこと
    private static func passesAnalysis(_ cells: [RailCell], layout: FloorLayout, allTools: [ToolInstance],
                                       tool: ToolInstance, baseline: [LayoutProblem],
                                       nodeId: String, lithoClass: LithoClass) -> Bool {
        var test = layout
        for cell in cells {
            guard test.setRail(cell, among: allTools) else { return false }
        }
        let problems = LayoutAnalysis.analyze(layout: test, tools: allTools, nodeId: nodeId, lithoClass: lithoClass).problems
        for problem in problems {
            switch problem {
            case .unconnectedInput(let id, _), .unconnectedOutput(let id, _):
                if id == tool.id || !baseline.contains(problem) { return false }
            case .lineBreak:
                if !baseline.contains(problem) { return false }
            }
        }
        return true
    }

    // MARK: trackDRAG S1 つなぐドラッグの計画と判定（design/connect-drag-plan-2026-12-07.md §2.2・§2.3）

    /// つなぐ計画の探索範囲：両端（装置はフットプリント）の外接矩形から何セル外まで見るか
    static let connectSearchMargin = 6
    /// つなぐ計画で新しく敷くセルの上限（200 万円 × 40 = 8,000 万円）
    static let connectMaxNewCells = 40

    /// つなぐ操作の端
    enum ConnectEnd: Hashable {
        case tool(UUID)
        case rail(GridPoint)
    }

    /// resolveConnectEnd で決める端の役割
    enum ConnectRole {
        case start
        case end
    }

    /// 確定できない理由
    enum ConnectBlock: Equatable {
        /// 始点・終点として使えない（同じ装置、寄せる先が無い等）
        case invalidEnd
        /// 範囲内で経路が無い
        case noRoute
        /// 端の装置に未接続（入口・出口）が残る
        case unconnected(toolId: UUID)
        /// 端の装置から次工程の装置にもストッカーにも行けない
        case noDestination(toolId: UUID)
    }

    /// 確定はできるが、流れが弱い理由
    enum ConnectNote: Equatable {
        /// B の工程が A の工程の次に来ない（A のロットはこの道で B へ行かない）
        case outOfOrder(fromRank: Int, toRank: Int)
        /// 端の装置から次工程へはストッカー経由でしか行けない
        case viaStocker(toolId: UUID)
    }

    enum ConnectVerdict: Equatable {
        /// もう流れている（レールは要らない）
        case notNeeded
        case flows
        case flowsWithNote(ConnectNote)
        case blocked(ConnectBlock)
    }

    struct ConnectPlan: Equatable {
        let from: ConnectEnd
        let to: ConnectEnd
        /// 敷くセル。blocked でも最初の候補があれば入る（赤で描く）
        let rails: [RailCell]
        let newCellCount: Int
        let verdict: ConnectVerdict

        /// 確定ボタンを押せる判定か（所持金は見ない。notNeeded は確定ではなく閉じる）
        var canCommit: Bool {
            switch verdict {
            case .flows, .flowsWithNote: return !rails.isEmpty
            case .notNeeded, .blocked: return false
            }
        }
    }

    /// 指のセルから始点・終点を決める（§2.1 の表）。決まらなければ nil。
    /// - 始点：装置のフットプリントならその装置。レールのセルなら、分岐にできるセル（直線・角）はそのまま、
    ///   それ以外は 4 近傍の直線・角のセルへ寄せる（y → x の順で最初のもの）
    /// - 終点：始点以外の装置のフットプリント → その外周 1 セル（tools の順で最初）→ 指のセル、または 4 近傍
    ///   （y → x の順）のうち合流できるレール（直線・角・合流）。指のセルが始点のレールなら nil
    static func resolveConnectEnd(at cell: GridPoint, role: ConnectRole, from: ConnectEnd?,
                                  layout: FloorLayout, tools: [ToolInstance]) -> ConnectEnd? {
        var excluded: UUID?
        if case .tool(let id)? = from { excluded = id }
        if let hit = tools.first(where: { $0.id != excluded && layout.cells(of: $0).contains(cell) }) {
            return .tool(hit.id)
        }
        let rails = layout.railIndex
        let neighbors = RailDirection.ordered.map { cell.moved($0) }
            .sorted { ($0.y, $0.x) < ($1.y, $1.x) }
        switch role {
        case .start:
            guard let own = rails[cell] else { return nil }
            if isBranchable(own) { return .rail(cell) }
            for near in neighbors {
                if let neighbor = rails[near], isBranchable(neighbor) { return .rail(near) }
            }
            return nil
        case .end:
            if let hit = tools.first(where: { $0.id != excluded && outline(of: layout.cells(of: $0)).contains(cell) }) {
                return .tool(hit.id)
            }
            if from == ConnectEnd.rail(cell) { return nil }
            for point in [cell] + neighbors {
                guard let rail = rails[point], isMergeable(rail) else { continue }
                let end = ConnectEnd.rail(point)
                if end != from { return end }
            }
            return nil
        }
    }

    /// 分岐にできるセル（直線・角）
    private static func isBranchable(_ cell: RailCell) -> Bool {
        cell.kind == .straight || cell.kind == .corner
    }

    /// 合流できるセル（直線・角・合流）
    private static func isMergeable(_ cell: RailCell) -> Bool {
        cell.kind == .straight || cell.kind == .corner || cell.kind == .merge
    }

    /// 端のセル（装置はフットプリント、レールはそのセル）。端として使えなければ nil
    private static func endCells(_ end: ConnectEnd, role: ConnectRole, layout: FloorLayout,
                                 tools: [ToolInstance]) -> [GridPoint]? {
        switch end {
        case .tool(let id):
            guard let tool = tools.first(where: { $0.id == id }) else { return nil }
            let cells = layout.cells(of: tool)
            return cells.isEmpty ? nil : cells
        case .rail(let point):
            guard let cell = layout.railIndex[point] else { return nil }
            switch role {
            case .start: return isBranchable(cell) ? [point] : nil
            case .end: return isMergeable(cell) ? [point] : nil
            }
        }
    }

    /// 端の装置の id（始点 → 終点の順）
    private static func endToolIds(_ from: ConnectEnd, _ to: ConnectEnd) -> [UUID] {
        var ids: [UUID] = []
        if case .tool(let a) = from { ids.append(a) }
        if case .tool(let b) = to, !ids.contains(b) { ids.append(b) }
        return ids
    }

    /// 2 点間の計画と判定（§2.2）。tools は設置中の装置全部。state もお金も動かさない
    static func planConnection(from: ConnectEnd, to: ConnectEnd, layout: FloorLayout, tools: [ToolInstance],
                               nodeId: String, lithoClass: LithoClass) -> ConnectPlan {
        let rails = layout.railIndex
        func make(_ cells: [RailCell], _ verdict: ConnectVerdict) -> ConnectPlan {
            let newCount = Set(cells.filter { rails[$0.point] == nil }.map { $0.point }).count
            return ConnectPlan(from: from, to: to, rails: cells, newCellCount: newCount, verdict: verdict)
        }
        guard from != to,
              let fromCells = endCells(from, role: .start, layout: layout, tools: tools),
              let toCells = endCells(to, role: .end, layout: layout, tools: tools)
        else { return make([], .blocked(.invalidEnd)) }

        let graph = RailGraph(layout: layout)
        let baseline = LayoutAnalysis.analyze(layout: layout, tools: tools, nodeId: nodeId, lithoClass: lithoClass).problems

        // もう流れているなら探索しない（終点が装置の時だけ。レール → レールは近道として常に計画する）
        if case .tool = to {
            var unconnected = Set<UUID>()
            for problem in baseline {
                switch problem {
                case .unconnectedInput(let id, _), .unconnectedOutput(let id, _): unconnected.insert(id)
                case .lineBreak: break
                }
            }
            let sources: [GridPoint]
            switch from {
            case .tool: sources = graph.portCells(footprint: fromCells)
            case .rail(let point): sources = [point]
            }
            let targets = graph.portCells(footprint: toCells)
            let endsConnected = endToolIds(from, to).allSatisfy { !unconnected.contains($0) }
            if endsConnected, !sources.isEmpty, !targets.isEmpty,
               !graph.reachableCells(from: sources).isDisjoint(with: targets) {
                return make([], .notNeeded)
            }
        }

        // 探索の組み立て（§2.2 の表）
        var occupied = layout.facilityCells()
        for tool in tools {
            occupied.formUnion(layout.cells(of: tool))
        }
        var seeds: [LinkSeed] = []
        switch from {
        case .rail(let point):
            if let cell = rails[point] {
                seeds.append(.branch(start: point, direction: cell.direction.rotatedCCW))
                seeds.append(.branch(start: point, direction: cell.direction.rotatedCW))
            }
        case .tool:
            // 装置の脇の空きセルから新しいポートとして出る → 装置のポートのうち直線・角から分岐して出る
            let free = outline(of: fromCells)
                .filter { rails[$0] == nil }
                .sorted { ($0.y, $0.x) < ($1.y, $1.x) }
            for cell in free {
                seeds.append(.source(first: cell))
            }
            for port in graph.portCells(footprint: fromCells) {
                guard let cell = rails[port], isBranchable(cell) else { continue }
                seeds.append(.branch(start: port, direction: cell.direction.rotatedCCW))
                seeds.append(.branch(start: port, direction: cell.direction.rotatedCW))
            }
        }
        var mustTouch = Set<GridPoint>()
        var goal = LinkGoal.anyMergeableRail
        switch to {
        case .tool:
            // B に接した後も既存レールへ合流するまで探す（B の脇で行き止まりにすると B から出る道が無い）
            mustTouch = outline(of: toCells)
        case .rail(let point):
            goal = .rail(point)
        }
        let search = LinkSearch(seeds: seeds, mustTouch: mustTouch, goal: goal,
                                bounds: LinkBounds.around(fromCells + toCells, margin: connectSearchMargin),
                                occupied: occupied, maxNewCells: connectMaxNewCells, maxValidations: maxValidations)

        var passed: ConnectVerdict?
        let result = searchLink(layout: layout, search: search) { cells in
            let assessment = assessConnection(rails: cells, from: from, to: to, fromCells: fromCells, toCells: toCells,
                                              layout: layout, tools: tools, baseline: baseline,
                                              nodeId: nodeId, lithoClass: lithoClass)
            switch assessment {
            case .unreachable:
                return .fail(.noRoute)
            case .verdict(let verdict):
                if case .blocked(let block) = verdict { return .fail(block) }
                passed = verdict
                return .pass
            }
        }
        switch result {
        case .found(let cells):
            return make(cells, passed ?? .flows)
        case .rejected(let first, let reason):
            return make(first, .blocked(reason))
        case .none:
            return make([], .blocked(.noRoute))
        }
    }

    /// 与えられたレールの判定だけ（確定の直前と、planConnection の検証の中身。§2.3）。
    /// A から B へ届かない時は blocked(.noRoute)
    static func evaluateConnection(rails: [RailCell], from: ConnectEnd, to: ConnectEnd, layout: FloorLayout,
                                   tools: [ToolInstance], nodeId: String, lithoClass: LithoClass) -> ConnectVerdict {
        guard from != to,
              let fromCells = endCells(from, role: .start, layout: layout, tools: tools),
              let toCells = endCells(to, role: .end, layout: layout, tools: tools)
        else { return .blocked(.invalidEnd) }
        let baseline = LayoutAnalysis.analyze(layout: layout, tools: tools, nodeId: nodeId, lithoClass: lithoClass).problems
        let assessment = assessConnection(rails: rails, from: from, to: to, fromCells: fromCells, toCells: toCells,
                                          layout: layout, tools: tools, baseline: baseline,
                                          nodeId: nodeId, lithoClass: lithoClass)
        switch assessment {
        case .unreachable:
            return .blocked(.noRoute)
        case .verdict(let verdict):
            return verdict
        }
    }

    /// 判定の中身。届かない（§2.3 の 3）は、探索では「次の候補へ」の意味なので verdict と分けて返す
    private enum ConnectAssessment {
        case verdict(ConnectVerdict)
        case unreachable
    }

    /// §2.3 の 1〜6。レールを仮のレイアウトに足して見る
    private static func assessConnection(rails cells: [RailCell], from: ConnectEnd, to: ConnectEnd,
                                         fromCells: [GridPoint], toCells: [GridPoint],
                                         layout: FloorLayout, tools: [ToolInstance], baseline: [LayoutProblem],
                                         nodeId: String, lithoClass: LithoClass) -> ConnectAssessment {
        var test = layout
        for cell in cells {
            guard test.setRail(cell, among: tools) else { return .verdict(.blocked(.noRoute)) }
        }
        let problems = LayoutAnalysis.analyze(layout: test, tools: tools, nodeId: nodeId, lithoClass: lithoClass).problems

        // 1. 問題が増えない（レールを足しても到達は減らないので起きない見込み。HeadlessCheck で見張る）
        for problem in problems where !baseline.contains(problem) {
            switch problem {
            case .unconnectedInput(let id, _), .unconnectedOutput(let id, _):
                return .verdict(.blocked(.unconnected(toolId: id)))
            case .lineBreak:
                return .verdict(.blocked(.noRoute))
            }
        }

        // 2. 端の装置に未接続が残らない
        let endIds = endToolIds(from, to)
        for id in endIds {
            let unconnected = problems.contains { problem in
                switch problem {
                case .unconnectedInput(let pid, _), .unconnectedOutput(let pid, _): return pid == id
                case .lineBreak: return false
                }
            }
            if unconnected { return .verdict(.blocked(.unconnected(toolId: id))) }
        }

        // 3. A から B へ届く
        let graph = RailGraph(layout: test)
        let sources: [GridPoint]
        switch from {
        case .tool: sources = graph.portCells(footprint: fromCells)
        case .rail(let point): sources = [point]
        }
        let targets: [GridPoint]
        switch to {
        case .tool: targets = graph.portCells(footprint: toCells)
        case .rail(let point): targets = [point]
        }
        let reach = graph.reachableCells(from: sources)
        guard targets.contains(where: { reach.contains($0) }) else { return .unreachable }

        // 4. 端の装置から行き先（ルートで次に来る工程の装置、最後の工程なら出荷口）へ届く。
        //    直接届けば良し、ストッカー経由でしか届かなければ注記、どちらも無ければ確定不可
        //    （SimCore の行き先の決め方：直接の候補が無ければストッカーへ。deadlock-fix-plan §3.3）
        let node = Catalog.node(id: nodeId) ?? Catalog.defaultNode
        let steps = RouteBuilder.routeSteps(node: node, lithoClass: lithoClass)
        var followers: [ProcessType: Set<ProcessType>] = [:]
        if steps.count >= 2 {
            for i in 0..<(steps.count - 1) {
                followers[steps[i], default: []].insert(steps[i + 1])
            }
        }
        let stockerPorts = Set(graph.portCells(footprint: test.stockerCells()))
        let shippingPorts = Set(graph.portCells(footprint: test.shippingCells()))
        var fromStocker: Set<GridPoint>?
        var stockerNote: ConnectNote?
        for id in endIds {
            guard let tool = tools.first(where: { $0.id == id }),
                  let model = Catalog.model(id: tool.modelId), model.supports(nodeId: nodeId)
            else { continue }
            let next = followers[model.process] ?? []
            let toShipping = model.process == steps.last
            guard !next.isEmpty || toShipping else { continue }
            var destinations: Set<GridPoint> = toShipping ? shippingPorts : []
            for other in tools {
                guard let otherModel = Catalog.model(id: other.modelId), next.contains(otherModel.process),
                      otherModel.supports(nodeId: nodeId)
                else { continue }
                destinations.formUnion(graph.portCells(footprint: test.cells(of: other)))
            }
            let own = graph.reachableCells(from: graph.portCells(footprint: test.cells(of: tool)))
            if !own.isDisjoint(with: destinations) { continue }
            if !own.isDisjoint(with: stockerPorts) {
                let viaStocker = fromStocker ?? graph.reachableCells(from: Array(stockerPorts))
                fromStocker = viaStocker
                if !viaStocker.isDisjoint(with: destinations) {
                    if stockerNote == nil { stockerNote = .viaStocker(toolId: id) }
                    continue
                }
            }
            return .verdict(.blocked(.noDestination(toolId: id)))
        }

        // 5. 工程の順（装置 → 装置）。順番は案内で、エラーにはしない（摩擦監査 §4.5）。
        //    工程順外とストッカー経由が両方ある時は、この接続そのものの意味に近い工程順外を出す
        if case .tool(let a) = from, case .tool(let b) = to,
           let aModel = tools.first(where: { $0.id == a }).flatMap({ Catalog.model(id: $0.modelId) }),
           let bModel = tools.first(where: { $0.id == b }).flatMap({ Catalog.model(id: $0.modelId) }),
           !(followers[aModel.process] ?? []).contains(bModel.process) {
            let ranks = RouteStepOrder.ranks(node: node, lithoClass: lithoClass)
            return .verdict(.flowsWithNote(.outOfOrder(fromRank: ranks[aModel.process] ?? 0,
                                                        toRank: ranks[bModel.process] ?? 0)))
        }
        if let stockerNote { return .verdict(.flowsWithNote(stockerNote)) }
        // 6. 全部通った
        return .verdict(.flows)
    }

    // MARK: 第2段b 買い足した区画の背骨と収容力（design/line-build-log.md §7）
    // 買い足した区画 1 つを 8×8 のビット盤（bit = y*8 + x、区画の左上が 0）で扱う。
    // 「収容力」＝ルートの工程のうち、その区画にまだ無い工程の代表機種（そのノードに対応する最初の機種）を、
    // 工程順に 1 台ずつ「レールに接する空きへ、y → x → 回転 0/90 の走査順で最初に置ける場所に置く」貪欲で試し置きして
    // 置けた台数。計画の将来性（後続の装置が付くか）を測るための見積もりで、state もレイアウトも変えない

    /// ビット盤の一辺（FloorLayout.parcelSize と同じ時だけ使う）
    private static let boardSize = 8
    /// 背骨の新設セルの上限。1 台ぶんの迂回と同じ maxNewCells（24）にそろえる：
    /// 8×8=64 セルの区画に代表機種 7 台（40 セル）を置くと、レールに使えるのは最大 24 セルなので、これ以上は要らない
    static let maxSpineCells = maxNewCells
    /// 背骨の出入口（分岐 S と合流 E の組）を試す数の上限。E が S の下流に近い組から使う
    static let maxSpineGateways = 4

    /// 区画 1 つぶんの盤面
    private struct ParcelFrame {
        let originX: Int
        let originY: Int
        /// レール・他の装置・固定設備のどれかがあるセル（ゴーストは含めない）
        let blocked: UInt64
        /// レールのあるセル
        let railMask: UInt64
        /// 投入口（またはストッカー）から届くレールに 4 近傍で接するセル
        let adjIn: UInt64
        /// 出荷口（またはストッカー）へ届くレールに 4 近傍で接するセル
        let adjOut: UInt64
        /// 既存レールの出口が向いているセル（通ると意図しない合流になる）
        let stray: UInt64
        /// この区画にまだ無い工程（ゴーストの工程を除く）の代表機種の置き方。工程順
        let rest: [[UInt64]]

        func bit(_ p: GridPoint) -> UInt64 {
            LinePlanner.localBit(p, originX: originX, originY: originY)
        }

        func mask(of cells: [GridPoint]) -> UInt64 {
            var result: UInt64 = 0
            for cell in cells { result |= bit(cell) }
            return result
        }

        func point(_ index: Int) -> GridPoint {
            GridPoint(x: originX + index % LinePlanner.boardSize, y: originY + index / LinePlanner.boardSize)
        }
    }

    /// 区画の外なら 0
    private static func localBit(_ p: GridPoint, originX: Int, originY: Int) -> UInt64 {
        let x = p.x - originX
        let y = p.y - originY
        guard x >= 0, x < boardSize, y >= 0, y < boardSize else { return 0 }
        return UInt64(1) << UInt64(y * boardSize + x)
    }

    /// 上下左右に 1 セル広げた集合（元のセルは含むとは限らない）
    private static func neighborMask(_ m: UInt64) -> UInt64 {
        let column0: UInt64 = 0x0101_0101_0101_0101
        let column7: UInt64 = 0x8080_8080_8080_8080
        return (m >> 8) | (m << 8) | ((m << 1) & ~column0) | ((m >> 1) & ~column7)
    }

    /// フットプリントの全セルが、買い足した区画（初期フロア以外の購入済み区画）1 つに収まるなら、その区画。
    /// 初期フロアの 4 区画（テンプレートのある区画）は対象外で、従来の計画のまま
    private static func managedParcel(of footprint: [GridPoint], layout: FloorLayout) -> ParcelCoord? {
        guard FloorLayout.parcelSize == boardSize, let first = footprint.first else { return nil }
        let parcel = layout.parcel(of: first)
        guard layout.parcels.contains(parcel), !FloorLayout.initialParcels.contains(parcel),
              footprint.allSatisfy({ layout.parcel(of: $0) == parcel })
        else { return nil }
        return parcel
    }

    /// 投入口（＋ストッカー）から届くレールと、出荷口（＋ストッカー）へ届くレール（suggestedPlacement と同じ取り方）
    private static func reachSets(layout: FloorLayout) -> (fromEntry: Set<GridPoint>, toExit: Set<GridPoint>) {
        let graph = RailGraph(layout: layout)
        let stockerPorts = graph.portCells(footprint: layout.stockerCells())
        let fromEntry = graph.reachableCells(from: graph.portCells(footprint: layout.entryCells()) + stockerPorts)
        let toExit = cellsReaching(Set(graph.portCells(footprint: layout.shippingCells()) + stockerPorts), graph: graph)
        return (fromEntry, toExit)
    }

    /// 幅×奥行の装置を盤内に置く全ての置き方（y → x → 回転 0/90 の走査順）
    private static func placementMasks(size: (width: Int, depth: Int)) -> [UInt64] {
        var result: [UInt64] = []
        let n = boardSize
        for y in 0..<n {
            for x in 0..<n {
                for rotated in [false, true] {
                    if rotated && size.width == size.depth { continue }
                    let w = rotated ? size.depth : size.width
                    let d = rotated ? size.width : size.depth
                    guard w > 0, d > 0, x + w <= n, y + d <= n else { continue }
                    var m: UInt64 = 0
                    for dy in 0..<d {
                        for dx in 0..<w {
                            m |= UInt64(1) << UInt64((y + dy) * n + x + dx)
                        }
                    }
                    result.append(m)
                }
            }
        }
        return result
    }

    /// 区画の盤面を作る。process はゴーストの工程（残りの工程から除く）
    private static func parcelFrame(_ parcel: ParcelCoord, layout: FloorLayout, others: [ToolInstance],
                                    rails: [GridPoint: RailCell],
                                    fromEntry: Set<GridPoint>, toExit: Set<GridPoint>,
                                    process: ProcessType?, nodeId: String, lithoClass: LithoClass) -> ParcelFrame {
        let originX = parcel.x * boardSize
        let originY = parcel.y * boardSize
        func bit(_ p: GridPoint) -> UInt64 { localBit(p, originX: originX, originY: originY) }

        var blocked: UInt64 = 0
        for cell in layout.facilityCells() { blocked |= bit(cell) }
        var present = Set<ProcessType>()
        for other in others {
            var m: UInt64 = 0
            for cell in layout.cells(of: other) { m |= bit(cell) }
            guard m != 0 else { continue }
            blocked |= m
            if let model = Catalog.model(id: other.modelId) { present.insert(model.process) }
        }

        var railMask: UInt64 = 0
        var adjIn: UInt64 = 0
        var adjOut: UInt64 = 0
        var stray: UInt64 = 0
        for (point, cell) in rails {
            // 区画とその外周 1 セルにあるレールだけが関係する
            guard point.x >= originX - 1, point.x <= originX + boardSize,
                  point.y >= originY - 1, point.y <= originY + boardSize else { continue }
            railMask |= bit(point)
            let reachesIn = fromEntry.contains(point)
            let reachesOut = toExit.contains(point)
            if reachesIn || reachesOut {
                for d in RailDirection.ordered {
                    let b = bit(point.moved(d))
                    if reachesIn { adjIn |= b }
                    if reachesOut { adjOut |= b }
                }
            }
            // RailGraph.exits と同じ出口の取り方
            let exits: [RailDirection]
            switch cell.kind {
            case .straight, .corner, .merge:
                exits = [cell.direction]
            case .branch, .cross:
                exits = [cell.direction, cell.direction.rotatedCW, cell.direction.rotatedCCW]
            }
            for d in exits { stray |= bit(point.moved(d)) }
        }
        blocked |= railMask

        // 残りの工程（工程順）の代表機種
        let node = Catalog.node(id: nodeId) ?? Catalog.defaultNode
        let ranks = RouteStepOrder.ranks(node: node, lithoClass: lithoClass)
        let ordered = ranks.sorted { $0.value < $1.value }.map { $0.key }
        var rest: [[UInt64]] = []
        for step in ordered where step != process && !present.contains(step) {
            guard let model = Catalog.models(for: step).first(where: { $0.supports(nodeId: nodeId) }) else { continue }
            rest.append(placementMasks(size: model.simFootprint))
        }
        return ParcelFrame(originX: originX, originY: originY, blocked: blocked, railMask: railMask,
                           adjIn: adjIn, adjOut: adjOut, stray: stray, rest: rest)
    }

    /// 試し置き：items を順に、空いていてレール（入口側・出口側の両方）に接する最初の置き方へ置き、置けた数を返す
    private static func packCount(_ items: [[UInt64]], occupied: UInt64, adjIn: UInt64, adjOut: UInt64) -> Int {
        var occ = occupied
        var count = 0
        for masks in items {
            for m in masks where m & occ == 0 && m & adjIn != 0 && m & adjOut != 0 {
                occ |= m
                count += 1
                break
            }
        }
        return count
    }

    /// ゴーストをこの位置に置いても、区画の収容力が落ちないか。
    /// 「ゴーストの機種を好きな場所に置けるとした時の台数」と「この位置に固定した時の台数」を同じ試し置きで比べる。
    /// after は計画レールを足した後の盤面（計画が無ければ before と同じ）
    private static func keepsCapacity(before: ParcelFrame, after: ParcelFrame,
                                      ghostMask: UInt64, ghostItem: [UInt64]) -> Bool {
        let free = packCount([ghostItem] + before.rest, occupied: before.blocked,
                             adjIn: before.adjIn, adjOut: before.adjOut)
        let fixed = 1 + packCount(after.rest, occupied: after.blocked | ghostMask,
                                  adjIn: after.adjIn, adjOut: after.adjOut)
        return fixed >= free
    }

    private enum SpineResult {
        /// 背骨の計画（分岐への変換セル＋新設セル）と、その新設セルのうち戻り側のもの（第2段c）
        case planned([RailCell], returnCells: Set<GridPoint>)
        /// 背骨の候補はあるが、この位置では収容力を保てない／ゴーストに接する背骨が無い
        case refused
        /// 背骨の候補が 1 つも作れない
        case unavailable
    }

    /// 背骨の候補 1 本（ゴーストの位置によらない部分。第2段c で planSpine から切り出した）
    private struct SpineProto {
        /// 出入口（SpineSearch.starts／ends の添字。優先順）
        let gateway: Int
        /// 列挙順（長方形 → 出入口 → 回る向き）
        let order: Int
        /// 新設セル（盤面の添字）：lead（出入口 S の隣 → 輪の手前）＋輪（入口セルから走行順に 1 周）
        /// ＋tail（輪の出口の次 → E の隣）
        let path: [Int]
        let leadCount: Int
        let ringCount: Int
        let pathMask: UInt64
    }

    /// 未開区画の背骨の候補の列挙結果（ゴーストの位置によらないので、全原点で共有できる）
    private struct SpineSearch {
        /// 出入口ごとの分岐セル S／合流セル E（優先順。maxSpineGateways 組まで）
        let starts: [GridPoint]
        let ends: [GridPoint]
        /// 候補（列挙順。ゴーストとの重なり・隣接はまだ見ていない）
        let protos: [SpineProto]
        /// ゴーストを好きな場所に置けるとした時の、全候補の収容力の最大
        let bestFree: Int
    }

    /// 背骨の候補を検証する順：新設セルの少ない順（同点は出入口の優先順 → 列挙順）
    private static func spineOrder(_ a: SpineProto, _ b: SpineProto) -> Bool {
        if a.path.count != b.path.count { return a.path.count < b.path.count }
        if a.gateway != b.gateway { return a.gateway < b.gateway }
        return a.order < b.order
    }

    /// ゴーストをこの位置に固定した時の候補の収容力。ゴーストが候補に重なる・4 近傍で接しないなら nil
    private static func spineFixedCapacity(_ proto: SpineProto, frame: ParcelFrame, ghostMask: UInt64) -> Int? {
        let beside = neighborMask(proto.pathMask)
        guard proto.pathMask & ghostMask == 0, ghostMask & beside != 0 else { return nil }
        // 背骨の全セルは入口側・出口側の両方に届く 1 本道
        return 1 + packCount(frame.rest, occupied: frame.blocked | proto.pathMask | ghostMask,
                             adjIn: frame.adjIn | beside, adjOut: frame.adjOut | beside)
    }

    /// 候補の敷くセル（S の分岐への変換＋新設セル）
    private static func spineCells(_ proto: SpineProto, search: SpineSearch, frame: ParcelFrame,
                                   layout: FloorLayout) -> [RailCell] {
        var stroke: [GridPoint] = [search.starts[proto.gateway]]
        for index in proto.path { stroke.append(frame.point(index)) }
        stroke.append(search.ends[proto.gateway])
        return plannedRailCells(stroke: stroke, layout: layout)
    }

    /// 候補の新設セルのうち戻り側のもの（第2段c。規則は spineReturnPoints）
    private static func spineReturnCells(_ proto: SpineProto, frame: ParcelFrame) -> Set<GridPoint> {
        let ringEnd = proto.leadCount + proto.ringCount
        let ring = proto.path[proto.leadCount..<ringEnd].map { frame.point($0) }
        let tail = proto.path[ringEnd...].map { frame.point($0) }
        return spineReturnPoints(ring: ring, tail: tail)
    }

    /// 背骨の戻り側（第2段c。計画時と、確定後のレイアウトからの再導出で共通の規則）。
    /// ring は輪のセルを走行順に並べたもの（先頭＝入口セル、末尾＝出口セル）、tail は輪の出口の次から E の隣まで。
    /// 戻り側＝輪の外接矩形の 4 辺のうち、入口セルを含む辺と出口セルを含む辺に属する輪のセル全部（角は 2 辺に属する）＋tail
    private static func spineReturnPoints(ring: [GridPoint], tail: [GridPoint]) -> Set<GridPoint> {
        var result = Set(tail)
        guard let entry = ring.first, let exit = ring.last else { return result }
        var minX = entry.x
        var maxX = entry.x
        var minY = entry.y
        var maxY = entry.y
        for p in ring {
            minX = min(minX, p.x)
            maxX = max(maxX, p.x)
            minY = min(minY, p.y)
            maxY = max(maxY, p.y)
        }
        for gate in [entry, exit] {
            if gate.y == minY { for p in ring where p.y == minY { result.insert(p) } }
            if gate.y == maxY { for p in ring where p.y == maxY { result.insert(p) } }
            if gate.x == minX { for p in ring where p.x == minX { result.insert(p) } }
            if gate.x == maxX { for p in ring where p.x == maxX { result.insert(p) } }
        }
        return result
    }

    /// 未開区画（レールが 1 本も無い買い足した区画）の背骨の候補を列挙する（ゴーストの位置によらない）。
    /// - 形：既存レール S（直線・角）を 1 か所だけ分岐し、区画内の空きセルだけを通る 1 本道で、区画内の長方形の輪を
    ///   1 周して、既存レール E に 1 か所だけ合流する。輪の内側と外側の両方に装置を付けられる。
    ///   出入口から輪までは最短の空きセルでつなぐ。交差は作らない
    /// - 候補：区画内の全ての長方形（幅・高さ 2 以上）× 回る向き 2 通り × 出入口（maxSpineGateways 組まで）。
    ///   新設は maxSpineCells セルまで
    /// - Returns: 背骨の候補が 1 つも作れない区画なら nil
    private static func spineSearch(layout: FloorLayout, frame: ParcelFrame, ghostItem: [UInt64]) -> SpineSearch? {
        let n = boardSize
        let cellCount = n * n
        let rails = layout.railIndex
        // 通れるセル：空きで、既存レールの出口が向いていない
        let open = ~frame.blocked & ~frame.stray
        func bitAt(_ index: Int) -> UInt64 { UInt64(1) << UInt64(index) }
        func isOpen(_ index: Int) -> Bool { open & bitAt(index) != 0 }

        // 出入口。始点 S の条件は planDetour と同じ（直線・角、先がレール、分岐の反対側に流れ込めるレールが無い）
        struct Seed {
            let start: GridPoint
            let first: Int
        }
        struct End {
            let last: Int
            let end: GridPoint
        }
        var seeds: [Seed] = []
        let starts = layout.rails
            .filter { $0.kind == .straight || $0.kind == .corner }
            .sorted { ($0.point.y, $0.point.x) < ($1.point.y, $1.point.x) }
        for cell in starts {
            guard rails[cell.point.moved(cell.direction)] != nil else { continue }
            for d in [cell.direction.rotatedCCW, cell.direction.rotatedCW] {
                let b = frame.bit(cell.point.moved(d))
                guard b != 0, open & b != 0 else { continue }
                if let other = rails[cell.point.moved(d.opposite)], other.direction != d { continue }
                seeds.append(Seed(start: cell.point, first: b.trailingZeroBitCount))
            }
        }
        var ends: [End] = []
        for index in 0..<cellCount where isOpen(index) {
            let p = frame.point(index)
            for d in RailDirection.ordered {
                guard let end = rails[p.moved(d)],
                      end.kind == .straight || end.kind == .corner || end.kind == .merge,
                      end.direction != d.opposite
                else { continue }
                ends.append(End(last: index, end: end.point))
            }
        }
        struct Gateway {
            let seed: Int
            let end: Int
            let distance: Int
        }
        let graph = RailGraph(layout: layout)
        var distanceCache: [GridPoint: [GridPoint: Int]] = [:]
        var gateways: [Gateway] = []
        for (seedIndex, seed) in seeds.enumerated() {
            let table: [GridPoint: Int]
            if let cached = distanceCache[seed.start] {
                table = cached
            } else {
                table = downstreamDistances(graph: graph, from: [seed.start])
                distanceCache[seed.start] = table
            }
            for (endIndex, end) in ends.enumerated() where end.last != seed.first && end.end != seed.start {
                gateways.append(Gateway(seed: seedIndex, end: endIndex, distance: table[end.end] ?? Int.max / 2))
            }
        }
        guard !gateways.isEmpty else { return nil }
        // E が S のすぐ下流にある組（既存レールの脇道になる）を優先する
        gateways.sort { a, b in
            if a.distance != b.distance { return a.distance < b.distance }
            if a.seed != b.seed { return a.seed < b.seed }
            return a.end < b.end
        }
        if gateways.count > maxSpineGateways {
            gateways.removeSubrange(maxSpineGateways...)
        }

        // 区画内の空きセルだけを通る幅優先（距離と親。届かないセルは -1）
        func neighbors(of index: Int) -> [Int] {
            let x = index % n
            let y = index / n
            var result: [Int] = []
            for d in RailDirection.ordered {
                let nx = x + d.delta.dx
                let ny = y + d.delta.dy
                guard nx >= 0, nx < n, ny >= 0, ny < n else { continue }
                result.append(ny * n + nx)
            }
            return result
        }
        func search(from start: Int) -> (distance: [Int], parent: [Int]) {
            var distance = [Int](repeating: -1, count: cellCount)
            var parent = [Int](repeating: -1, count: cellCount)
            distance[start] = 0
            var queue = [start]
            var head = 0
            while head < queue.count {
                let current = queue[head]
                head += 1
                for next in neighbors(of: current) where distance[next] < 0 && isOpen(next) {
                    distance[next] = distance[current] + 1
                    parent[next] = current
                    queue.append(next)
                }
            }
            return (distance, parent)
        }
        let fromFirst = gateways.map { search(from: seeds[$0.seed].first) }
        let fromLast = gateways.map { search(from: ends[$0.end].last).distance }

        let freeItems = [ghostItem] + frame.rest
        var bestFree = 0
        var protos: [SpineProto] = []
        var order = 0

        for y0 in 0..<(n - 1) {
            for y1 in (y0 + 1)..<n {
                for x0 in 0..<(n - 1) {
                    for x1 in (x0 + 1)..<n {
                        // 輪（時計回り：上辺を東へ → 右辺を南へ → 下辺を西へ → 左辺を北へ）
                        var ring: [Int] = []
                        for x in x0...x1 { ring.append(y0 * n + x) }
                        for y in (y0 + 1)...y1 { ring.append(y * n + x1) }
                        for x in stride(from: x1 - 1, through: x0, by: -1) { ring.append(y1 * n + x) }
                        for y in stride(from: y1 - 1, to: y0, by: -1) { ring.append(y * n + x0) }
                        guard ring.count <= maxSpineCells else { continue }
                        var ringMask: UInt64 = 0
                        for index in ring { ringMask |= bitAt(index) }
                        guard ringMask & ~open == 0 else { continue }
                        let reversedRing = Array(ring.reversed())

                        for (gatewayIndex, gateway) in gateways.enumerated() {
                            let last = ends[gateway.end].last
                            let distanceFromFirst = fromFirst[gatewayIndex].distance
                            let parentFromFirst = fromFirst[gatewayIndex].parent
                            let distanceToLast = fromLast[gatewayIndex]

                            for loop in [ring, reversedRing] {
                                order += 1
                                // 輪に入るセル v：入口 first から最も近い輪のセル（そこまでの最短路は他の輪のセルを通らない）
                                var entryAt = -1
                                for (position, index) in loop.enumerated() where distanceFromFirst[index] >= 0 {
                                    if entryAt < 0 || distanceFromFirst[index] < distanceFromFirst[loop[entryAt]] {
                                        entryAt = position
                                    }
                                }
                                guard entryAt >= 0 else { continue }
                                var lead: [Int] = []
                                var cursor = parentFromFirst[loop[entryAt]]
                                while cursor >= 0 {
                                    lead.append(cursor)
                                    cursor = parentFromFirst[cursor]
                                }
                                lead.reverse()
                                var pathMask = ringMask
                                for index in lead { pathMask |= bitAt(index) }

                                // 輪を 1 周して出るセル u（v の 1 つ手前）から、出口 last まで距離の減る方へ下りる
                                let exitCell = loop[(entryAt + loop.count - 1) % loop.count]
                                guard distanceToLast[exitCell] >= 0 else { continue }
                                var tail: [Int] = []
                                var current = exitCell
                                var stuck = false
                                while current != last {
                                    var step = -1
                                    for next in neighbors(of: current)
                                    where distanceToLast[next] == distanceToLast[current] - 1 && pathMask & bitAt(next) == 0 {
                                        step = next
                                        break
                                    }
                                    guard step >= 0 else {
                                        stuck = true
                                        break
                                    }
                                    tail.append(step)
                                    pathMask |= bitAt(step)
                                    current = step
                                }
                                guard !stuck else { continue }

                                let total = lead.count + loop.count + tail.count
                                guard total <= maxSpineCells else { continue }

                                // 収容力の見積もり（背骨の全セルは入口側・出口側の両方に届く 1 本道）
                                if bestFree < freeItems.count {
                                    let beside = neighborMask(pathMask)
                                    bestFree = max(bestFree, packCount(freeItems, occupied: frame.blocked | pathMask,
                                                                       adjIn: frame.adjIn | beside,
                                                                       adjOut: frame.adjOut | beside))
                                }
                                // ゴーストとの重なり・隣接と、固定した時の収容力は、原点ごとに spineFixedCapacity で見る
                                var path = lead
                                path.append(contentsOf: loop[entryAt...])
                                path.append(contentsOf: loop[..<entryAt])
                                path.append(contentsOf: tail)
                                protos.append(SpineProto(gateway: gatewayIndex, order: order, path: path,
                                                         leadCount: lead.count, ringCount: loop.count,
                                                         pathMask: pathMask))
                            }
                        }
                    }
                }
            }
        }
        guard bestFree > 0 else { return nil }
        return SpineSearch(starts: gateways.map { seeds[$0.seed].start },
                           ends: gateways.map { ends[$0.end].end },
                           protos: protos, bestFree: bestFree)
    }

    /// 未開区画（レールが 1 本も無い買い足した区画）の背骨を計画する。候補の列挙は spineSearch。
    /// - 選び方：ゴーストに重ならず 4 近傍で接する候補のうち、収容力（keepsCapacity と同じ試し置き）が
    ///   「ゴーストを好きな場所に置けるとした時の全候補の最大」以上のものを、新設セルの少ない順に検証する
    /// - 検証：1 台ぶんの迂回と同じ（passesAnalysis）。maxValidations 回まで
    private static func planSpine(layout: FloorLayout, others: [ToolInstance], tool: ToolInstance,
                                  nodeId: String, lithoClass: LithoClass,
                                  frame: ParcelFrame, ghostMask: UInt64, ghostItem: [UInt64]) -> SpineResult {
        guard let search = spineSearch(layout: layout, frame: frame, ghostItem: ghostItem) else { return .unavailable }

        // 収容力を保てる候補を、新設セルの少ない順（同点は出入口の優先順 → 列挙順）に検証する
        let keeping = search.protos
            .filter { proto in
                guard let fixed = spineFixedCapacity(proto, frame: frame, ghostMask: ghostMask) else { return false }
                return fixed >= search.bestFree
            }
            .sorted { a, b in spineOrder(a, b) }
        guard !keeping.isEmpty else { return .refused }
        let allTools = others + [tool]
        let baseline = LayoutAnalysis.analyze(layout: layout, tools: others, nodeId: nodeId, lithoClass: lithoClass).problems
        for proto in keeping.prefix(maxValidations) {
            let cells = spineCells(proto, search: search, frame: frame, layout: layout)
            // 始点の分岐への変換 1 セル＋新設セルが全部そろっていること
            guard cells.count == proto.path.count + 1 else { continue }
            if passesAnalysis(cells, layout: layout, allTools: allTools, tool: tool, baseline: baseline,
                              nodeId: nodeId, lithoClass: lithoClass) {
                return .planned(cells, returnCells: spineReturnCells(proto, frame: frame))
            }
        }
        return .refused
    }

    // MARK: 第2段c 仕上げ2：未開区画で計画が立つ原点（design/line-build-log.md §11）

    /// フットプリントの全セルが未開区画（初期フロア以外の購入済み区画で、レールが 1 本も無い）1 つに収まるなら、その区画。
    /// 「どこなら付くか」の表示（attachableOrigins）の対象かどうかを決める
    static func untouchedParcel(of footprint: [GridPoint], layout: FloorLayout) -> ParcelCoord? {
        guard let parcel = managedParcel(of: footprint, layout: layout),
              !layout.rails.contains(where: { layout.parcel(of: $0.point) == parcel })
        else { return nil }
        return parcel
    }

    /// 未開区画 parcel の中で、tool（位置は問わない）を rotation で置いた時に自動レールの計画が立つ原点の集合。
    /// 「計画が立つ」＝その原点・回転に置いたコピーで plan() が notFound でない（planned と notNeeded の両方）ことと一致させる。
    /// 置けない原点（区画からはみ出す・他の装置や固定設備と重なる）は含めない。
    /// 対象外（初期フロアの区画・未購入の区画・レールのある区画）なら空。
    /// - 重さ：背骨の候補の列挙（spineSearch：長方形・出入口・bestFree）は全原点で 1 回だけ。原点ごとの仕事は、
    ///   候補との重なり・隣接のビット演算、残った候補の試し置き（packCount）、検証（passesAnalysis。計画本体と同じ
    ///   順序・同じ上限 maxValidations）だけ。候補の敷くセルは候補ごとに 1 回だけ作って使い回す
    /// - 背骨の候補が 1 つも作れない区画（plan() が従来の計画に回す場合）は、原点ごとに同じ従来の計画で判定する
    static func attachableOrigins(tool: ToolInstance, rotation: Int, parcel: ParcelCoord,
                                  layout: FloorLayout, others: [ToolInstance],
                                  nodeId: String, lithoClass: LithoClass) -> Set<GridPoint> {
        var result = Set<GridPoint>()
        let n = boardSize
        guard FloorLayout.parcelSize == n, layout.parcels.contains(parcel),
              !FloorLayout.initialParcels.contains(parcel)
        else { return result }
        let reach = reachSets(layout: layout)
        let process = Catalog.model(id: tool.modelId)?.process
        let frame = parcelFrame(parcel, layout: layout, others: others, rails: layout.railIndex,
                                fromEntry: reach.fromEntry, toExit: reach.toExit,
                                process: process, nodeId: nodeId, lithoClass: lithoClass)
        guard frame.railMask == 0 else { return result }
        let ghostItem = placementMasks(size: FloorLayout.footprintSize(modelId: tool.modelId, rotation: 0))

        // 区画に収まり、実際に置ける原点（plan() が呼ばれる条件と同じ：FloorLayout.placed が通る）
        let size = FloorLayout.footprintSize(modelId: tool.modelId, rotation: rotation)
        guard size.width >= 1, size.depth >= 1, size.width <= n, size.depth <= n else { return result }
        var placements: [(tool: ToolInstance, mask: UInt64)] = []
        for y in 0...(n - size.depth) {
            for x in 0...(n - size.width) {
                let origin = GridPoint(x: frame.originX + x, y: frame.originY + y)
                guard let placed = layout.placed(tool, origin: origin, rotation: rotation, among: others)
                else { continue }
                placements.append((tool: placed, mask: frame.mask(of: layout.cells(of: placed))))
            }
        }
        guard !placements.isEmpty else { return result }

        guard let search = spineSearch(layout: layout, frame: frame, ghostItem: ghostItem) else {
            // 背骨が使えない区画：plan() と同じく従来の計画で判定する（原点ごと。共有できる部分は無い）
            for placement in placements {
                if basicPlan(tool: placement.tool, layout: layout, others: others,
                             nodeId: nodeId, lithoClass: lithoClass) != .notFound {
                    result.insert(placement.tool.origin)
                }
            }
            return result
        }

        // 検証する順に並べておく（全順序なので、原点ごとに絞り込んでから並べるのと同じ順になる）
        let sorted = search.protos.sorted { a, b in spineOrder(a, b) }
        let baseline = LayoutAnalysis.analyze(layout: layout, tools: others, nodeId: nodeId, lithoClass: lithoClass).problems
        var cellsCache: [Int: [RailCell]] = [:]
        for placement in placements {
            let allTools = others + [placement.tool]
            var validations = 0
            for (index, proto) in sorted.enumerated() {
                guard let fixed = spineFixedCapacity(proto, frame: frame, ghostMask: placement.mask),
                      fixed >= search.bestFree
                else { continue }
                let cells: [RailCell]
                if let cached = cellsCache[index] {
                    cells = cached
                } else {
                    cells = spineCells(proto, search: search, frame: frame, layout: layout)
                    cellsCache[index] = cells
                }
                // planSpine と同じ：そろっていない候補も検証の 1 回に数える
                if cells.count == proto.path.count + 1,
                   passesAnalysis(cells, layout: layout, allTools: allTools, tool: placement.tool, baseline: baseline,
                                  nodeId: nodeId, lithoClass: lithoClass) {
                    result.insert(placement.tool.origin)
                    break
                }
                validations += 1
                if validations >= maxValidations { break }
            }
        }
        return result
    }

    // MARK: 第2段c 仕上げ1：確定後のレイアウトから背骨の本線側／戻り側を再導出する

    /// 確定後のレイアウトから求めた背骨の戻り側のセル（描き分け用。spineSides の returns）
    static func spineReturnCells(in layout: FloorLayout) -> Set<GridPoint> {
        spineSides(in: layout).returns
    }

    /// 確定後のレイアウトから求めた背骨の本線側のセル（描き分け用。spineSides の main）
    static func spineMainCells(in layout: FloorLayout) -> Set<GridPoint> {
        spineSides(in: layout).main
    }

    /// 確定後のレイアウトから、背骨の本線側（lead＋輪の戻り以外）と戻り側（輪の戻りの辺＋tail）を再導出する。
    /// 初期フロア以外の購入済み区画ごとに、その区画内のレールだけで輪を探す。次が全部そろった区画だけを分類し、
    /// 1 つでも欠けたらその区画は分類しない（従来の描き方に落とす）：
    /// - 区画内に、周囲のセルが全てレールの長方形がちょうど 1 つあり、そのセルが 1 方向に順につながっている
    ///   （planSpine の輪は 1 本道なので、出口セル → 入口セルの 1 か所だけはつながらない。その切れ目で入口と出口が決まる）
    /// - 輪のセルは全て出口が 1 つの種類（直線・角・合流）で、輪に流れ込むレールは入口セルへの 1 本だけ
    /// - 入口の手前（lead）と出口の先（tail）が、区画を出るまで枝分かれも合流も無い 1 本道
    static func spineSides(in layout: FloorLayout) -> (main: Set<GridPoint>, returns: Set<GridPoint>) {
        var main = Set<GridPoint>()
        var returns = Set<GridPoint>()
        let n = boardSize
        guard FloorLayout.parcelSize == n else { return (main, returns) }
        let parcels = layout.parcels.subtracting(FloorLayout.initialParcels)
        guard !parcels.isEmpty else { return (main, returns) }

        // 買い足した区画ごとのレールの盤面
        var masks: [ParcelCoord: UInt64] = [:]
        for cell in layout.rails {
            let parcel = layout.parcel(of: cell.point)
            guard parcels.contains(parcel) else { continue }
            masks[parcel, default: 0] |= localBit(cell.point, originX: parcel.x * n, originY: parcel.y * n)
        }
        // 輪は最小でも 2×2＝4 セル
        let targets = masks.filter { $0.value.nonzeroBitCount >= 4 }
        guard !targets.isEmpty else { return (main, returns) }

        // 各セルへ流れ込むレールの数と、その 1 つ（RailGraph.exits と同じ進み方）
        let graph = RailGraph(layout: layout)
        var inflowCount: [GridPoint: Int] = [:]
        var inflowFrom: [GridPoint: GridPoint] = [:]
        for point in graph.cells.keys {
            for exit in graph.exits(of: point) {
                inflowCount[exit.to, default: 0] += 1
                inflowFrom[exit.to] = point
            }
        }
        for (parcel, mask) in targets {
            guard let sides = parcelSpineSides(parcel: parcel, railMask: mask, layout: layout, graph: graph,
                                               inflowCount: inflowCount, inflowFrom: inflowFrom)
            else { continue }
            main.formUnion(sides.main)
            returns.formUnion(sides.returns)
        }
        return (main, returns)
    }

    /// 区画 1 つぶんの再導出（spineSides の中身）。曖昧なら nil
    private static func parcelSpineSides(parcel: ParcelCoord, railMask: UInt64, layout: FloorLayout, graph: RailGraph,
                                         inflowCount: [GridPoint: Int], inflowFrom: [GridPoint: GridPoint])
        -> (main: Set<GridPoint>, returns: Set<GridPoint>)? {
        let n = boardSize
        let originX = parcel.x * n
        let originY = parcel.y * n
        func bitAt(_ x: Int, _ y: Int) -> UInt64 { UInt64(1) << UInt64(y * n + x) }

        // 周囲のセルが全てレールの長方形のうち、1 方向に順につながり、切れ目がちょうど 1 か所のもの
        var found: [GridPoint]?
        for y0 in 0..<(n - 1) {
            for y1 in (y0 + 1)..<n {
                for x0 in 0..<(n - 1) {
                    for x1 in (x0 + 1)..<n {
                        var ringMask: UInt64 = 0
                        for x in x0...x1 { ringMask |= bitAt(x, y0) | bitAt(x, y1) }
                        for y in y0...y1 { ringMask |= bitAt(x0, y) | bitAt(x1, y) }
                        guard ringMask & ~railMask == 0 else { continue }
                        // 輪（時計回り：上辺を東へ → 右辺を南へ → 下辺を西へ → 左辺を北へ）
                        var ring: [GridPoint] = []
                        for x in x0...x1 { ring.append(GridPoint(x: originX + x, y: originY + y0)) }
                        for y in (y0 + 1)...y1 { ring.append(GridPoint(x: originX + x1, y: originY + y)) }
                        for x in stride(from: x1 - 1, through: x0, by: -1) {
                            ring.append(GridPoint(x: originX + x, y: originY + y1))
                        }
                        for y in stride(from: y1 - 1, to: y0, by: -1) {
                            ring.append(GridPoint(x: originX + x0, y: originY + y))
                        }
                        let count = ring.count
                        for loop in [ring, Array(ring.reversed())] {
                            // 次のセルへ「出口 1 つで」進めない所が切れ目
                            var breaks = 0
                            var breakAt = -1
                            for i in 0..<count {
                                if singleExit(of: loop[i], graph: graph) != loop[(i + 1) % count] {
                                    breaks += 1
                                    breakAt = i
                                    if breaks > 1 { break }
                                }
                            }
                            guard breaks == 1 else { continue }
                            // 輪が 2 つ以上見つかる区画は分類しない
                            guard found == nil else { return nil }
                            found = Array(loop[(breakAt + 1)...]) + Array(loop[...breakAt])
                        }
                    }
                }
            }
        }
        guard let ring = found, let entry = ring.first, let exit = ring.last else { return nil }
        let ringSet = Set(ring)

        // 輪に流れ込むのは入口セルへの 1 本だけ（輪の中は前のセルからの 1 本だけ）
        for cell in ring {
            guard inflowCount[cell] == 1 else { return nil }
        }
        guard let source = inflowFrom[entry], !ringSet.contains(source) else { return nil }
        // 出口セルは輪の外のレールへ 1 方向だけ出る
        guard let afterExit = singleExit(of: exit, graph: graph), !ringSet.contains(afterExit) else { return nil }

        // lead：入口の手前を、区画を出るまで上流へたどる（枝分かれ・合流の無い 1 本道）
        var seen = ringSet
        var lead: [GridPoint] = []
        var cursor = source
        while layout.parcel(of: cursor) == parcel {
            guard !seen.contains(cursor), singleExit(of: cursor, graph: graph) != nil,
                  inflowCount[cursor] == 1, let previous = inflowFrom[cursor]
            else { return nil }
            seen.insert(cursor)
            lead.append(cursor)
            cursor = previous
        }
        // tail：出口の先を、区画を出るまで下流へたどる（同じく 1 本道）
        var tail: [GridPoint] = []
        cursor = afterExit
        while layout.parcel(of: cursor) == parcel {
            guard !seen.contains(cursor), inflowCount[cursor] == 1,
                  let next = singleExit(of: cursor, graph: graph)
            else { return nil }
            seen.insert(cursor)
            tail.append(cursor)
            cursor = next
        }

        let returns = spineReturnPoints(ring: ring, tail: tail)
        var main = Set(lead)
        for cell in ring where !returns.contains(cell) { main.insert(cell) }
        return (main, returns)
    }

    /// 出口が 1 つの種類（直線・角・合流）のセルで、実際に進める先がちょうど 1 つなら、その先
    private static func singleExit(of point: GridPoint, graph: RailGraph) -> GridPoint? {
        guard let cell = graph.cells[point],
              cell.kind == .straight || cell.kind == .corner || cell.kind == .merge
        else { return nil }
        let exits = graph.exits(of: point)
        guard exits.count == 1 else { return nil }
        return exits[0].to
    }

    // MARK: U5 次工程アシスト

    /// ルートの工程順で process の次の工程（⑦PKG などルートの最後なら nil）
    static func nextProcess(after process: ProcessType, ranks: [ProcessType: Int]) -> ProcessType? {
        guard let rank = ranks[process] else { return nil }
        return ranks.first(where: { $0.value == rank + 1 })?.key
    }

    static func nextProcess(after process: ProcessType, state: GameState) -> ProcessType? {
        nextProcess(after: process, ranks: stepRanks(state: state))
    }

    /// 工程順バッジと同じ順位（FloorDrawData と同じ求め方）
    static func stepRanks(state: GameState) -> [ProcessType: Int] {
        RouteStepOrder.ranks(node: Engine.currentNode(state: state), lithoClass: Engine.topLithoClass(state: state))
    }

    /// 「次工程」の既定機種（§4.2）：その工程で設置台数が最も多い機種、無ければその工程で買える最安の機種。
    /// ロック中の機種は除く。どれも買えなければロックされていない最安（確定ボタン側で資金不足として止まる）
    static func defaultModelId(state: GameState, process: ProcessType) -> String? {
        let models = Catalog.models(for: process).filter { Engine.lockReasons(model: $0, state: state).isEmpty }
        guard !models.isEmpty else { return nil }
        var counts: [String: Int] = [:]
        for tool in Engine.installedTools(state: state) {
            counts[tool.modelId, default: 0] += 1
        }
        var mostInstalled: (id: String, count: Int)?
        for model in models {
            let count = counts[model.id] ?? 0
            if count > 0 && count > (mostInstalled?.count ?? 0) {
                mostInstalled = (model.id, count)
            }
        }
        if let mostInstalled { return mostInstalled.id }
        let priced = models.map { (id: $0.id, price: Engine.purchasePriceYen(state: state, model: $0)) }
        if let cheapest = priced
            .filter({ Engine.buyBlockReason(state: state, modelId: $0.id) == nil })
            .min(by: { $0.price < $1.price }) {
            return cheapest.id
        }
        return priced.min(by: { $0.price < $1.price })?.id
    }

    /// ゴーストの初期位置の候補（§4.2・§6 U5）。
    /// 起点は fromToolId の装置のポート、無ければ 1 つ前の工程（順位 −1）の装置のポート、それも無ければ投入口のポート。
    /// 起点から RailGraph.exits で下流へ測った距離が最も短いポートを持つ「つながる空き」を返す（同点は y → x → 回転 0/90）。
    /// つながる空きが無ければ、起点に近い置ける空きから順に planDetour を試し、迂回が付く最初の位置を返す。
    /// どちらも無ければ nil（呼び出し側は今までどおり画面中央に出す）
    static func suggestedPlacement(state: GameState, tool: ToolInstance, fromToolId: UUID?) -> PlacementSuggestion? {
        guard let layout = state.fab.layout, let model = Catalog.model(id: tool.modelId) else { return nil }
        let others = Engine.installedTools(state: state).filter { $0.id != tool.id }
        let graph = RailGraph(layout: layout)
        let ranks = stepRanks(state: state)
        let lithoClass = Engine.topLithoClass(state: state) ?? .duvDry
        let nodeId = state.fab.currentNodeId

        // 起点のポートと、迂回候補を近い順に並べるための目印
        var sources: [GridPoint] = []
        var anchor: GridPoint?
        if let fromToolId, let from = others.first(where: { $0.id == fromToolId }) {
            sources = graph.portCells(footprint: layout.cells(of: from))
            anchor = from.origin
        } else if let rank = ranks[model.process], rank > 1 {
            let upstream = others.filter { other in
                Catalog.model(id: other.modelId).flatMap { ranks[$0.process] } == rank - 1
            }
            for other in upstream {
                sources += graph.portCells(footprint: layout.cells(of: other))
            }
            anchor = upstream.first?.origin
        }
        if sources.isEmpty {
            sources = graph.portCells(footprint: layout.entryCells())
        }
        let anchorPoint = anchor ?? layout.entry.origin
        let distance = downstreamDistances(graph: graph, from: sources)

        // 入口側・出口側の到達（Engine.autoPlaceOrigin と同じ考え方。ストッカー経由も可）
        let stockerPorts = graph.portCells(footprint: layout.stockerCells())
        let fromEntry = graph.reachableCells(from: graph.portCells(footprint: layout.entryCells()) + stockerPorts)
        let toExit = cellsReaching(Set(graph.portCells(footprint: layout.shippingCells()) + stockerPorts), graph: graph)

        // 置けるかの判定（toolPlacementError と同じ 4 条件）を速くするため、占有を先に集める
        var occupied = layout.facilityCells()
        for other in others {
            occupied.formUnion(layout.cells(of: other))
        }
        let railPoints = Set(graph.cells.keys)
        let width = ((layout.parcels.map { $0.x }.max() ?? 0) + 1) * FloorLayout.parcelSize
        let height = ((layout.parcels.map { $0.y }.max() ?? 0) + 1) * FloorLayout.parcelSize

        // 第2段b：買い足した区画では plan と同じ判定をかける（未開区画は背骨の計画に任せ、
        // レールのある区画では収容力を落とす位置を候補にしない）。盤面は区画ごとに 1 回だけ作る
        var frames: [ParcelCoord: ParcelFrame] = [:]
        let ghostItem = placementMasks(size: FloorLayout.footprintSize(modelId: tool.modelId, rotation: 0))

        var best: (origin: GridPoint, rotation: Int, score: Int)?
        var detourCandidates: [(origin: GridPoint, rotation: Int, distance: Int)] = []
        for y in 0..<height {
            for x in 0..<width {
                let origin = GridPoint(x: x, y: y)
                for rotation in [0, 90] {
                    let size = FloorLayout.footprintSize(modelId: tool.modelId, rotation: rotation)
                    let footprint = FloorLayout.cells(origin: origin, size: size)
                    guard footprint.allSatisfy({ layout.isPurchased(cell: $0) && !occupied.contains($0)
                                                    && !railPoints.contains($0) })
                    else { continue }
                    let ports = graph.portCells(footprint: footprint)
                    if ports.contains(where: { fromEntry.contains($0) }) && ports.contains(where: { toExit.contains($0) }) {
                        if let parcel = managedParcel(of: footprint, layout: layout) {
                            let frame: ParcelFrame
                            if let cached = frames[parcel] {
                                frame = cached
                            } else {
                                frame = parcelFrame(parcel, layout: layout, others: others, rails: graph.cells,
                                                    fromEntry: fromEntry, toExit: toExit,
                                                    process: model.process, nodeId: nodeId, lithoClass: lithoClass)
                                frames[parcel] = frame
                            }
                            // 未開区画のつながる位置（既存レールへの出入口の脇）と、収容力を落とす位置は候補にしない
                            guard frame.railMask != 0,
                                  keepsCapacity(before: frame, after: frame, ghostMask: frame.mask(of: footprint),
                                                ghostItem: ghostItem)
                            else { continue }
                        }
                        let score = ports.compactMap { distance[$0] }.min() ?? Int.max / 2
                        if best == nil || score < best!.score {
                            best = (origin, rotation, score)
                        }
                    } else {
                        let d = abs(origin.x - anchorPoint.x) + abs(origin.y - anchorPoint.y)
                        detourCandidates.append((origin, rotation, d))
                    }
                }
            }
        }
        if let best, layout.placed(tool, origin: best.origin, rotation: best.rotation, among: others) != nil {
            return PlacementSuggestion(origin: best.origin, rotation: best.rotation, needsDetour: false)
        }

        // つながる空きが無い：起点に近い順に迂回レールを試す
        detourCandidates.sort { a, b in
            if a.distance != b.distance { return a.distance < b.distance }
            if a.origin.y != b.origin.y { return a.origin.y < b.origin.y }
            if a.origin.x != b.origin.x { return a.origin.x < b.origin.x }
            return a.rotation < b.rotation
        }
        for candidate in detourCandidates.prefix(maxDetourCandidates) {
            guard let placed = layout.placed(tool, origin: candidate.origin, rotation: candidate.rotation, among: others)
            else { continue }
            // plan を通す（買い足した区画では背骨の計画と収容力の判定が効く。それ以外は従来の迂回と同じ）
            switch plan(tool: placed, layout: layout, others: others, nodeId: nodeId, lithoClass: lithoClass) {
            case .planned:
                return PlacementSuggestion(origin: candidate.origin, rotation: candidate.rotation, needsDetour: true)
            case .notNeeded:
                return PlacementSuggestion(origin: candidate.origin, rotation: candidate.rotation, needsDetour: false)
            case .notFound:
                continue
            }
        }
        return nil
    }

    /// starts（レールのあるもの）から RailGraph.exits で下流へ測った距離（始点は 0）
    static func downstreamDistances(graph: RailGraph, from starts: [GridPoint]) -> [GridPoint: Int] {
        var distance: [GridPoint: Int] = [:]
        var queue: [GridPoint] = []
        for start in starts where graph.cells[start] != nil && distance[start] == nil {
            distance[start] = 0
            queue.append(start)
        }
        var head = 0
        while head < queue.count {
            let point = queue[head]
            head += 1
            let next = (distance[point] ?? 0) + 1
            for exit in graph.exits(of: point) where distance[exit.to] == nil {
                distance[exit.to] = next
                queue.append(exit.to)
            }
        }
        return distance
    }

    /// goals（レールのあるもの）へ辿り着けるセルの集合（goals を含む）。RailGraph.exits を逆にたどる
    static func cellsReaching(_ goals: Set<GridPoint>, graph: RailGraph) -> Set<GridPoint> {
        var predecessors: [GridPoint: [GridPoint]] = [:]
        for point in graph.cells.keys {
            for exit in graph.exits(of: point) {
                predecessors[exit.to, default: []].append(point)
            }
        }
        var visited = Set<GridPoint>()
        var queue: [GridPoint] = []
        for goal in goals where graph.cells[goal] != nil {
            visited.insert(goal)
            queue.append(goal)
        }
        var head = 0
        while head < queue.count {
            let point = queue[head]
            head += 1
            for previous in predecessors[point] ?? [] where !visited.contains(previous) {
                visited.insert(previous)
                queue.append(previous)
            }
        }
        return visited
    }
}

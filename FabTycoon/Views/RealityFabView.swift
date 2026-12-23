import SwiftUI
import RealityKit
import UIKit

// MARK: - RealityKit 段1スパイク（表示のみ）
// 計画正本 design/v2-ios-rebuild-plan-2026-12-23.md の段1。
// 部品の寸法・色・配置は design/v2-threejs-prototype.html から移植（同じ単位系：1 ユニット = 1 m）。
// ゲーム状態・経済・セーブには触らない。装置は固定配置（実装記録 design/v2-realitykit-stage1-log.md）。

@available(iOS 18.0, *)
struct RealityFabView: View {
    @State private var stage = RealityFabStage()
    @State private var lastDrag: CGSize = .zero
    @State private var pinchStartZoom: Float?

    var body: some View {
        GeometryReader { geo in
            RealityView { content in
                content.camera = .virtual
                stage.build(content: &content)
                stage.setViewSize(geo.size)
            }
            .onAppear { stage.setViewSize(geo.size) }
            .onChange(of: geo.size) { _, size in stage.setViewSize(size) }
            .gesture(
                DragGesture(minimumDistance: 4)
                    .onChanged { value in
                        let dx = value.translation.width - lastDrag.width
                        let dy = value.translation.height - lastDrag.height
                        lastDrag = value.translation
                        stage.pan(dx: Float(dx), dy: Float(dy))
                    }
                    .onEnded { _ in lastDrag = .zero }
            )
            .simultaneousGesture(
                MagnifyGesture()
                    .onChanged { value in
                        if pinchStartZoom == nil { pinchStartZoom = stage.zoom }
                        stage.setZoom((pinchStartZoom ?? 1) * Float(value.magnification))
                    }
                    .onEnded { _ in pinchStartZoom = nil }
            )
        }
        .background(Color(uiColor: RFPalette.floor))
    }
}

// MARK: - 色（白磁・黒開口・シアン・琥珀・淡ミント床＋信号灯）

enum RFPalette {
    static let white = rgb(0xF7F9F8)
    static let white2 = rgb(0xE1E8EA)
    static let grey = rgb(0xB8C3C8)
    static let black = rgb(0x1C2428)
    static let dark = rgb(0x2E373E)
    static let cyan = rgb(0x35C4DC)
    static let amber = rgb(0xF5A623)
    static let amberD = rgb(0xC77D0E)
    static let red = rgb(0x8C3B37)
    static let yellow = rgb(0x9C8A45)
    static let green = rgb(0x37E07E)
    static let floor = rgb(0xE8F2F0)
    static let gridLine = rgb(0xCDE2DC)
    static let dot = rgb(0xC2D4D0)
    static let skin = rgb(0xF3D5BD)

    static func rgb(_ hex: UInt32) -> UIColor {
        UIColor(red: CGFloat((hex >> 16) & 0xFF) / 255,
                green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255,
                alpha: 1)
    }
}

// MARK: - 幾何の定数（試作と同じ）

private enum RFGeo {
    static let sqrt2: Float = 1.41421356
    /// 等角カメラ：方位45度・俯角52度
    static let elevation: Float = 52 * .pi / 180
    static let camDir: SIMD3<Float> = normalize(SIMD3<Float>(1, tan(52 * Float.pi / 180) * 1.41421356, 1))
    /// 影は画面右へ落ちる（光の来る向き）
    static let sunDir: SIMD3<Float> = normalize(SIMD3<Float>(-0.45, 0.88, 0.15))
    static let camDistance: Float = 40

    /// 画面座標 u=画面右（世界(1,0,-1)/√2）、v=画面上＝奥（世界(-1,0,-1)/√2）
    static func uv2w(_ u: Float, _ v: Float, y: Float = 0) -> SIMD3<Float> {
        SIMD3<Float>((u - v) / sqrt2, y, (-u - v) / sqrt2)
    }

    /// -Z を forward に向ける回転（カメラ・平行光の向き）
    static func look(forward f: SIMD3<Float>, up: SIMD3<Float> = [0, 1, 0]) -> simd_quatf {
        let z = normalize(-f)
        let x = normalize(cross(up, z))
        let y = cross(z, x)
        return simd_quatf(simd_float3x3(columns: (x, y, z)))
    }

    static func yaw(_ a: Float) -> simd_quatf { simd_quatf(angle: a, axis: [0, 1, 0]) }

    static func ease(_ x: Float) -> Float {
        x < 0.5 ? 2 * x * x : 1 - pow(-2 * x + 2, 2) / 2
    }
}

// MARK: - シーン本体

@available(iOS 18.0, *)
@MainActor
final class RealityFabStage {
    private let root = Entity()
    private let cameraEntity = Entity()
    private var camera = OrthographicCameraComponent()
    private let kit = RFKit()
    private var built = false
    private var updateSubscription: EventSubscription?

    private var viewSize = CGSize(width: 390, height: 844)
    private(set) var zoom: Float = 1
    private static let zoomRange: ClosedRange<Float> = 0.5...2.4
    /// 注視点（画面座標 u/v）。試作の初期値 uv2w(0, 1.8)
    private var camU: Float = 0
    private var camV: Float = 1.8
    private static let uRange: ClosedRange<Float> = -12...12
    private static let vRange: ClosedRange<Float> = -12...16

    private var time: Float = 0
    private var vehicles: [RFVehicle] = []
    private var operators: [RFOperator] = []

    // OHT レール（試作の上辺 1 本だけを直線で）
    private static let railY: Float = 8.4
    private static let railV: Float = 6.5
    private static let railU: ClosedRange<Float> = -9.5...9.5

    func build(content: inout RealityViewCameraContent) {
        content.add(root)
        guard !built else { return }
        built = true

        camera.near = 0.5
        camera.far = 160
        cameraEntity.components.set(camera)
        root.addChild(cameraEntity)
        placeCamera()

        addLights()
        addFloor()
        addDevices()
        addRail()
        addOperators()

        updateSubscription = content.subscribe(to: SceneEvents.Update.self) { [weak self] event in
            let dt = Float(min(event.deltaTime, 1.0 / 20.0))
            MainActor.assumeIsolated {
                self?.tick(dt)
            }
        }
    }

    // MARK: カメラ

    func setViewSize(_ size: CGSize) {
        guard size.width > 1, size.height > 1 else { return }
        viewSize = size
        applyScale()
    }

    func setZoom(_ z: Float) {
        zoom = min(max(z, Self.zoomRange.lowerBound), Self.zoomRange.upperBound)
        applyScale()
    }

    /// 指の下の床が指についてくるように注視点を動かす（dx/dy はポイント）
    func pan(dx: Float, dy: Float) {
        let ppu = Float(viewSize.height) / max(0.01, camera.scale)
        guard ppu > 0 else { return }
        camU -= dx / ppu
        camV += dy / (ppu * sin(RFGeo.elevation))
        camU = min(max(camU, Self.uRange.lowerBound), Self.uRange.upperBound)
        camV = min(max(camV, Self.vRange.lowerBound), Self.vRange.upperBound)
        placeCamera()
    }

    /// 縦持ちは横幅 10.5 ユニット、横持ちは高さ 15 ユニット（試作の resize と同じ基準）。
    /// OrthographicCameraComponent.scale は「縦方向の見える範囲（m）」として扱う（実機で要確認、ログ参照）
    private func applyScale() {
        let w = Float(viewSize.width), h = Float(viewSize.height)
        let baseHeight: Float = h >= w ? 10.5 * h / w : 15
        camera.scale = baseHeight / zoom
        cameraEntity.components.set(camera)
    }

    private func placeCamera() {
        let target = RFGeo.uv2w(camU, camV)
        cameraEntity.position = target + RFGeo.camDir * RFGeo.camDistance
        cameraEntity.orientation = RFGeo.look(forward: -RFGeo.camDir)
    }

    // MARK: 光

    private func addLights() {
        // 主光 1 灯（影つき）。影の範囲はカメラからの距離で効くので、カメラ距離＋装置群の奥行きを覆う
        let sun = DirectionalLight()
        sun.light.color = .white
        sun.light.intensity = 2600
        sun.shadow = DirectionalLightComponent.Shadow(maximumDistance: 70, depthBias: 1.5)
        sun.orientation = RFGeo.look(forward: -RFGeo.sunDir)
        root.addChild(sun)

        // 環境光の代わり：影なしの弱い補助光 2 灯で暗部を持ち上げる（上から・左手前から）
        let sky = DirectionalLight()
        sky.light.color = .white
        sky.light.intensity = 900
        sky.orientation = RFGeo.look(forward: normalize(SIMD3<Float>(0.15, -1, -0.1)))
        root.addChild(sky)

        let fill = DirectionalLight()
        fill.light.color = UIColor(red: 0.92, green: 0.97, blue: 0.97, alpha: 1)
        fill.light.intensity = 700
        fill.orientation = RFGeo.look(forward: normalize(SIMD3<Float>(-0.35, -0.5, -1)))
        root.addChild(fill)
    }

    // MARK: 床（淡ミント＋薄いグリッド＋穴あきドット）

    private func addFloor() {
        let size: Float = 140
        let floor = ModelEntity(mesh: .generatePlane(width: size, depth: size), materials: [RFKit.lit(RFPalette.floor)])
        root.addChild(floor)
        // グリッド線とドットはそれぞれ 1 メッシュにまとめる（エンティティ数を増やさない）
        let grid = ModelEntity(mesh: kit.floorGridMesh(extent: 60, tile: 2.2, width: 0.035),
                               materials: [RFKit.lit(RFPalette.gridLine)])
        grid.position.y = 0.004
        root.addChild(grid)
        let dots = ModelEntity(mesh: kit.floorDotMesh(extent: 30, tile: 2.2, perTile: 4, radius: 0.04),
                               materials: [RFKit.lit(RFPalette.dot)])
        dots.position.y = 0.006
        root.addChild(dots)
    }

    // MARK: 装置（固定配置。試作の DEFS の u/v を流用し、3 機種を 5 台に）

    private func addDevices() {
        let defs: [(Entity, Float, Float)] = [
            (kit.buildCluster(etch: false), -4.3, 8.6),   // 成膜クラスタ
            (kit.buildLitho(), 4.0, 7.2),                 // 露光スキャナ
            (kit.buildImplant(), -0.5, 0.6),              // 注入ビームライン
            (kit.buildCluster(etch: true), -4.6, -6.6),   // 同じクラスタツールの背高版（画面端で切れる位置）
            (kit.buildLitho(), 4.3, -6.2),                // 露光 2 台目（画面端で切れる位置）
        ]
        for (entity, u, v) in defs {
            entity.position = RFGeo.uv2w(u, v)
            root.addChild(entity)
        }
    }

    // MARK: OHT（直線レール＋支柱＋カプセル車両 3 台）

    private func addRail() {
        let y = Self.railY, v = Self.railV
        let a = RFGeo.uv2w(Self.railU.lowerBound, v, y: y)
        let b = RFGeo.uv2w(Self.railU.upperBound, v, y: y)
        let len = simd_length(b - a)
        let railYaw = RFGeo.yaw(3 * .pi / 4) // ローカル +Z をレール方向 (1,0,-1)/√2 へ

        let rail = ModelEntity(mesh: kit.boxMesh(0.11, 0.11, len, 0.04), materials: [kit.black])
        rail.position = (a + b) / 2
        rail.orientation = railYaw
        root.addChild(rail)
        // 外側（奥）に沿う琥珀のストライプ
        let outward = RFGeo.uv2w(0, 0.1)
        let strip = ModelEntity(mesh: kit.boxMesh(0.06, 0.06, len, 0.02), materials: [UnlitMaterial(color: RFPalette.amber)])
        strip.position = (a + b) / 2 + outward + SIMD3<Float>(0, -0.02, 0)
        strip.orientation = railYaw
        root.addChild(strip)

        // 支柱：レールの外側 0.9 に立て、頭の腕でレールを上から吊る
        for u: Float in [-8.8, -0.6, 8.8] {
            let base = RFGeo.uv2w(u, v + 0.9)
            let at = RFGeo.uv2w(u, v)
            let p = Entity()
            kit.cyl(p, 0.26, 0.28, 0.07, base.x, 0, base.z, kit.black, seg: 20)
            kit.cyl(p, 0.06, 0.06, y + 0.12, base.x, 0, base.z, kit.black, seg: 10)
            kit.cyl(p, 0.1, 0.1, 0.08, base.x, y + 0.1, base.z, kit.dark, seg: 12)
            let dx = at.x - base.x, dz = at.z - base.z
            let armLen = (dx * dx + dz * dz).squareRoot()
            let arm = ModelEntity(mesh: kit.boxMesh(armLen, 0.07, 0.09, 0.01), materials: [kit.black])
            arm.position = SIMD3<Float>((at.x + base.x) / 2, y + 0.09 + 0.035, (at.z + base.z) / 2)
            arm.orientation = RFGeo.yaw(-atan2(dz, dx))
            p.addChild(arm)
            root.addChild(p)
        }

        // 車両 3 台：それぞれ自分の区間を往復し、端で FOUP を少し降ろして上げる
        let segments: [(Float, Float, Float)] = [(-8.6, -3.4, 0), (-2.6, 2.6, 1.7), (3.4, 8.6, 3.1)]
        for (u0, u1, phase) in segments {
            let vh = kit.makeVehicle()
            vh.root.orientation = railYaw
            root.addChild(vh.root)
            vehicles.append(RFVehicle(root: vh.root, hoist: vh.hoist, belts: vh.belts, u0: u0, u1: u1, phase: phase))
        }
    }

    // MARK: オペレータ（うさぎ耳つき白スーツ）

    private func addOperators() {
        // 試作 operators の depo と implant を流用（装置の保存位置からの世界オフセット x/z）
        let specs: [(Float, Float, SIMD2<Float>, SIMD2<Float>, Float)] = [
            (-4.3, 8.6, [-2.6, 3.7], [-0.2, 3.7], 0),
            (-0.5, 0.6, [-3.6, 1.9], [-1.2, 1.9], 0.7),
        ]
        for (u, v, a, b, pause) in specs {
            let home = RFGeo.uv2w(u, v)
            let (g, body) = kit.makeOperator()
            let pa = home + SIMD3<Float>(a.x, 0, a.y)
            let pb = home + SIMD3<Float>(b.x, 0, b.y)
            g.position = pa
            root.addChild(g)
            operators.append(RFOperator(root: g, body: body, points: [pa, pb], leg: 1, pause: pause,
                                        phase: Float.random(in: 0...6), heading: 0))
        }
    }

    // MARK: 毎フレーム

    private func tick(_ dt: Float) {
        guard dt > 0 else { return }
        time += dt
        kit.updateLamps(time: time)
        for i in vehicles.indices { updateVehicle(&vehicles[i]) }
        for i in operators.indices { updateOperator(&operators[i], dt: dt) }
    }

    private func updateVehicle(_ v: inout RFVehicle) {
        let tMove: Float = 2.6, tDip: Float = 2.4
        let period = 2 * (tMove + tDip)
        let c = (time + v.phase).truncatingRemainder(dividingBy: period)
        var s: Float = 0
        var dip: Float = 0
        func dipCurve(_ x: Float) -> Float { 0.5 - 0.5 * cos(2 * .pi * x) }
        if c < tMove {
            s = RFGeo.ease(c / tMove)
        } else if c < tMove + tDip {
            s = 1; dip = dipCurve((c - tMove) / tDip)
        } else if c < 2 * tMove + tDip {
            s = 1 - RFGeo.ease((c - tMove - tDip) / tMove)
        } else {
            s = 0; dip = dipCurve((c - 2 * tMove - tDip) / tDip)
        }
        let u = v.u0 + (v.u1 - v.u0) * s
        v.root.position = RFGeo.uv2w(u, Self.railV, y: Self.railY)
        // グリッパの高さ：定位置（車両の底）から最大 2.2 下げる
        let hoistY = RFVehicleGeo.hoistHome - 2.2 * dip
        v.hoist.position = SIMD3<Float>(0, hoistY, 0)
        let top = RFVehicleGeo.hoistHome + 0.03
        let len = top - hoistY
        for belt in v.belts {
            belt.isEnabled = len > 0.06
            belt.position.y = (top + hoistY) / 2
            belt.scale = SIMD3<Float>(1, max(0.001, len), 1)
        }
    }

    private func updateOperator(_ o: inout RFOperator, dt: Float) {
        let target = o.points[o.leg]
        var d = target - o.root.position
        d.y = 0
        let dist = simd_length(d)
        if o.pause > 0 {
            o.pause -= dt
            o.body.position.y *= 0.8
            return
        }
        if dist < 0.05 {
            o.leg ^= 1
            o.pause = 1 + Float.random(in: 0...2.2)
            return
        }
        let speed: Float = 0.85
        o.root.position += d / dist * min(dist, speed * dt)
        let want = atan2(d.x, d.z)
        var dy = want - o.heading
        dy = atan2(sin(dy), cos(dy))
        o.heading += dy * min(1, dt * 10)
        o.root.orientation = RFGeo.yaw(o.heading)
        o.phase += dt * 9
        o.body.position.y = abs(sin(o.phase)) * 0.07
        o.body.orientation = simd_quatf(angle: sin(o.phase) * 0.06, axis: [0, 0, 1])
    }
}

private struct RFVehicle {
    let root: Entity
    let hoist: Entity
    let belts: [ModelEntity]
    let u0: Float
    let u1: Float
    let phase: Float
}

private struct RFOperator {
    let root: Entity
    let body: Entity
    let points: [SIMD3<Float>]
    var leg: Int
    var pause: Float
    var phase: Float
    var heading: Float
}

private enum RFVehicleGeo {
    /// 車両の拡大率（試作 VS）
    static let scale: Float = 1.5
    /// グリッパの定位置（車両原点＝レールからの高さ差）
    static let hoistHome: Float = -1.02 * 1.5
    /// OHT が吊る FOUP の拡大率（試作 FOUP_S）
    static let foupScale: Float = 1.35
}

// MARK: - 部品工場（メッシュはキャッシュ、材質は共有）

@available(iOS 18.0, *)
@MainActor
final class RFKit {
    private var meshes: [String: MeshResource] = [:]
    private var lamps: [(entity: ModelEntity, phase: Float)] = []

    let white = RFKit.lit(RFPalette.white)
    let white2 = RFKit.lit(RFPalette.white2)
    let grey = RFKit.lit(RFPalette.grey)
    let black = RFKit.lit(RFPalette.black)
    let dark = RFKit.lit(RFPalette.dark)
    let amber = RFKit.lit(RFPalette.amber)
    let amberD = RFKit.lit(RFPalette.amberD)
    let red = RFKit.lit(RFPalette.red)
    let yellow = RFKit.lit(RFPalette.yellow)
    /// 状態画面のシアンは無照明（アイコン感）
    let screen = UnlitMaterial(color: RFPalette.cyan)
    let skin = UnlitMaterial(color: RFPalette.skin)

    static let foupHeight: Float = 0.62
    static let portHeight: Float = 0.78

    /// 艶を抑えたフラット寄りの材質
    static func lit(_ color: UIColor) -> SimpleMaterial {
        SimpleMaterial(color: color, roughness: 0.92, isMetallic: false)
    }

    // MARK: メッシュ

    func boxMesh(_ w: Float, _ h: Float, _ d: Float, _ r: Float) -> MeshResource {
        let rr = max(0, min(r, w / 2, h / 2, d / 2) * 0.98)
        let key = "box:\(w):\(h):\(d):\(rr)"
        if let m = meshes[key] { return m }
        let m = MeshResource.generateBox(size: SIMD3<Float>(w, h, d), cornerRadius: rr)
        meshes[key] = m
        return m
    }

    private func cylinderMesh(radius r: Float, height h: Float) -> MeshResource {
        let key = "cyl:\(r):\(h)"
        if let m = meshes[key] { return m }
        let m = MeshResource.generateCylinder(height: h, radius: r)
        meshes[key] = m
        return m
    }

    private func planeMesh(_ w: Float, _ h: Float) -> MeshResource {
        let key = "plane:\(w):\(h)"
        if let m = meshes[key] { return m }
        let m = MeshResource.generatePlane(width: w, height: h)
        meshes[key] = m
        return m
    }

    /// 角柱・円錐台（六角の搬送室、すぼまった肩など）。中心原点、軸は Y。
    /// 巻き方向の取り違えに備え、各三角形を表裏 2 通りの巻きで入れる（閉じた立体なので見える方だけ描かれる）
    func prismMesh(sides n: Int, rTop: Float, rBottom: Float, height h: Float, angle0: Float = 0) -> MeshResource {
        let key = "prism:\(n):\(rTop):\(rBottom):\(h):\(angle0)"
        if let m = meshes[key] { return m }
        var b = RFMeshBuilder()
        let hh = h / 2
        let ct = SIMD3<Float>(0, hh, 0), cb = SIMD3<Float>(0, -hh, 0)
        for i in 0..<n {
            let a0 = angle0 + Float(i) * 2 * .pi / Float(n)
            let a1 = angle0 + Float(i + 1) * 2 * .pi / Float(n)
            let b0 = SIMD3<Float>(rBottom * cos(a0), -hh, rBottom * sin(a0))
            let b1 = SIMD3<Float>(rBottom * cos(a1), -hh, rBottom * sin(a1))
            let t0 = SIMD3<Float>(rTop * cos(a0), hh, rTop * sin(a0))
            let t1 = SIMD3<Float>(rTop * cos(a1), hh, rTop * sin(a1))
            let mid = (a0 + a1) / 2
            let slope = (rBottom - rTop) / max(h, 0.0001)
            let sideN = normalize(SIMD3<Float>(cos(mid), slope, sin(mid)))
            b.quad(b0, t0, t1, b1, normal: sideN)
            if rTop > 0 { b.tri(ct, t1, t0, normal: [0, 1, 0]) }
            if rBottom > 0 { b.tri(cb, b0, b1, normal: [0, -1, 0]) }
        }
        let m = b.mesh(name: key) ?? boxMesh(rBottom, h, rBottom, 0)
        meshes[key] = m
        return m
    }

    /// 床のグリッド線（世界軸に沿う細い帯。等角カメラではひし形に見える）
    func floorGridMesh(extent: Float, tile: Float, width: Float) -> MeshResource {
        var b = RFMeshBuilder()
        let n = Int(extent / tile)
        let e = Float(n) * tile
        let hw = width / 2
        for i in -n...n {
            let c = Float(i) * tile
            // X 方向の線（z = c）と Z 方向の線（x = c）
            b.quad([-e, 0, c - hw], [-e, 0, c + hw], [e, 0, c + hw], [e, 0, c - hw], normal: [0, 1, 0])
            b.quad([c - hw, 0, -e], [c + hw, 0, -e], [c + hw, 0, e], [c - hw, 0, e], normal: [0, 1, 0])
        }
        return b.mesh(name: "floorGrid") ?? MeshResource.generatePlane(width: 0.01, depth: 0.01)
    }

    /// 穴あきタイルのドット（小さな六角円盤の繰り返しを 1 メッシュに）
    func floorDotMesh(extent: Float, tile: Float, perTile: Int, radius: Float) -> MeshResource {
        var b = RFMeshBuilder()
        let step = tile / Float(perTile)
        let n = Int(extent / step)
        for i in -n..<n {
            for j in -n..<n {
                let cx = (Float(i) + 0.5) * step, cz = (Float(j) + 0.5) * step
                b.hexDisc(center: [cx, 0, cz], radius: radius)
            }
        }
        return b.mesh(name: "floorDots") ?? MeshResource.generatePlane(width: 0.01, depth: 0.01)
    }

    // MARK: 部品（y は底面の高さ。試作の B / Cy / panelZ / panelX と同じ引数順）

    @discardableResult
    func box(_ g: Entity, _ w: Float, _ h: Float, _ d: Float, _ x: Float, _ y: Float, _ z: Float,
             _ m: RealityKit.Material, _ r: Float = 0.12) -> ModelEntity {
        let e = ModelEntity(mesh: boxMesh(w, h, d, r), materials: [m])
        e.position = SIMD3<Float>(x, y + h / 2, z)
        g.addChild(e)
        return e
    }

    /// 円筒。上下の半径が同じで分割が多いものは generateCylinder、それ以外（六角・円錐台）は自前の角柱
    @discardableResult
    func cyl(_ g: Entity, _ rt: Float, _ rb: Float, _ h: Float, _ x: Float, _ y: Float, _ z: Float,
             _ m: RealityKit.Material, seg: Int = 24, angle0: Float = 0) -> ModelEntity {
        let mesh: MeshResource
        if rt == rb && seg >= 10 {
            mesh = cylinderMesh(radius: rt, height: h)
        } else {
            mesh = prismMesh(sides: seg, rTop: rt, rBottom: rb, height: h, angle0: angle0)
        }
        let e = ModelEntity(mesh: mesh, materials: [m])
        e.position = SIMD3<Float>(x, y + h / 2, z)
        g.addChild(e)
        return e
    }

    /// +Z 面（左手前の面）に貼る板
    @discardableResult
    func panelZ(_ g: Entity, _ w: Float, _ h: Float, _ x: Float, _ y: Float, _ z: Float,
                _ m: RealityKit.Material) -> ModelEntity {
        let e = ModelEntity(mesh: planeMesh(w, h), materials: [m])
        e.position = SIMD3<Float>(x, y + h / 2, z + 0.012)
        g.addChild(e)
        return e
    }

    /// +X 面（右手前の面）に貼る板
    @discardableResult
    func panelX(_ g: Entity, _ w: Float, _ h: Float, _ x: Float, _ y: Float, _ z: Float,
                _ m: RealityKit.Material) -> ModelEntity {
        let e = ModelEntity(mesh: planeMesh(w, h), materials: [m])
        e.orientation = RFGeo.yaw(.pi / 2)
        e.position = SIMD3<Float>(x + 0.012, y + h / 2, z)
        g.addChild(e)
        return e
    }

    func screenZ(_ g: Entity, _ w: Float, _ h: Float, _ x: Float, _ y: Float, _ z: Float) {
        panelZ(g, w, h, x, y, z, screen)
    }

    func screenX(_ g: Entity, _ w: Float, _ h: Float, _ x: Float, _ y: Float, _ z: Float) {
        panelX(g, w, h, x, y, z, screen)
    }

    /// 通気口：細い横スリット
    func ventsZ(_ g: Entity, _ n: Int, _ w: Float, _ x: Float, _ y: Float, _ z: Float, _ m: RealityKit.Material? = nil) {
        for i in 0..<n { panelZ(g, w, 0.055, x, y + Float(i) * 0.13, z, m ?? black) }
    }

    func ventsX(_ g: Entity, _ n: Int, _ w: Float, _ x: Float, _ y: Float, _ z: Float, _ m: RealityKit.Material? = nil) {
        for i in 0..<n { panelX(g, w, 0.055, x, y + Float(i) * 0.13, z, m ?? black) }
    }

    /// 信号灯（赤黄緑スタック、緑が点灯して呼吸する）
    func tower(_ g: Entity, _ x: Float, _ y: Float, _ z: Float) {
        cyl(g, 0.045, 0.045, 0.75, x, y, z, dark, seg: 8)
        cyl(g, 0.09, 0.09, 0.06, x, y + 0.75, z, black, seg: 12)
        cyl(g, 0.085, 0.085, 0.17, x, y + 0.81, z, red, seg: 12)
        cyl(g, 0.085, 0.085, 0.17, x, y + 0.98, z, yellow, seg: 12)
        let lamp = cyl(g, 0.085, 0.085, 0.17, x, y + 1.15, z, UnlitMaterial(color: RFPalette.green), seg: 12)
        lamps.append((lamp, Float.random(in: 0...(2 * .pi))))
        cyl(g, 0.06, 0.09, 0.05, x, y + 1.32, z, black, seg: 12)
    }

    func updateLamps(time t: Float) {
        for (lamp, phase) in lamps {
            let k = CGFloat(0.42 + 0.58 * (0.5 + 0.5 * sin(t * 2.1 + phase)))
            let c = UIColor(red: 0x37 / 255 * k, green: 0xE0 / 255 * k, blue: 0x7E / 255 * k, alpha: 1)
            lamp.model?.materials = [UnlitMaterial(color: c)]
        }
    }

    /// FOUP（琥珀の箱＋取っ手）。原点は底面中心
    func makeFoup() -> Entity {
        let f = Entity()
        let h = Self.foupHeight
        box(f, 0.74, h, 0.68, 0, 0, 0, amber, 0.12)
        panelZ(f, 0.5, 0.36, 0, 0.12, 0.34, amberD)
        box(f, 0.07, 0.1, 0.07, -0.2, h, 0, amberD, 0.02)
        box(f, 0.07, 0.1, 0.07, 0.2, h, 0, amberD, 0.02)
        box(f, 0.5, 0.07, 0.12, 0, h + 0.09, 0, amberD, 0.03)
        box(f, 0.05, 0.08, 0.36, 0.385, 0.34, 0, amberD, 0.02)
        box(f, 0.05, 0.08, 0.36, -0.385, 0.34, 0, amberD, 0.02)
        return f
    }

    /// ロードポート（FOUP が載る黒い台）。上面の局所座標を返す
    @discardableResult
    func loadPort(_ g: Entity, _ x: Float, _ z: Float, withFoup: Bool = true) -> SIMD3<Float> {
        let h = Self.portHeight
        box(g, 0.98, h - 0.06, 0.92, x, 0, z, black, 0.06)
        box(g, 0.86, 0.06, 0.8, x, h - 0.06, z, dark, 0.02)
        let top = SIMD3<Float>(x, h, z)
        if withFoup {
            let f = makeFoup()
            f.position = top
            g.addChild(f)
        }
        return top
    }

    /// 黒い台座（装置の足元の黒い縁）
    func plinth(_ g: Entity, _ w: Float, _ d: Float, _ x: Float, _ z: Float) {
        box(g, w, 0.2, d, x, 0, z, black, 0.05)
    }

    // MARK: 装置

    /// 成膜／エッチング：クラスタツール（中央の六角搬送室＋周囲のプロセス室＋前面EFEM＋ロードポート2基）
    func buildCluster(etch: Bool) -> Entity {
        let g = Entity()
        plinth(g, 6.1, 4.1, 0, -1.0)
        box(g, 6.0, 0.95, 4.0, 0, 0.14, -1.0, white, 0.22)
        ventsX(g, 4, 1.6, 3.0, 0.32, -1.6)
        panelZ(g, 5.6, 0.07, 0, 0.98, 1.0, black)
        // 中央の六角形の搬送室＋黒い六角蓋
        let hc = SIMD3<Float>(0, 0, -1.05)
        cyl(g, 1.5, 1.5, 0.95, hc.x, 1.06, hc.z, white, seg: 6)
        cyl(g, 1.55, 1.55, 0.14, hc.x, 1.06, hc.z, black, seg: 6)
        cyl(g, 1.0, 1.3, 0.32, hc.x, 2.0, hc.z, black, seg: 6)
        // プロセス室
        let r: Float = 2.15
        let angles: [Float] = etch ? [200, 270, 340] : [180, 235, 305, 360]
        for a in angles {
            let t = a * .pi / 180
            let x = hc.x + cos(t) * r, z = hc.z + sin(t) * r * 0.85
            // 搬送室とつなぐゲートバルブ
            let gv = box(g, 0.7, 0.55, 0.7, (hc.x + x) / 2, 1.2, (hc.z + z) / 2, white2, 0.08)
            gv.orientation = RFGeo.yaw(-t)
            if !etch {
                // 成膜：ずんぐりした円筒＋丸い肩＋上面の小さいシアン窓
                cyl(g, 0.88, 0.88, 1.0, x, 1.06, z, white, seg: 20)
                cyl(g, 0.9, 0.9, 0.12, x, 1.75, z, black, seg: 20)
                cyl(g, 0.6, 0.88, 0.28, x, 2.06, z, white, seg: 20)
                cyl(g, 0.42, 0.42, 0.05, x, 2.34, z, black, seg: 20)
                cyl(g, 0.32, 0.32, 0.06, x, 2.35, z, screen, seg: 20)
            } else {
                // エッチング：背の高い円筒＋黒帯2本＋上部のRF箱
                cyl(g, 0.72, 0.72, 2.3, x, 1.06, z, white, seg: 20)
                cyl(g, 0.74, 0.74, 0.16, x, 1.75, z, black, seg: 20)
                cyl(g, 0.74, 0.74, 0.16, x, 2.7, z, black, seg: 20)
                cyl(g, 0.5, 0.72, 0.2, x, 3.36, z, white, seg: 20)
                box(g, 0.5, 0.32, 0.5, x, 3.5, z, dark, 0.05)
                cyl(g, 0.12, 0.12, 0.04, x, 3.82, z, screen, seg: 12)
            }
        }
        // 前面のEFEM（ウェハ搬送の箱）
        box(g, 4.4, 1.75, 1.25, 0, 0.14, 1.55, white, 0.16)
        plinth(g, 4.5, 1.3, 0, 1.55)
        ventsX(g, 5, 0.8, 2.2, 0.4, 1.55)
        for x: Float in [-1.05, 1.05] {
            panelZ(g, 1.08, 0.92, x, 0.42, 2.18, black)
            screenZ(g, 0.46, 0.17, x, 1.5, 2.18)
            loadPort(g, x, 2.72)
        }
        tower(g, 1.75, 1.89, 1.25)
        return g
    }

    /// 露光：背の高い白筐体＋縦長窓の中のレンズ鏡筒＋下部のステージ開口と操作画面＋脇のロードポート
    func buildLitho() -> Entity {
        let g = Entity()
        plinth(g, 3.4, 3.4, 0.6, -0.4)
        box(g, 3.3, 5.0, 3.3, 0.6, 0.14, -0.4, white, 0.2)
        box(g, 3.36, 0.12, 3.36, 0.6, 4.6, -0.4, white2, 0.04)
        // 縦長の窓（黒）とレンズ鏡筒（黒とシアンの積層円筒）
        let zf: Float = 1.25
        box(g, 1.15, 2.9, 0.12, 0.05, 1.75, zf - 0.04, black, 0.04)
        for i in 0..<6 {
            let isCyan = i % 2 == 1
            let r = 0.36 - abs(Float(i) - 2.5) * 0.02
            cyl(g, r, r, 0.42, 0.05, 1.95 + Float(i) * 0.43, zf + 0.12,
                isCyan ? (screen as RealityKit.Material) : (dark as RealityKit.Material), seg: 18)
        }
        // 下部：ステージ開口＋手前に出た操作卓（傾いた小さい画面）
        panelZ(g, 1.5, 0.85, 0.05, 0.45, zf, black)
        box(g, 1.1, 0.55, 0.55, 0.05, 0.14, zf + 0.25, white2, 0.06)
        let sc = ModelEntity(mesh: planeMesh(0.8, 0.32), materials: [screen])
        sc.position = SIMD3<Float>(0.05, 0.73, zf + 0.42)
        sc.orientation = simd_quatf(angle: -0.9, axis: [1, 0, 0])
        g.addChild(sc)
        // 右側：小さい状態画面とスリット
        screenZ(g, 0.55, 0.42, 1.55, 2.6, zf)
        screenZ(g, 0.55, 0.05, 1.55, 2.4, zf)
        ventsZ(g, 5, 0.8, 1.55, 0.45, zf)
        ventsX(g, 6, 1.8, 2.25, 0.5, -0.4)
        ventsX(g, 4, 1.8, 2.25, 3.6, -0.4)
        panelX(g, 0.03, 4.4, 2.25, 0.35, -0.4, white2)
        // 脇のロードポート筐体
        plinth(g, 1.7, 2.1, -1.95, 0.0)
        box(g, 1.6, 1.7, 2.0, -1.95, 0.14, 0.0, white, 0.14)
        panelZ(g, 1.05, 0.9, -1.95, 0.42, 1.0, black)
        screenZ(g, 0.45, 0.16, -1.95, 1.45, 1.0)
        loadPort(g, -1.95, 1.55)
        tower(g, 1.85, 5.14, -1.55)
        return g
    }

    /// 注入：左にイオン源の箱、中央に支柱で支えた長いビームライン管、右にエンドステーション
    func buildImplant() -> Entity {
        let g = Entity()
        // イオン源
        plinth(g, 2.0, 2.2, -3.2, 0)
        box(g, 1.9, 2.2, 2.1, -3.2, 0.14, 0, white, 0.2)
        screenZ(g, 0.6, 0.42, -3.55, 1.45, 1.05)
        ventsZ(g, 4, 0.6, -2.75, 0.45, 1.05)
        // ビームライン管（横倒しの円筒、中心の高さ 1.42）
        let lying = simd_quatf(angle: .pi / 2, axis: [0, 0, 1])
        func tube(_ r: Float, _ len: Float, _ x: Float, _ m: RealityKit.Material) {
            let e = ModelEntity(mesh: cylinderMesh(radius: r, height: len), materials: [m])
            e.orientation = lying
            e.position = SIMD3<Float>(x, 1.42, 0)
            g.addChild(e)
        }
        tube(0.78, 0.22, -2.15, black)
        tube(0.5, 4.3, 0, white2)
        tube(0.6, 0.16, -1.15, black)
        tube(0.6, 0.16, 0.95, black)
        tube(0.7, 0.24, 2.15, black)
        // 支柱＋足（下の梁）
        box(g, 3.4, 0.14, 0.5, -0.1, 0, 0, black, 0.04)
        for x: Float in [-1.15, 0.95] {
            box(g, 0.32, 0.86, 0.55, x, 0.1, 0, white, 0.06)
            box(g, 0.6, 0.1, 0.8, x, 0, 0, black, 0.03)
        }
        // エンドステーション（黒い前面）
        plinth(g, 2.4, 2.6, 3.4, 0)
        box(g, 2.3, 2.6, 2.5, 3.4, 0.14, 0, white, 0.2)
        box(g, 0.1, 1.95, 1.9, 4.52, 0.35, 0, black, 0.04)
        ventsX(g, 5, 0.9, 4.58, 0.7, 0.25, dark)
        ventsX(g, 5, 0.9, 4.58, 1.55, 0.25, dark)
        screenZ(g, 0.5, 0.36, 3.95, 1.8, 1.25)
        panelZ(g, 0.9, 0.75, 2.95, 0.5, 1.25, black)
        loadPort(g, 2.95, 1.8)
        tower(g, 3.95, 2.74, -0.75)
        return g
    }

    // MARK: OHT 車両

    /// 白いカプセル（吊り下げ）＋黒窓＋グリッパ。原点はレールの位置
    func makeVehicle() -> (root: Entity, hoist: Entity, belts: [ModelEntity]) {
        let root = Entity()
        let body = Entity()
        body.scale = SIMD3<Float>(repeating: RFVehicleGeo.scale)
        root.addChild(body)
        box(body, 0.3, 0.32, 0.8, 0, -0.3, 0, dark, 0.06)        // レールを抱く走行部
        box(body, 0.5, 0.12, 0.72, 0, -0.4, 0, dark, 0.04)
        box(body, 0.92, 0.78, 1.15, 0, -1.02, 0, white, 0.3)     // 白いカプセル
        panelZ(body, 0.7, 0.3, 0, -0.62, 0.575, black)           // 前後の黒窓
        let back = panelZ(body, 0.7, 0.3, 0, -0.62, 0.575, black)
        back.orientation = RFGeo.yaw(.pi)
        back.position.z = -0.587
        // 側面の黒窓＋その下のシアンの帯
        panelX(body, 0.78, 0.3, 0.46, -0.6, 0, black)
        let lw = panelX(body, 0.78, 0.3, 0.46, -0.6, 0, black)
        lw.orientation = RFGeo.yaw(-.pi / 2)
        lw.position.x = -0.472
        panelX(body, 0.8, 0.06, 0.46, -0.85, 0, screen)
        let ls = panelX(body, 0.8, 0.06, 0.46, -0.85, 0, screen)
        ls.orientation = RFGeo.yaw(-.pi / 2)
        ls.position.x = -0.472

        // グリッパ（拡大後の寸法で、車両の底から吊る）＋琥珀 FOUP
        let s = RFVehicleGeo.scale
        let hoist = Entity()
        hoist.position = SIMD3<Float>(0, RFVehicleGeo.hoistHome, 0)
        root.addChild(hoist)
        let gripT: Float = 0.08 * s
        box(hoist, 0.62 * s, gripT, 0.56 * s, 0, -gripT, 0, dark, 0.045)
        let foup = makeFoup()
        let fs = RFVehicleGeo.foupScale
        foup.scale = SIMD3<Float>(repeating: fs)
        foup.position = SIMD3<Float>(0, -gripT - (Self.foupHeight + 0.16) * fs, 0)
        hoist.addChild(foup)

        // ベルト（車両の底→グリッパ）。長さは毎フレーム scale.y で変える
        var belts: [ModelEntity] = []
        for x: Float in [-0.22 * s, 0.22 * s] {
            let b = ModelEntity(mesh: boxMesh(0.06, 1, 0.12, 0), materials: [black])
            b.position = SIMD3<Float>(x, RFVehicleGeo.hoistHome, 0)
            b.isEnabled = false
            root.addChild(b)
            belts.append(b)
        }
        return (root, hoist, belts)
    }

    // MARK: オペレータ

    /// うさぎ耳つき白スーツ（胴＋頭＋耳 2 本＋脚・腕）。body は歩行の弾み用
    func makeOperator() -> (Entity, Entity) {
        let o = Entity()
        let body = Entity()
        o.addChild(body)
        // カプセルの代わりに半径いっぱいの角丸箱
        for x: Float in [-0.09, 0.09] { box(body, 0.15, 0.33, 0.15, x, 0.0, 0, white, 0.075) }
        box(body, 0.34, 0.56, 0.32, 0, 0.2, 0, white, 0.16)
        for x: Float in [-0.21, 0.21] {
            let arm = box(body, 0.12, 0.32, 0.12, x, 0.32, 0, white, 0.06)
            arm.orientation = simd_quatf(angle: x > 0 ? 0.25 : -0.25, axis: [0, 0, 1])
        }
        let head = ModelEntity(mesh: .generateSphere(radius: 0.2), materials: [white])
        head.position = SIMD3<Float>(0, 0.86, 0)
        body.addChild(head)
        let face = ModelEntity(mesh: .generatePlane(width: 0.23, height: 0.2, cornerRadius: 0.1), materials: [skin])
        face.position = SIMD3<Float>(0, 0.85, 0.203) // 球の表面（z = 0.2）より手前
        body.addChild(face)
        for x: Float in [-0.045, 0.045] {
            let eye = ModelEntity(mesh: .generatePlane(width: 0.036, height: 0.036, cornerRadius: 0.018), materials: [black])
            eye.position = SIMD3<Float>(x, 0.87, 0.208)
            body.addChild(eye)
        }
        for x: Float in [-0.085, 0.085] {
            let ear = box(body, 0.1, 0.3, 0.1, x, 0.98, -0.02, white, 0.05)
            ear.orientation = simd_quatf(angle: x > 0 ? -0.18 : 0.18, axis: [0, 0, 1])
        }
        return (o, body)
    }
}

// MARK: - 自前メッシュの組み立て

private struct RFMeshBuilder {
    private var positions: [SIMD3<Float>] = []
    private var normals: [SIMD3<Float>] = []
    private var indices: [UInt32] = []

    private mutating func vertex(_ p: SIMD3<Float>, _ n: SIMD3<Float>) -> UInt32 {
        positions.append(p)
        normals.append(n)
        return UInt32(positions.count - 1)
    }

    /// 表裏 2 通りの巻きで入れる（法線は外向きのまま）
    private mutating func both(_ a: UInt32, _ b: UInt32, _ c: UInt32) {
        indices.append(contentsOf: [a, b, c, a, c, b])
    }

    mutating func tri(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>, normal n: SIMD3<Float>) {
        let ia = vertex(a, n), ib = vertex(b, n), ic = vertex(c, n)
        both(ia, ib, ic)
    }

    mutating func quad(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>, _ d: SIMD3<Float>,
                       normal n: SIMD3<Float>) {
        let ia = vertex(a, n), ib = vertex(b, n), ic = vertex(c, n), id = vertex(d, n)
        both(ia, ib, ic)
        both(ia, ic, id)
    }

    /// 上向きの六角円盤（頂点 6 個・三角形 4 枚）
    mutating func hexDisc(center c: SIMD3<Float>, radius r: Float) {
        let up = SIMD3<Float>(0, 1, 0)
        var v: [UInt32] = []
        for k in 0..<6 {
            let a = Float(k) * .pi / 3
            v.append(vertex(c + SIMD3<Float>(r * cos(a), 0, r * sin(a)), up))
        }
        both(v[0], v[1], v[2])
        both(v[0], v[2], v[3])
        both(v[0], v[3], v[4])
        both(v[0], v[4], v[5])
    }

    func mesh(name: String) -> MeshResource? {
        guard !indices.isEmpty else { return nil }
        var d = MeshDescriptor(name: name)
        d.positions = MeshBuffers.Positions(positions)
        d.normals = MeshBuffers.Normals(normals)
        d.primitives = .triangles(indices)
        return try? MeshResource.generate(from: [d])
    }
}

# RealityKit 段1スパイク 実装ログ（2026-12-23）

隔離クローン fab-tycoon-trackRK。本線・push・ビルドはしていない。検証（HeadlessCheck・ビルド）はコーディネーター側で行う。

## チェックポイント
- [x] CP0 読み込み：計画正本、Three.js試作（寸法・色）、ContentView、Layout（読むだけ）、pbxproj の ID 体系（A1/B1 は …31 まで使用済み → 新規は …32）
- [x] CP1 RealityFabView.swift の土台（カメラ・床・光・パン/ピンチ）
- [x] CP2 装置3種＋信号灯・状態画面・通気口
- [x] CP3 OHT（直線レール＋支柱＋車両3台＋吊りFOUP）、オペレータ2体
- [x] CP4 ContentView に切替口、pbxproj に登録
- [x] CP5 括弧対応を確認（数を数えた。RealityFabView：() 589/589、{} 119/119、[] 106/106。ContentView：() 432/432、{} 206/206、[] 5/5）。コンパイルはしていない

## 変更ファイル
1. 新規 `FabTycoon/Views/RealityFabView.swift`（約920行）
   - `RealityFabView`（SwiftUI、`@available(iOS 18.0, *)`）：`RealityView` の make クロージャで `content.camera = .virtual` にしてシーンを組む。`DragGesture` でパン、`MagnifyGesture` でズーム
   - `RealityFabStage`：カメラ（`OrthographicCameraComponent`）、光、床、装置、OHT、オペレータ、毎フレーム更新（`SceneEvents.Update` を購読）
   - `RFKit`：メッシュのキャッシュ、材質、部品関数（試作の `B / Cy / panelZ / panelX / vents / tower / makeFoup / loadPort / plinth` と同じ引数順）、装置ビルダー（`buildCluster(etch:) / buildLitho / buildImplant`）、車両、オペレータ
   - `RFMeshBuilder`：六角柱・円錐台・床グリッド・床ドット用の自前メッシュ（`MeshDescriptor`）
2. `FabTycoon/Views/ContentView.swift`（最小限）
   - `@AppStorage("debugRealityFabView") useRealityFab = true` を追加（UserDefaults のみ、セーブには入れない）
   - 背景を `Group { if #available(iOS 18.0, *), useRealityFab { RealityFabView() } else { MapScene(...) } }.ignoresSafeArea()` に変更。MapScene の引数はそのまま
   - ZStack の最上段に `renderToggle` を追加（目標ストリップの下、右端の黒い小カプセル「3D／2D」）。iOS 18 未満では出さず、旧 MapScene のまま
   - HUD・目標ストリップ・バナー・チップ・下部カード・ドック・シートはそのまま重なっている
3. `FabTycoon.xcodeproj/project.pbxproj`：4か所に1行ずつ追加
   - PBXBuildFile `B10000000000000000000032 /* RealityFabView.swift in Sources */`
   - PBXFileReference `A10000000000000000000032 /* RealityFabView.swift */`
   - Views グループの children（MapScene.swift の次）
   - Sources ビルドフェーズ（MapScene.swift の次）
   - 残置3ファイル（FieldNoteToast / MarketEventToast / RailCard）は未登録のまま（grep の件数 0 を確認）
   - デプロイ対象（iOS 17.0）は変えていない。RealityKit は import で自動リンクされ、iOS 18 の記号は `@available` で弱リンクになる見込み
4. このログ

Models・ViewModels・HeadlessCheck・経済・セーブには触っていない。

## 移植元（design/v2-threejs-prototype.html）
| 要素 | 試作の該当箇所 | 移植のしかた |
|---|---|---|
| カメラ | `ELEV=52°`、`CAM_DIR=(1, tan52·√2, 1)`、`uv2w`、注視点 `uv2w(0,1.8)`、縦持ちは横幅10.5ユニット・横持ちは高さ15ユニット | 同じ式。カメラ距離は80→40（正射影なので見た目は変わらない。影の届く距離を短くするため） |
| 光 | 平行光 `SUN_DIR=(-0.45,0.88,0.15)`＋半球光 | 平行光1灯（影つき、2600 lux）＋影なし補助光2灯（上から900、左手前から700）で半球光の代わり |
| 床 | `#e3f2ee` の CanvasTexture、2.2 ユニットのタイル、縁線 `#cde2dc`、ドット `#c2d4d0` を6×6 | 床色は指示の `#e8f2f0`。グリッド線は細い帯を並べた1メッシュ（±60）、ドットは六角円盤を並べた1メッシュ（±30、1タイルに4×4、半径0.04） |
| 成膜クラスタ | `buildCluster(false)` | 寸法・角度・色をそのまま。六角は自前の6角柱（頂点の向きは試作の `rotation.y = π/6` と一致） |
| 背高クラスタ | `buildCluster(true)` | 同上（3機種の範囲内で台数を増やすため） |
| 露光スキャナ | `buildLitho` | 同上。鏡筒の積層円筒6段（奇数段シアン）、傾いた操作画面（x軸 −0.9） |
| 注入ビームライン | `buildImplant` | 同上。管は Y 軸の円柱を z 軸で π/2 倒す |
| 信号灯 | `tower` | 同寸法。緑は無照明で呼吸（`0.42+0.58·(0.5+0.5·sin(2.1t+φ))`、試作と同じ式）。赤黄は暗い色のまま（点灯しない） |
| FOUP・ロードポート・台座 | `makeFoup / loadPort / plinth` | 同寸法。ロードポートには全部FOUPを載せた（試作は3つに2つ） |
| OHT車両 | `makeVehicle`（VS=1.5）、`FOUP_S=1.35` | 同寸法・同拡大率。グリッパとFOUPは拡大していない子に入れ、ベルトは scale.y で伸ばす |
| レール | 角丸長方形の外周、高さ8.4、上辺 v=6.5 | 指示どおり上辺1本だけの直線（u −9.5〜9.5）。黒い角棒＋外側の琥珀ストライプ。支柱3本（u −8.8 / −0.6 / 8.8、外側0.9から腕で吊る） |
| オペレータ | `makeOperator`、depo と implant の往復点 | カプセルの代わりに半径いっぱいの角丸箱。頭は球、顔は肌色の角丸板、耳2本。速さ0.85、端で1〜3.2秒休む、上下に弾む |
| 色 | `COL` | 指示の値に寄せた：白磁 `#f7f9f8`、黒開口 `#1c2428`、シアン `#35c4dc`、琥珀 `#f5a623`。白2・灰・濃灰・暗い赤黄・緑・肌は試作の値の近く |

材質：装置は `SimpleMaterial(roughness: 0.92, isMetallic: false)`、状態画面・信号灯の緑・顔・レールの琥珀帯は `UnlitMaterial`。

## 配置（固定配置）
- 既存レイアウト座標（`state.fab.placed[].center`、セル単位）からは読んでいない。理由：セルと試作のユニットの縮尺の対応（装置の大きさ・footprint）がまだ決まっておらず、段1の判定は画の見え方だけなので、試作の配置をそのまま使った方が比べやすい。段2で `ToolInstance.center`（FloorPoint）× 縮尺係数 → `uv2w` に対応づける想定
- 置いた台（試作 DEFS の u/v を流用）：成膜クラスタ（−4.3, 8.6）、露光（4.0, 7.2）、注入（−0.5, 0.6）、背高クラスタ（−4.6, −6.6）、露光2台目（4.3, −6.2）。下の2台は試作で CMP と検査があった位置で、初期画角では画面下の端で切れる想定
- OHT車両3台：それぞれ別の区間（u −8.6〜−3.4、−2.6〜2.6、3.4〜8.6）を2.6秒で往復し、端で2.4秒かけてFOUPを最大2.2下ろして上げる。試作の受け渡し台・搬送のやりとりは入れていない

## 操作
- パン：ドラッグの移動量（ポイント）を画面上の床の移動に換算（右=u、上=v。v は俯角の分だけ sin52° で割る）。注視点は u −12〜12、v −12〜16 に制限
- ピンチ：倍率 0.5〜2.4。`camera.scale = 基準の高さ / 倍率`
- タップ選択・装置ドラッグは段3なので入れていない。新画を表示中は、旧 MapScene のタップ・建設ゴースト・フォーカス要求は効かない（切替で旧画に戻せば使える）

## 既知の差分（試作との違い）
- レールは外周ループでなく上辺の直線1本、車両は受け渡しをせず往復だけ
- 半球光がないので、面ごとの明るさの段差（上面＝白、左手前＝明るい灰、右手前＝一段暗い灰）は補助光の強さ次第。暗すぎる・白飛びする場合は `addLights()` の3つの intensity を調整する
- 床は照明を受ける材質（影を受けるため）。試作の床は無照明＋影だけの面だったので、床の色味が少し変わる可能性がある
- 状態画面のシアンの明滅、CMP/検査/PKG の機種、選択リング、リンク線、ポヨン（ばね）は入れていない
- 床のドットは試作より粗い（1タイル4×4、試作は6×6）。重さを優先
- オペレータはカプセルでなく角丸箱

## 未確認点（実機かビルドで確認が要る）
1. `OrthographicCameraComponent.scale` を「縦方向の見える範囲（m）」として使った。もし半分の高さを表す値なら、画が半分の大きさに見える（装置が倍の台数見える）。その場合は `applyScale()` の `baseHeight` を半分にする
2. `content.camera = .virtual` のとき、カメラ部品を持つエンティティを content に足せば、そのカメラが使われる前提。使われない場合は既定のカメラ位置になり、画が見当違いの向きになる
3. `DirectionalLightComponent.Shadow(maximumDistance: 70, depthBias: 1.5)` の影が出るか、柔らかさが足りるか。影の距離はカメラ（距離40）から測る前提
4. RealityView の背景が透明なら、後ろの SwiftUI 背景（床色）が見える前提。床面は140×140なので、普通の画角では背景は見えないはず
5. 自前メッシュは巻き方向の取り違えに備えて各三角形を表裏2通りで入れた。頂点は約 6万（主に床のドット）。重さは実機で確認
6. iOS 18 SDK（Xcode 16 以降）前提。`@available(iOS 18.0, *)` を `RealityFabView / RealityFabStage / RFKit` に付けた。iOS 17 端末では切替ボタンが出ず、旧 MapScene のまま
7. `SceneEvents.Update` の購読ハンドラ内は `MainActor.assumeIsolated` で囲った。Swift 5 モードで警告が出る可能性はあるが、エラーにはならない見込み
8. ViewBuilder 内の `if #available(iOS 18.0, *), useRealityFab` の複合条件。万一通らなければ、`if #available` の中に `if useRealityFab` を入れ子にする

## 判定（段1の1問）
「画がコンセプトに近いか、重くないか」。比べる相手は design/v2-concept-real.webp と試作のスクショ。

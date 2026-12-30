# 組み込み関数一覧

[Quarry Language](language.md) の関数はインポートなしで呼び出せます。表の `?` は末尾の引数を省略できることを示す記号です。ソースには書きません。第 1 引数をドットの前に置くこともできます。

## 単位と値

| 呼び出し | 戻り値 | 動作 |
|---|---|---|
| `mm(value: Float)` | `Float` | mm を m に変換 |
| `cm(value: Float)` | `Float` | cm を m に変換 |
| `deg(value: Float)` | `Float` | 度を rad に変換 |
| `Vec2(x: Float, y: Float)` | `Vec2` | 2 成分のベクトル |
| `Vec3(x: Float, y: Float, z: Float)` | `Vec3` | 3 成分のベクトル |
| `Color(r: Float, g: Float, b: Float)` | `Color` | RGB 色。各成分は 0〜1 |

## メッシュ

すべて `Mesh` を返します。[座標系と GLB の対応範囲](modeling/mesh.md)も参照してください。

| 呼び出し | 動作 |
|---|---|
| `cube(size: Float)` | 一辺の長さを指定した立方体 |
| `cuboid(size: Vec3)` | X、Y、Z の各辺の長さを指定した直方体 |
| `sphere(radius: Float)` | 球 |
| `cylinder(radius: Float, height: Float)` | Y 軸に沿う円柱 |
| `capsule(radii: Vec3, span: Float)` | 各軸の半径を指定した楕円体を Y 方向に掃引。`span` は中央の直線部の長さ |
| `load_mesh(path: String)` | GLB の表示シーンを 1 個のメッシュとして読み込む |
| `translate(mesh: Mesh, offset: Vec3)` | 平行移動 |
| `rotate_x(mesh: Mesh, angle: Float)` | 原点を通る X 軸の周りに回転 |
| `rotate_y(mesh: Mesh, angle: Float)` | 原点を通る Y 軸の周りに回転 |
| `rotate_z(mesh: Mesh, angle: Float)` | 原点を通る Z 軸の周りに回転 |
| `paint(mesh: Mesh, color: Color)` | 全体を指定色にする |

## 選択と変形

[重みの合成と適用順](modeling/selection.md)を参照してください。

| 呼び出し | 戻り値 | 動作 |
|---|---|---|
| `select_part(mesh: Mesh, name: String)` | `Selection` | GLB の部位名で選択 |
| `select_material(mesh: Mesh, name: String)` | `Selection` | マテリアル名で選択 |
| `select_sphere(mesh: Mesh, center: Vec3, radius: Float, core: Float?)` | `Selection` | 球内を選択。`core` の既定値は 0 |
| `select_ellipsoid(mesh: Mesh, center: Vec3, radii: Vec3, core: Float?)` | `Selection` | 楕円体内を選択。`core` の既定値は 0 |
| `move(mesh: Mesh, selection: Selection, offset: Vec3)` | `Mesh` | 移動 |
| `scale(mesh: Mesh, selection: Selection, factors: Vec3, pivot: Vec3)` | `Mesh` | 支点を中心に各軸を拡縮 |
| `inflate(mesh: Mesh, selection: Selection, amount: Float)` | `Mesh` | 法線方向へ変位。負の値で収縮 |
| `highlight(mesh: Mesh, selection: Selection, color: Color)` | `Mesh` | 重みに応じて元の色と指定色を混合 |

## 参考画像と投影

[画像座標と奥行き](modeling/reference.md)を参照してください。

| 呼び出し | 戻り値 | 動作 |
|---|---|---|
| `image(path: String)` | `Image` | 画像ファイルを指定 |
| `orthographic(image: Image, direction: Vec3, origin: Vec2, scale: Float, name: String?)` | `Reference` | 1 px 当たりの長さで位置合わせ |
| `orthographic_height(image: Image, direction: Vec3, origin: Vec2, top: Float, height: Float, name: String?)` | `Reference` | `top` は上端の v 座標。床との距離 `origin.y - top`（px）で `height` を割り縮尺を求める |
| `project(reference: Reference, point: Vec3)` | `Vec2` | 空間上の点を元画像へ投影 |
| `unproject(reference: Reference, pixel: Vec2, depth: Float?)` | `Vec3` | 元画像の点を指定した奥行きへ移す。既定値は 0 |

## 曲線と毛束

[制御点と断面の指定](modeling/curve.md)を参照してください。

| 呼び出し | 戻り値 | 動作 |
|---|---|---|
| `curve(points: [Vec3], normal: Vec3?)` | `Curve` | 制御点を通る曲線。根元の厚み方向を省略すると自動決定 |
| `project_curve(reference: Reference, surface: Mesh, pixels: [Vec2], offsets: [Float]?)` | `Curve` | 手前の面に投影。奥行き補正は既定で全点 0 |
| `strand(path: Curve, widths: [Float], thicknesses: [Float], twist: Float?)` | `Mesh` | 楕円断面を掃引。全体のねじれ角は既定で 0 |

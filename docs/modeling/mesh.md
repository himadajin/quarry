# メッシュを組み立てる

長さの単位は m、座標は右手系です。+Y が上、+Z が正面です。正面から見ると +X が画面の右です。[基本形状](../standard-library.md#メッシュ)は原点を中心に生成します。各辺の長さと半径には正の値を指定します。`capsule` は中央の直線部を 0 にすると楕円体になります。

## 回転と平行移動

Quarry Language（`.qr`）のファイル全体です。2 本の棒で変形の順序を比べます。

```quarry
fn main(angle: Float = deg(30)) -> [Mesh] {
    let rod: Mesh = cuboid(Vec3(mm(8), mm(60), mm(8)));
    let offset: Vec3 = Vec3(mm(40), 0, 0);
    [
        rod.rotate_z(angle).translate(offset).paint(Color(1, 0.5, 0.1)),
        rod.translate(offset).rotate_z(angle).paint(Color(0.1, 0.6, 1)),
    ]
}
```

変形は記述順に適用されます。オレンジの棒は原点で傾けてから中心を X = 40 mm に移します。青い棒は中心を移してから原点の周りを回すため、中心の位置も変わります。複数の形状を一緒に表示するには `[Mesh]` を返します。重なった部分の表面も残ります。

## GLB を使う

`local/model.glb` に自分のモデルを配置して、リポジトリのルートで実行します。

```sh
make build
.build/release/quarry check local/model.glb
.build/release/quarry view local/model.glb
```

`check` の寸法は X、Y、Z の順で mm 表示です。向きと寸法を確認してから、次のソースを `local/model.qr` として保存すると色を変更できます。`load_mesh` の相対パスは `.qr` があるディレクトリを基準に解決します。

Quarry Language（`local/model.qr`）のファイル全体です。

```quarry
fn main() -> Mesh {
    load_mesh("model.glb").paint(Color(0.8, 0.65, 0.4))
}
```

表示シーンを 1 つの `Mesh` として読み込みます。GLB 内のノードやマテリアルの名前は[局所変形](selection.md)に使えます。元の GLB は変更しません。

## 対応範囲

| 項目 | 読み込み時の扱い |
|---|---|
| GLB 2.0 | 内蔵バッファと既定のシーン。シーン指定がなければ先頭を使用 |
| ノード | 親子の行列または平行移動・回転・拡縮を合成 |
| 形状 | TRIANGLES。位置と法線は Float32 の VEC3。法線がなければ面法線を生成 |
| インデックス | 符号なし 8、16、32 ビット。省略も可能 |
| マテリアル | `baseColorFactor` の RGB を使用 |
| 読み込みエラー | 外部バッファ、必須拡張、スキン付きメッシュ、使用する属性の sparse accessor など |
| 表示に反映しない情報 | UV、テクスチャ、頂点色、透明度、金属度、粗さ、モーフ、アニメーション |

描画用メッシュの上限は合計 100 万頂点、200 万三角形です。境界で分割された頂点も描画頂点として数えます。[編集頂点と描画頂点の対応](../development/geometry.md)も参照してください。

Blender の素体を使う手順は [plain-base の作例](../examples/character-deformation.md)にあります。

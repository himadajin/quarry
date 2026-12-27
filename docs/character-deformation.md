# Selection を使った素体変形

[Selection の規則](geometry-kernel.md)に従い、範囲と変形を独立に定義します。[公式の Anatomy ライブラリ](anatomy.md)が共通の型と操作を提供します。Codex は素体に固有の部位と基準点の定義を作成し、複数のプロジェクトで再利用できます。

## M7 で動作する作例

[plain-face.qr](../examples/plain-face.qr) は、頭部の肌を対象に左右対称の楕円体を組み合わせ、口元に保護範囲を設けます。3 つの Selection は同じ基準形状で作り、変形を順番に適用します。人体に固有の部位名、中心座標、半径は作例内にあります。

```rust
base.inflate(cheeks, cheek)
    .scale(jawline, Vec3(jaw, 1, 1), pivot: Vec3(0, 0, 0))
    .move(tip, Vec3(0, -chin, 0))
```

`select_sphere` と `select_ellipsoid` の距離は、各軸の差をそれぞれの半径で割ったベクトルの長さです。下の `band` の内側を `core`、外側を 1 とした重みを与えます。`core = 1` では距離 1 以下が 1、ほかは 0 です。

| 操作 | デフォルト値 | 他の操作を無効にした場合の実測 |
|---|---|---|
| 頬の張り出し | 2.5 mm | 法線方向に最大 2.50 mm |
| 顎幅の倍率 | 0.92 | 中心面に向かって片側最大 2.95 mm |
| 顎先の長さ | 1.5 mm | 下へ最大 1.50 mm |

ローカルの plain-base に 3 操作を同時に適用すると、74,407 編集頂点のうち 4,033 頂点が移動しました。影響を受けた 8,344 三角形について、変形前後の面法線の内積が正で、面積が元の 10% より大きいことを検査しました。この検査は自己交差の検出を含みません。

[起動と撮影](../README.md#頬と顎を調整する)、[編集頂点と描画頂点の対応](architecture.md#5-m7-の-selection-と編集頂点)も参照してください。以降は将来の機能を含む設計です。

### 合意した機能

| 対象 | 方針 |
|---|---|
| 選択の生成 | 頂点グループ、属性、空間範囲、条件式、重み関数、表面距離、トポロジー、シェイプキーを利用できる |
| 基本変形 | 移動、拡縮、回転、法線方向への膨張・収縮、平滑化、平面への投影、関数による任意変形を提供する |
| 基準点 | 固定座標の `Vec3` と、メッシュ表面に追従する `SurfacePoint` を使い分ける |
| シェイプキー | 読み込み、適用、選択への変換、新規作成を初期設計に含める |
| 変形の合成 | 関数チェーンは逐次適用し、共通の基準形状からの差分加算は明示的な関数で行う |

以下の関数名と引数は API の例です。座標系の指定方法や `SurfacePoint` を組み込み型にするかは未決定です。例では正面を +Z、上を +Y とする素体のローカル座標で、ポーズ適用前に評価します。

## 1. 範囲、変形、強さを分ける

頂点位置を `p`、選択の重みを `w`、完全に適用した位置を `T(p)` とします。移動、拡縮、シェイプキーの適用では次の線形補間を基本案とします。

```text
p' = p + w × (T(p) − p)
```

例えば中心面から 40 mm 離れた頂点を X 方向に 10% 絞ると、重み 1 で 4 mm、重み 0.5 で 2 mm 内側に動きます。重み 0 の頂点は固定です。回転の角度補間や体積保存は別の変形として検討します。

以下の例では `band(d, inner, outer)` を、距離が内側なら 1、外側なら 0、その間は滑らかに減衰する関数とします。`outer > inner >= 0` が前提です。

```rust
fn band(d: Float, inner: Float, outer: Float) -> Float {
    let t: Float = clamp((d - inner) / (outer - inner), 0, 1)
    1 - t * t * (3 - 2 * t)
}
```

## 2. 頬の変形を顔の下半分に限定する

頂点グループがなくても、既存のシェイプキーを利用できる場合があります。`apply_morph` はキーの基準形状からの差分ベクトルを読み、強さとマスクを掛けて入力に加える操作とします。マスクが 1 の頂点では作者が設定した変位の向きと相対的な強さが残ります。

```rust
fn round_cheeks(face: Mesh, key: String, center_y: Float, strength: Float) -> Mesh {
    let region: Selection = face.mask(|p: Vec3| -> Float {
        band(abs(p.y - center_y), mm(8), mm(21))
    })
    face.apply_morph(key, strength, region)
}
```

この例では高さだけで影響を制限しています。同じ高さの口元もキーに含まれるなら、別途作った保護マスクを `region * (!mouth)` で掛けます。キーがない場合は、頬の表面上の基準点からの距離でマスクを作り、法線方向に膨らませる方法が候補です。

## 3. 顎の範囲だけを利用して幅を変える

シェイプキーの各頂点の変位を `delta` とし、`morph_mask` は `clamp(length(delta) / full_at, 0, 1)` を返すと仮定します。元の変位の向きは使いません。左右の輪郭を中心面へ寄せ、顎の高さと奥行きを維持します。

```rust
fn narrow_jaw(face: Mesh, jaw: Selection, center: Vec3) -> Mesh {
    face.scale(jaw, Vec3(0.90, 1, 1), pivot: center)
}
```

顎に由来する重みを頬の変形にも掛ける場合、同じ領域を二重に減衰させていないか確認します。例えば、あるキー自身から作った重みをそのキーに掛け直すと、変位の小さい部分がさらに弱くなります。

## 4. 腰の高さを指定して左右だけを絞る

腰の高さを中心とする帯を作ります。X 方向の距離でも範囲を限定し、同じ高さにある離れた部位を除きます。腕を下げた姿勢などで範囲が重なる場合は、胴体の選択も掛けます。

```rust
fn waist_mask(body: Mesh, center: Vec3) -> Selection {
    body.mask(|p: Vec3| -> Float {
        let vertical: Float = band(abs(p.y - center.y), mm(10), mm(60))
        let lateral: Float = band(abs(p.x - center.x), mm(110), mm(150))
        vertical * lateral
    })
}

fn narrow_waist(body: Mesh, center: Vec3, ratio: Float) -> Mesh {
    let waist: Selection = waist_mask(body, center)
    body.scale(waist, Vec3(ratio, 1, 1), pivot: center)
}
```

`ratio = 0.94` は重み 1 の部分で左右幅を 6% 縮める指定です。腹囲の変化率を保証する値ではありません。別メッシュの衣装には素体の選択を直接適用できません。共通座標系で同じ空間条件を評価する方法と、表面対応を使って変位を転写する方法を区別します。

## 5. 逐次適用と差分合成

通常の関数チェーンでは直前の結果が次の操作の入力になります。選択を作ったときの重みは変わりません。例えば、頬を膨らませてから顎を狭くすると、重なった領域では膨らませた分も X 方向に縮みます。

```rust
let sequential: Mesh = base
    .inflate(cheek, mm(2))
    .scale(jaw, Vec3(0.9, 1, 1), pivot: center)
```

各操作を同じ基準形状に適用したい場合は、明示的に差分を合成します。頂点ごとに `base + (a - base) + (b - base)` を計算します。入力には基準形状との頂点対応が必要です。

```rust
let a: Mesh = base.inflate(cheek, mm(2))
let b: Mesh = base.scale(jaw, Vec3(0.9, 1, 1), pivot: center)
let combined: Mesh = blend_deltas(base, [a, b])
let with_key: Mesh = base.with_morph("RoundCheek", a)
```

最後の行は、形状 `a` と `base` の差分を名前付きのシェイプキーとして保存した新しいメッシュを作る例です。差分加算時には重複領域の変位も加算されます。保護したい範囲は各操作の選択で明示します。

## 6. 検証

- **境界**。重み 0 の頂点、目や口などの保護領域が動いていないかを調べます。
- **変形量**。移動距離の最大値、一定距離以上動いた頂点数、複数の操作で動いた頂点数を比較します。
- **形状**。左右の対応、三角形の潰れや反転、衣装との貫通を確認します。
- **リグ**。座標編集後も表情やポーズが意図どおりになるかは別の検証が必要です。基準形状を変更したときの既存キーの扱いは未決定です。

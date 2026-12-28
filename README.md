# Quarry

Quarry Language で書いた形状を macOS のビューワーで確認する 3D モデリングエンジンです。Codex がソースを保存すると、ビューワーが同じ視点でモデルを更新します。

[Prototype 0.1](docs/prototype-0.1.md) の M1〜M10 を実装しています。言語処理系と形状計算は Rust、アプリケーションは Swift、描画は Metal です。

## 起動

macOS 13 以降の Metal 対応 Mac、Swift 6 を使える Xcode、Rust 2024 Edition 対応の安定版 Rust、Cargo、Make が必要です。外部パッケージの取得はありません。シェーダーは起動時にコンパイルします。

リポジトリのルートで次のコマンドを実行します。

```sh
make view
```

Rust の静的ライブラリと Swift アプリを順にビルドし、[examples/cube.qr](examples/cube.qr) を開きます。

```rust
fn main(size: Float = mm(100)) -> Mesh {
    let shape: Mesh = cube(size)
    shape
}
```

この状態で Codex に「examples/cube.qr の一辺を 200 mm に変更して」と依頼すると、同じウィンドウで大きさが変わります。操作中のカメラ位置と倍率は維持されます。変更後の形状が画面外にある場合は **F** で全体を表示できます。

- `Live r2` は 2 回目の評価結果を表示中です。三角形数の隣はコンパイルと形状評価の時間です。保存通知の待ち時間や GPU の描画時間は含みません。
- エラー時は最後に成功した版を `Showing r2` のように示し、失敗した版、ファイル名、行、列、診断を画面下部と標準エラー出力に表示します。修正を保存すると自動で復帰します。
- ファイルが同じ内容で保存された場合は再評価しません。開いたファイル、評価で参照する GLB、公開した参考画像を監視します。

## ビューワーの操作

| 操作 | 動作 |
|---|---|
| ドラッグ | カメラを回転 |
| Shift + ドラッグ、右ドラッグ | 平行移動 |
| スクロール、ピンチ | ズーム |
| F / R | 今の向きで全体を表示 / 初期視点に戻す |
| P | 透視投影と正投影を切り替え |
| 1 / 3 / 7 | +Z / +X / +Y 側から正投影 |
| G | 床グリッドの表示切り替え |

## 作例とコマンド

[examples/scout.qr](examples/scout.qr) は関数と複数のメッシュで小さなロボットを組み立てます。`eyeGap` は目の位置、`tilt` は腕の角度を制御します。

```sh
make view MODEL=examples/scout.qr
make render MODEL=examples/scout.qr PNG=output/scout.png
```

`make build` の後はビルドを挟まず直接実行できます。Rust または Swift の実装を変更した場合は再度 `make build` を実行します。

```sh
.build/release/quarry check examples/scout.qr
.build/release/quarry render examples/scout.qr --output scout.png --width 1024 --height 768
.build/release/quarry view examples/scout.qr
```

`check` はファイル中の全関数を静的に検査します。`render` はモデルを評価し、独立したカメラで全体を収めて指定した PNG を作成または置換します。出力先のディレクトリはあらかじめ用意します。

`make app` でローカル利用向けの `.build/Quarry.app` も作成できます。Finder から開いた場合は「Open Quarry Model…」で .qr または .glb を選びます。⌘O で別のファイルに切り替えられます。配布用の署名・公証は行いません。

## GLB と plain-base

GLB は `view`、`check`、`render`、`look` に直接指定できます。初回のビューワー表示では正面から全体を収めます。`check` に GLB を渡すと実際に読み込んで頂点数、三角形数、寸法を表示します。`.qr` の静的検査では外部ファイルを読みません。

```sh
make view MODEL=local/plain-base.glb
```

[plain-base の作例](examples/plain-base.qr)では、素体をプログラムの入力にできます。相対パスの基準は `.qr` があるディレクトリです。文字列はダブルクォートで囲みます。UTF-8 を使えますが、改行とエスケープには未対応です。

```rust
fn main() -> Mesh {
    let base: Mesh = load_mesh("../local/plain-base.glb")
    base
}
```

手元の `local/plain-base.blend` から試す場合は、最初に一度変換します。変換には Blender を使います。変換後のビューワーと CLI は単独で動作します。

```sh
make plain-base
make view MODEL=examples/plain-base.qr
```

`make plain-base` は [変換スクリプト](scripts/export-plain-base.py) で `local/plain-base.glb` と照合用の `local/plain-base.json` を作ります。Blender の実行ファイルは `BLENDER` で指定できます。元データと生成物は Git の対象外です。照合用 JSON があると `make test` で部位別の座標、寸法、三角形数、マテリアルを検査します。

GLB の読み込みは静的な三角形メッシュ用です。内蔵バッファ、ノード変換、法線、マテリアルの基本色に対応します。テクスチャ、透明度、アニメーション、スキニング、モーフの再現は対象外です。[対応範囲と変換結果](docs/architecture.md#4-m6-の-glb-読み込み)を参照してください。

## 頬と顎を調整する

`local/plain-base.blend` がある場合は次のコマンドで [plain-face.qr](examples/plain-face.qr) を顔のアップで開けます。M6 の GLB が残っている場合も、更新された変換スクリプトで編集頂点 ID を付け直します。

```sh
make face
```

Codex は `main` のデフォルト値を変えるだけで形状を調整できます。カメラを固定したまま、同じセッションで確認できます。

| 引数 | 作例の値 | 効果 |
|---|---|---|
| `cheek` | `mm(2.5)` | 両頬を法線方向へ膨らませる。負の値で引っ込める |
| `jaw` | `0.92` | 顎の左右を中心面へ寄せる。重み 1 で X 座標を 92% にする |
| `chin` | `mm(1.5)` | 顎先を下げる。負の値で上げる |
| `masks` | `0` | `1` で頬をオレンジ、顎の左右を水色、顎先を紫で表示する |

`cheek = 0`、`jaw = 1`、`chin = 0`、`masks = 0` が基準形状です。手元に素体がない場合は `make view MODEL=examples/selection.qr` で球の局所変形と重みを確認できます。

```sh
.build/release/quarry look examples/plain-face.qr --camera front --frame-mm 0,1415,0,258 --width 680 --height 780 --output face.png
```

`--frame-mm X,Y,Z,HEIGHT` は中心座標と縦の撮影範囲を mm 単位で指定します。Reference があればその向きを使います。通常の `view` と `render` では正面から、`look` では指定した向き（省略時は現在の向き）から正投影します。`look` の設定はビューワーのカメラに影響しません。`make face` では **F** で全体、**R** で顔に戻せます。

## Reference で参考画像と重ねる

まず `make view MODEL=examples/reference.qr` で [Scout の作例](examples/reference.qr)を開けます。リポジトリに同梱した画像を使います。画面下の **Model / Overlay / Image / Contour** で、同じ視点のまま形状、重ね合わせ、元画像、画像上のモデルの輪郭を切り替えます。**Contour** の赤い線はモデルを投影した境界です。

| 操作 | 動作 |
|---|---|
| プルダウン、`[` / `]` | 登録した画像とカメラを切り替える |
| スライダー、O | 画像の濃度を変える、モデル単体と直前の表示を切り替える |
| C | 輪郭を表示する、重ね表示に戻す |
| マウス移動 | 元画像の左上を原点にした画素座標を画面右下に表示する |
| Shift + ドラッグ、スクロール | 画像と形状を同時に移動、拡大する |
| ドラッグ、P、1 / 3 / 7 | 画像から離れてモデルを自由に確認する |
| R | 選択した画像に戻り、表示範囲をリセットする |

### Lily の4方向を比較する

`local/lily-references/` に制作資料の `image-front.png`、`image-left.png`、`image-back.png`、`image-right.png` を置きます。4枚とも 1086 × 1448 px の原寸を使います。画像とキャラクターのデータは Git 管理外です。

- `make reference` は [lily-reference.qr](examples/lily-reference.qr) で `local/plain-base.blend` の素体と比較します。T ポーズと資料の差を残します。
- `make lily` は `local/lily.blend` の衣装付きモデルを静的な GLB に変換し、同じ位置合わせで開きます。初回だけ `local/lily-reference.qr` を作ります。Blender の輪郭線用の反転面は変換時に除き、材質の表示色を使います。元の .blend は保存しません。

次の例は `make lily` のウィンドウを開いた状態で実行します。最後の `render` は単独でも使えます。

```sh
.build/release/quarry look local/lily-reference.qr --reference front --opacity 0 --output model.png
.build/release/quarry look local/lily-reference.qr --reference front --opacity 0.45 --output overlay.png
.build/release/quarry look local/lily-reference.qr --reference left --contour --frame-mm 0,1460,0,440 --height 830 --output profile.png
.build/release/quarry render local/lily-reference.qr --reference back --contour --output back.png
```

`--reference NAME` は表示中の拡大率にかかわらず指定画像に合わせます。`view` と `render` は最初の画像、`look` は現在の表示が既定です。指定画像を撮影するときは元画像の寸法を使い、幅か高さだけを指定した場合は画像の縦横比を保ちます。両方を指定すると余白で調整します。`--frame-mm` があればその範囲を優先します。他のカメラ方向は同時に指定できません。

`--opacity` は 0〜1 で、通常は 0.45、`--contour` では 1 が既定です。画像自体の透明度も反映します。`look` の JSON には画像名、濃度、輪郭の有無と `mapping` が入ります。撮影画像上の点 `p` は元画像の `mapping.topLeft + p * mapping.step` に対応します。[位置合わせの計算方法と関数](docs/reference.md)を参照してください。

## 参考画像から前髪を1束作る

外部素材なしで試すには `make view MODEL=examples/curve.qr` を使います。[この作例](examples/curve.qr)は空間上の4点から中心線を作り、幅、厚み、ねじれを指定して毛束にします。

[Lily の前髪](examples/lily-fringe.qr)では、上記の `local/lily-references/` のうち正面と左右の3枚を使います。次のコマンドで顔を拡大し、生成した1束の輪郭だけを参考画像に重ねます。GLB は不要です。

```sh
make fringe
```

`[` / `]` で正面・側面、**Model** で毛束単体、**Contour** で画像と輪郭を確認できます。正面の元画像にある4点を指定し、頭部を包む補助曲面の手前側に投影しています。

```rust
fn fringe_path(offsets: [Float]) -> Curve {
    let pixels: [Vec2] = [Vec2(536, 126), Vec2(502, 160), Vec2(484, 198), Vec2(480, 234)]
    front().project_curve(hair_shell(), pixels, offsets)
}

fn main(tipDepth: Float = mm(0)) -> Mesh {
    let path: Curve = fringe_path([0, 0, 0, tipDepth])
    path.strand(widths: [mm(12), mm(26), mm(24), 0],
                thicknesses: [mm(3), mm(9), mm(8), 0])
}
```

- `tipDepth` を `mm(10)` にすると正面の毛先は (480, 234) px のまま、`left` では約 7.66 px 左へ動きます。幅と厚みは各点の**全幅と全厚**です。両方を 0 にした端は一点に閉じます。
- 中心線を確認するときは `fn main() -> Curve { fringe_path([0, 0, 0, 0]) }` とします。投影できない点があると、画像名、1 始まりの点番号と元画像座標を報告します。[投影と断面の規則](docs/reference.md#5-ソースと再評価)も参照してください。
- `make fringe-lily` は `local/lily.blend` から変換した衣装付きモデルに水色の1束を追加します。初回だけ `on_lily` をエントリーにした `local/lily-fringe.qr` を作ります。完成版の既存の髪に合わせ、最初の3点を 7、18、12 mm 手前へ出した例です。元の髪は残ります。側面は `right` から見ると確認できます。

次の例は `make fringe` のビューワーから同じ範囲を撮影します。

```sh
.build/release/quarry look examples/lily-fringe.qr --reference front --frame-mm 0,1460,0,350 --contour --opacity 0.55 --output front.png
.build/release/quarry look examples/lily-fringe.qr --reference left --frame-mm 0,1460,0,350 --contour --opacity 0.55 --output left.png
```

## 複数案を同じ視点で比較する

`make variants` で [Lily の前髪](examples/lily-fringe.qr)の毛先だけを −10、0、+10 mm 動かし、3 案を正面と側面から撮影します。上記の参考画像 3 枚を使います。ビューワーが開いていればそのセッションで処理し、開いていなければ単独で実行します。次のコマンドと同じ設定です。

```sh
.build/release/quarry variants examples/lily-fringe.qr \
  --param tipDepth --values -10mm,0mm,+10mm \
  --reference front,left --frame-mm -18,1477,62,242 \
  --width 768 --height 768 --contour --opacity 0.55 \
  --output output/lily-variants
```

標準出力の JSON の `comparison` が一覧 PNG の絶対パスです。列は入力順の候補、行は指定順の視点です。青い丸は生成した毛束の終点を投影した位置です。正面で同じ点に重なり、`left` で 10 mm ごとに約 7.66 px 左へ動きます。この座標は元の参考画像の単位です。

- `directory` は実行ごとに新しく作るフォルダです。`--output` はその親ディレクトリを指定します。省略時は一時領域を使います。過去の結果も残ります。
- `manifest` は測定値と撮影条件を保存した JSON です。`views` は全案が共有するカメラ、元画像との対応、濃度、輪郭の設定です。`candidates` は指定順に入力表記、実際の数値、寸法、頂点数、三角形数、各画像のファイル名または診断を返します。
- `candidates[i].images[j].image` は `directory` からの相対パスです。例えば `02-02.png` は 0 mm 案の側面です。個別 PNG は一覧用の文字や印を含みません。
- 毛束が 1 束なら `measurements.strandEndMM` が変形・配置後の終点、参考画像を使った場合は各 `strandEndPX` が元画像上の座標です。隠れている点にも座標があります。毛束が複数ある場合は測定対象を推測しません。

外部素材なしでも [立方体](examples/cube.qr)で試せます。

```sh
.build/release/quarry variants examples/cube.qr --param size \
  --values 80mm,100mm,120mm --camera front,right \
  --frame-mm 0,0,0,150 --width 384 --height 384 --output output/cubes
```

### 候補の指定とエラー

- `--param` は `main` の `Float` または `Int` 引数を 1 つ選びます。`--values` に数値を 1〜16 個列挙します。単位なしなら言語の内部単位（長さは m、角度は rad）です。`mm`、`cm`、`deg` の接尾辞や `'mm(-10),mm(0),mm(10)'` も使えます。`Int` の値は ±(2⁵³−1) 以内の整数に限ります。後続のデフォルト式は上書き後の値を使います。
- `--reference` には `references()` の名前、`--camera` には `current`、`front`、`right`、`top` をカンマ区切りで最大 4 視点指定できます。視点を省略するとセッションでは現在のカメラ、単独実行では通常の `render` と同じ初期カメラを使います。撮影範囲は候補ごとに合わせ直しません。1 枚 16 メガピクセル、合計 128 メガピクセルまでです。
- 接続先が 1 つならファイル名を省略できます。`--standalone` とファイル名を指定すると常に単独実行します。セッションでは `session` と `revision`、単独実行では `sourceSHA256` で入力の版を識別します。
- 失敗した案は `error` と空の `images` を返し、後の案も処理します。1 案以上成功すれば終了コードは 0 です。全案失敗時は診断一覧を返し、一覧 PNG を作らず 1 で終了します。通常の評価が失敗している版や不明な引数・視点では比較を開始しません。
- 候補の値は今回の要求だけに適用します。ファイル、通常表示、カメラを変更せず、自動採用もしません。採用する値は Codex がソースに反映します。

## Lily の前髪全体を差し替える

[lily-bangs.qr](examples/lily-bangs.qr) は、正面画像から投影した12束と、頭頂の分け目に沿って3D空間で作った2束を合わせた作例です。[制作記録と次の開発候補](docs/lily-bangs.md)に造形の判断、検査結果、作業時間の内訳をまとめました。

| コマンド | 開くもの |
|---|---|
| `make bangs` | 衣装付きの Lily に新しい前髪を付けた状態。左右の横顔は `[` / `]`、斜めはドラッグで確認 |
| `make bangs-only` | 前髪だけの輪郭と参考画像。**Model** で毛束単体に切り替え |

どちらも上記の正面・左右の PNG を使います。`make bangs` は `make lily` と同じ衣装付き GLB と Python 3 も使います。旧前髪とこめかみを表示対象から外した作業用 GLB を生成し、元の GLB と .blend は保持します。編集するファイルは `examples/lily-bangs.qr` です。前髪単体の `output/lily-bangs-only.qr` は `make bangs-only` で再生成します。

中央の毛先を3案比較するには、次を実行します。中央の列が採用値です。

```sh
.build/release/quarry variants examples/lily-bangs.qr \
  --param tipDepth --values -24mm,-20mm,-14mm --reference front,left \
  --frame-mm 0,1440,98,168 --width 704 --height 624 --opacity 0 \
  --output output/lily-bangs
```

## 起動中のビューワーから画像を取得する

`make view MODEL=examples/scout.qr` で開いたまま、Codex または別のターミナルから実行します。

```sh
.build/release/quarry sessions
.build/release/quarry look examples/scout.qr --width 800 --output scout-live.png
.build/release/quarry look examples/scout.qr --camera front
```

- `sessions` は起動中のファイル、セッション ID、プロセス ID を JSON 配列で返します。1 ファイルにつき 1 セッションです。接続可能なセッションが 1 つだけなら `quarry look` と省略できます。
- `look` は保存通知を待たずにファイルを読み直します。保存が完了したらすぐ実行できます。成功時は標準出力の JSON から `image` の絶対パスを読みます。`--output` を省略すると、要求ごとに固有の一時 PNG を返します。不要になった画像は呼び出し側で削除してください。
- 既定では現在の視点、投影、グリッド、描画サイズで撮影します。ウィンドウ枠やステータス表示は含みません。`--camera front|right|top` は撮影時だけ正投影に切り替えます。`--width` と `--height` の片方だけを指定すると画面の縦横比を保ちます。
- `revision` は評価した版、`displayedRevision` は撮影時にビューワーが保持する正常な版です。版番号はセッション内で比較します。エラー時は終了コード 1 です。型エラーなどで最新の版を表示できない場合は JSON に `error` と版情報を返し、`image` を返しません。既存の出力ファイルは変更しません。

Codex の実行環境によっては Unix ドメインソケットへの接続に許可が必要です。`Permission denied` が出た場合は `sessions` または `look` の実行に接続許可を与えてください。

## 現在使える Quarry Language

- 1 ファイル内の `fn`、関数内の不変の `let`、末尾の式、`//` コメントが使えます。引数・戻り値・束縛に型が必須です。
- `main` は `Mesh`、`[Mesh]`、`Curve`、`[Curve]` のいずれかを返します。曲線だけを返すと直径 1 mm の線で表示します。`main` の引数にはデフォルト値が必要です。ほかの関数では必須引数も使えます。
- 位置引数、名前付き引数、定義順に評価するデフォルト引数、UFCS に対応します。`a.paint(tint)` は `paint(a, tint)` と同じです。関数名と同一関数内の束縛名はそれぞれ一意にします。
- 型は `String`、`Int`、`Float`、`Vec2`、`Vec3`、`Color`、`Mesh`、`Curve`、`Selection`、`Image`、`Reference` です。配列は `[Float]`、`[Vec2]`、`[Vec3]`、`[Mesh]`、`[Curve]`、`[Reference]` が使えます。数値の四則演算、単項のマイナス、括弧が使えます。整数の除算も結果は `Float` です。
- 長さは m、角度は rad、座標は右手系で +Y が上、+Z が正面です。プリミティブの中心は原点です。変形は記述順に適用されます。

| 関数 | 意味 |
|---|---|
| `mm(value)`, `cm(value)`, `deg(value)` | 内部単位へ変換 |
| `Vec2(x, y)`, `Vec3(x, y, z)`, `Color(r, g, b)` | ベクトルと 0〜1 の RGB 色 |
| `cube(size)`, `cuboid(size)` | 一辺の長さを指定する立方体、各辺の長さを Vec3 で指定する直方体 |
| `sphere(radius)`, `cylinder(radius, height)` | 球、Y 軸に沿った円柱 |
| `capsule(radii, span)` | 楕円体を Y 軸に沿って掃引した形。各軸の半径は Vec3、中央の直線部の長さは 0 以上 |
| `curve(points, normal)` | `[Vec3]` の各点を通る開いた Curve。根元の厚み方向を省略可能 |
| `project_curve(reference, surface, pixels, offsets)` | `[Vec2]` を指定した Mesh に投影した Curve。各点の視線方向の変位は省略可能 |
| `strand(path, widths, thicknesses, twist)` | Curve に楕円断面を沿わせた Mesh。幅と厚みは `[Float]`、根元から毛先までのねじれ角は既定で 0 |
| `translate(mesh, offset)` | Vec3 で平行移動 |
| `rotate_x(mesh, angle)`, `rotate_y(mesh, angle)`, `rotate_z(mesh, angle)` | 原点を通る各軸の周りに回転 |
| `load_mesh(path)` | GLB の表示シーンを 1 個の Mesh として読み込む |
| `paint(mesh, color)` | メッシュ全体の色を設定 |
| `select_part(mesh, name)` | GLB ノード名（未指定ならメッシュ名）で選択 |
| `select_material(mesh, name)` | 指定マテリアルを使う三角形の頂点を選択 |
| `select_sphere(mesh, center, radius, core: 0)` | 球内の重みを作成 |
| `select_ellipsoid(mesh, center, radii, core: 0)` | 軸に沿った楕円体内の重みを作成。各軸の半径は Vec3 |
| `move(mesh, selection, offset)` | 選択の重みを掛けて平行移動 |
| `scale(mesh, selection, factors, pivot)` | 支点から各軸の倍率で拡縮し、重みで補間 |
| `inflate(mesh, selection, amount)` | 編集頂点の法線に沿って変位 |
| `highlight(mesh, selection, color)` | 重みに応じて元の色と指定色を混合 |

`Selection` は編集頂点ごとの 0〜1 の重みです。`core` は重み 1 の内側領域が半径に占める割合で、既定値は 0 です。外周まで滑らかに減衰し、`core: 1` なら境界を含む二値選択です。選択を作ったときの重みは変形後も固定されます。同じ素体から派生したメッシュに適用してください。別の素体や独立に生成したプリミティブに適用すると評価エラーになります。

`a | b` は最大、`a & b` は最小、`a - b` は下限 0 の差、`!a` は反転、`a * b` は積です。スカラーとの積は 0〜1 に収めます。[変形の規則と作例](docs/character-deformation.md)も参照してください。

[言語仕様草案](docs/language.md) には将来の機能も含みます。モジュール、クロージャ、一般の配列操作は未実装です。現在の描画用メッシュには 100 万頂点、200 万三角形の上限があります。

## テスト

```sh
cargo test --locked --workspace
cargo clippy --workspace --all-targets -- -D warnings
make test
make test-live
```

Rust のコアは `cargo test --locked -p quarry-core` だけで検証できます。`make test` は Rust と Swift の両方を検証します。Metal デバイスを取得できない環境では GPU のテストだけをスキップします。

`make test-live` は macOS のデスクトップで一時的にビューワーを起動し、別プロセスの CLI から保存直後の版と PNG の画素、型や Selection のエラー、参考画像の差し替え、毛先の移動と投影失敗、修正後の復帰を検査します。候補比較では単独撮影との一致、途中の失敗、ソース・通常表示の維持を確認します。

実装の分担、メモリの所有権、保存時の動作は[アーキテクチャ](docs/architecture.md)を参照してください。

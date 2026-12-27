# Quarry

Quarry Language で書いた形状を macOS のビューワーで確認する 3D モデリングエンジンです。Codex がソースを保存すると、ビューワーが同じ視点でモデルを更新します。

現在は [Prototype 0.1](docs/prototype-0.1.md) の M1〜M6 までを実装しています。言語処理系と形状計算は Rust、アプリケーションは Swift、描画は Metal です。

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
- ファイルが同じ内容で保存された場合は再評価しません。開いたファイルと、評価で参照する GLB を監視します。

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

M6 は静的な三角形メッシュ用です。内蔵バッファ、ノード変換、法線、マテリアルの基本色に対応します。テクスチャ、透明度、アニメーション、スキニング、モーフの再現は対象外です。[対応範囲と変換結果](docs/architecture.md#4-m6-の-glb-読み込み)を参照してください。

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
- `main` は `Mesh` または `[Mesh]` を返します。`main` の引数にはデフォルト値が必要です。ほかの関数では必須引数も使えます。
- 位置引数、名前付き引数、定義順に評価するデフォルト引数、UFCS に対応します。`a.paint(tint)` は `paint(a, tint)` と同じです。関数名と同一関数内の束縛名はそれぞれ一意にします。
- 型は `String`、`Int`、`Float`、`Vec3`、`Color`、`Mesh`、`[Mesh]` です。数値の四則演算、単項のマイナス、括弧が使えます。整数の除算も結果は `Float` です。
- 長さは m、角度は rad、座標は右手系で +Y が上、+Z が正面です。プリミティブの中心は原点です。変形は記述順に適用されます。

| 関数 | 意味 |
|---|---|
| `mm(value)`, `cm(value)`, `deg(value)` | 内部単位へ変換 |
| `Vec3(x, y, z)`, `Color(r, g, b)` | ベクトルと 0〜1 の RGB 色 |
| `cube(size)`, `cuboid(size)` | 一辺の長さを指定する立方体、各辺の長さを Vec3 で指定する直方体 |
| `sphere(radius)`, `cylinder(radius, height)` | 球、Y 軸に沿った円柱 |
| `translate(mesh, offset)` | Vec3 で平行移動 |
| `rotate_x(mesh, angle)`, `rotate_y(mesh, angle)`, `rotate_z(mesh, angle)` | 原点を通る各軸の周りに回転 |
| `load_mesh(path)` | GLB の表示シーンを 1 個の Mesh として読み込む |
| `paint(mesh, color)` | メッシュ全体の色を設定 |

[言語仕様草案](docs/language.md) には将来の機能も含みます。モジュール、クロージャ、一般の配列操作、Selection、Reference は未実装です。現在の描画用メッシュには 100 万頂点、200 万三角形の上限があります。

## テスト

```sh
cargo test --locked --workspace
cargo clippy --workspace --all-targets -- -D warnings
make test
make test-live
```

Rust のコアは `cargo test --locked -p quarry-core` だけで検証できます。`make test` は Rust と Swift の両方を検証します。Metal デバイスを取得できない環境では GPU のテストだけをスキップします。

`make test-live` は macOS のデスクトップで一時的にビューワーを起動し、別プロセスの CLI から保存直後の版と PNG の画素、型エラー時の応答、修正後の復帰を検査します。

実装の分担、メモリの所有権、保存時の動作は[アーキテクチャ](docs/architecture.md)を参照してください。

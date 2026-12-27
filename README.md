# Quarry

Quarry Language で書いた形状を macOS のビューワーで確認する 3D モデリングエンジンです。Codex がソースを保存すると、ビューワーが同じ視点でモデルを更新します。

現在は [Prototype 0.1](docs/prototype-0.1.md) の M1〜M4 までを実装しています。言語処理系と形状計算は Rust、アプリケーションは Swift、描画は Metal です。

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
- ファイルが同じ内容で保存された場合は再評価しません。監視対象は起動時に指定した 1 ファイルです。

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

`check` はファイル中の全関数を静的に検査します。`render` はモデルを評価し、独立したカメラで全体を収めて指定した PNG を作成または置換します。出力先のディレクトリはあらかじめ用意します。起動中のビューワーのカメラを取得する機能は M5 以降です。

`make app` でローカル利用向けの `.build/Quarry.app` も作成できます。Finder から開いた場合は「Open Quarry Model…」で .qr を選びます。⌘O で別のファイルに切り替えられます。配布用の署名・公証は行いません。

## 現在使える Quarry Language

- 1 ファイル内の `fn`、関数内の不変の `let`、末尾の式、`//` コメントが使えます。引数・戻り値・束縛に型が必須です。
- `main` は `Mesh` または `[Mesh]` を返します。`main` の引数にはデフォルト値が必要です。ほかの関数では必須引数も使えます。
- 位置引数、名前付き引数、定義順に評価するデフォルト引数、UFCS に対応します。`a.paint(tint)` は `paint(a, tint)` と同じです。関数名と同一関数内の束縛名はそれぞれ一意にします。
- 型は `Int`、`Float`、`Vec3`、`Color`、`Mesh`、`[Mesh]` です。数値の四則演算、単項のマイナス、括弧が使えます。整数の除算も結果は `Float` です。
- 長さは m、角度は rad、座標は右手系で +Y が上、+Z が正面です。プリミティブの中心は原点です。変形は記述順に適用されます。

| 関数 | 意味 |
|---|---|
| `mm(value)`, `cm(value)`, `deg(value)` | 内部単位へ変換 |
| `Vec3(x, y, z)`, `Color(r, g, b)` | ベクトルと 0〜1 の RGB 色 |
| `cube(size)`, `cuboid(size)` | 一辺の長さを指定する立方体、各辺の長さを Vec3 で指定する直方体 |
| `sphere(radius)`, `cylinder(radius, height)` | 球、Y 軸に沿った円柱 |
| `translate(mesh, offset)` | Vec3 で平行移動 |
| `rotate_x(mesh, angle)`, `rotate_y(mesh, angle)`, `rotate_z(mesh, angle)` | 原点を通る各軸の周りに回転 |
| `paint(mesh, color)` | メッシュ全体の色を設定 |

[言語仕様草案](docs/language.md) には将来の機能も含みます。モジュール、クロージャ、一般の配列操作、ファイルからのメッシュ読み込み、Selection、Reference は未実装です。現在の描画用メッシュには 100 万頂点の上限があります。

## テスト

```sh
cargo test --locked --workspace
cargo clippy --workspace --all-targets -- -D warnings
make test
```

Rust のコアは `cargo test --locked -p quarry-core` だけで検証できます。`make test` は Rust と Swift の両方を検証します。Metal デバイスを取得できない環境では GPU のテストだけをスキップします。

実装の分担、メモリの所有権、保存時の動作は[アーキテクチャ](docs/architecture.md)を参照してください。

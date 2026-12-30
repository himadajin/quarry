# Quarry

Quarry は macOS 向けの 3D モデリング・レンダリングエンジンです。形状、配置、調整値を Quarry Language のソースファイル（`.qr`）に記述します。エディターでファイルを保存すると、ビューワーがモデルを再評価します。同じ視点から変更結果を確認できます。

## 立方体を表示する

Metal 対応の Mac（macOS 13 以降）、Swift 6 が使える Xcode、Rust 2024 Edition 対応の安定版 Rust、Cargo、Make を用意します。リポジトリのルートで実行してください。

```sh
make view
```

初回は Rust と Swift のビルド後に [一辺 100 mm の立方体](examples/cube.qr)が開きます。ドラッグで回転、スクロールでズーム、**F** で全体を表示します。

ウィンドウを開いたまま、別のターミナルで次を実行すると、表示中のモデルを PNG に保存できます。標準出力の JSON にある `image` が画像のパスです。

```sh
.build/release/quarry look examples/cube.qr --width 800
```

[はじめに](docs/getting-started.md)では同梱のロボット Scout の目の間隔を変え、正面と側面から 3 案を比較します。[作例の一覧と必要な素材](docs/getting-started.md#作例の一覧)も参照してください。

## モデルを作る

| 目的 | ガイド |
|---|---|
| ソースを書く | [言語仕様](docs/language.md) · [組み込み関数一覧](docs/standard-library.md) |
| 視点を操作し、画像を取得する | [ビューワー](docs/viewer.md) · [CLI と JSON 出力](docs/cli.md) |
| 基本形状を組み立てる、GLB を読み込む | [メッシュ](docs/modeling/mesh.md) |
| 範囲を選んで変形する | [Selection](docs/modeling/selection.md) |
| 参考画像をモデルに重ねる | [Reference](docs/modeling/reference.md) |
| 曲線から毛束を作る | [Curve](docs/modeling/curve.md) |

Quarry は静的な GLB を読み込み、撮影結果を PNG に保存します。編集内容は `.qr` に残ります。CLI からの 3D モデルの書き出しには対応していません。

### キャラクターの作例

[頬と顎を調整する](docs/examples/character-deformation.md)と [Lily の前髪を作る](docs/examples/lily-bangs.md)では、別途用意した素体や参考画像を使います。各ページに必要なファイルと、外部素材なしで試せる作例を記載しています。

## Quarry を開発する

言語処理系と形状計算は Rust、ビューワーと CLI は Swift、描画は Metal で実装しています。

- [コード構成と実行経路](docs/development/architecture.md)
- [編集頂点と描画用メッシュ](docs/development/geometry.md)
- [評価グラフとキャッシュ](docs/development/evaluation.md)
- [ビルドとテスト](docs/development/testing.md)

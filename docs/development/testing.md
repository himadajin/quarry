# ビルドとテスト

[開発環境](../../README.md)を用意し、リポジトリのルートから実行してください。

## ビルド

| コマンド | 生成物 |
|---|---|
| `make core` | Rust の静的ライブラリ `target/release/libquarry_ffi.a` |
| `make build` | 上記ライブラリとリリース版 CLI・ビューワー `.build/release/quarry` |
| `make build CONFIG=debug` | Swift のデバッグ版 `.build/debug/quarry`。リンクする Rust はリリース版 |
| `make app` | ローカル起動用の `.build/Quarry.app`。Finder から起動し、ファイルを選択できる |

Swift Package は `target/release` のライブラリをリンクします。Rust の変更後に Swift のコマンドを直接使う場合は、先に `make core` を実行します。`make app` はアドホック署名を行います。配布用の署名と公証は含みません。

## 自動テスト

```sh
make test
make test-examples
make test-live
```

- `make test` は Rust ライブラリをビルドし、Cargo ワークスペースと [Swift テスト](../../Tests/QuarryTests)を実行します。Metal デバイスが必要なテストは、利用できない環境ではスキップされます。
- `cargo test -p quarry-ffi` はハンドルの寿命と C ABI を検査します。[レイアウトテスト](../../crates/quarry-ffi/src/layout_tests.rs)はホストの C11 コンパイラ `cc` を使い、`QrVertex`、`QrMesh`、`QrPart`、`QrReference` のサイズ、アラインメント、各フィールドのオフセットを Rust の値と照合します。
- `make test-examples` は Python 3 の標準ライブラリと Make で、変換ファイルの再生成、作業コピーの保護、テンプレート変更時のエラーを検査します。Blender と外部素材は不要です。
- `make test-live` は macOS のデスクトップで一時的なビューワーを起動します。[検証スクリプト](../../scripts/verify-session.swift) が別プロセスから、保存直後の版と PNG の画素、エラーからの復旧、参考画像の差し替え、曲線の投影、候補比較と単独撮影の一致を確認します。視点の追加と並べ替え、グリッドの有無、シンボリックリンクからの撮影も検査します。Metal 描画と Unix ドメインソケットへの接続が必要です。
- Rust コアだけを検証する場合は `cargo test --locked -p quarry-core` で実行できます。Swift や Metal は不要です。

### 書式と静的解析

```sh
cargo fmt --all -- --check
cargo clippy --locked --workspace --all-targets -- -D warnings
xcrun swift-format lint --strict --recursive Sources Tests scripts
```

## 任意の素材を使うテスト

外部素材は `local/`、撮影結果は `output/` に置き、どちらもコミットしません。共通の回帰テストには同梱ファイルか合成データを使います。

必要なファイルがない場合、対応するテストは不足パスと準備手順を表示してスキップします。素体の GLB と JSON の片方だけがある場合は、照合テストが準備不足をエラーとして報告します。検査を有効にするには素材を準備した後に `make test` を実行します。

| 対象 | 準備 | 検査内容 |
|---|---|---|
| [plain-base](../examples/character-deformation.md) | `make plain-base` | GLB と照合用 JSON の部位ごとの位置、寸法、三角形数、材質と色。局所変形の方向と保護領域 |
| [Lily の画像](../examples/lily-bangs.md) | 参考画像 3 枚 | 原寸と位置合わせ、終点の正面座標 |
| [Lily の前髪](../examples/lily-bangs.md) | 上記 3 枚と `make local/lily-bangs-base.glb` | 差し替える部位と、正面・側面から見た虹彩の遮蔽 |

plain-base の座標を照合するときは、Blender の (x, y, z) を (x, z, −y) に変換します。[頂点の対応](geometry.md)も参照してください。

## 候補比較の性能測定

同梱の Scout を使います。`make view MODEL=examples/scout.qr` でリリース版のビューワーを開き、別の端末から 3 案を 2 視点で比較します。

```sh
.build/release/quarry variants examples/scout.qr \
  --param eyeGap --values 8,12,16 --camera front,right \
  --frame-mm 0,81,0,104 --width 512 --height 512 --grid off \
  --output output/scout-views
```

| 比較条件 | 実行方法 |
|---|---|
| 常駐で一括 | 上のコマンドをそのまま実行します |
| 常駐で個別 | `--values` に各値を 1 つずつ渡し、3 回の時間を合計します |
| 単独で一括 | 上のコマンドに `--standalone` を追加します |

ソースと素材の版、機種、メモリ容量、OS を記録し、撮影範囲と解像度を固定します。各条件で 1 回ウォームアップしてから 5 回測定し、中央値と最小・最大値を求めます。測定区間は CLI の起動から PNG の保存と標準出力の JSON 受信が完了するまでです。個別 PNG 6 枚を候補と視点ごとに照合し、各条件で同じ画像が得られることを確認します。

形状評価や撮影の所要時間は JSON の[計測値](evaluation.md#計測値)で確認します。最大常駐メモリを比較するときは条件ごとにプロセスを起動し直し、連続実行回数を揃えます。

保存直後の撮影を調べるには、[Scout の作業用コピー](../getting-started.md)を開き、`eyeGap` の既定値を 8 と 16 に交互に変更して保存し、その都度 [`look`](../cli.md) が返す版と画像を確認します。変更せずに同じ構図で撮影した場合と所要時間を比較します。

### 投影を含む比較

[同梱画像への投影例](../modeling/curve.md#画像から曲面へ投影する)を `output/scout-strand.qr` に保存し、同じ場所に `scout-front.png` をコピーして実行します。`tip` だけが変わるので、`candidates[i].reusedProjections` は順に 0、1、1 になります。

```sh
.build/release/quarry variants output/scout-strand.qr --standalone \
  --param tip --values 2mm,6mm,10mm --reference front --opacity 0 \
  --frame-mm 0,96,32,96 --width 512 --height 512 --output output/scout-strand
```

衣装付きの Lily と 14 束を使う測定は任意です。[素材を用意](../examples/lily-bangs.md)して `make lily-bangs` で開き、別の端末で実行します。形状、視点数、解像度の異なる測定は、それぞれ同じ入力条件どうしで比較します。

```sh
.build/release/quarry variants examples/lily-bangs.qr \
  --param tipDepth --values -24mm,-20mm,-14mm --reference front,left \
  --frame-mm 0,1450,36,320 --width 640 --height 640 --opacity 0 \
  --output output/lily-bangs
```

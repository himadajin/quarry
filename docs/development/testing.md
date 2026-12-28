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
make test-live
```

- `make test` は Rust ライブラリをビルドし、Cargo ワークスペースと [Swift テスト](../../Tests/QuarryTests)を実行します。Metal デバイスが必要なテストは、利用できない環境ではスキップされます。
- `cargo test -p quarry-ffi` はハンドルの寿命と C ABI を検査します。[レイアウトテスト](../../crates/quarry-ffi/src/layout_tests.rs)はホストの C11 コンパイラ `cc` を使い、`QrVertex`、`QrMesh`、`QrPart`、`QrReference` のサイズ、アラインメント、各フィールドのオフセットを Rust の値と照合します。
- `make test-live` は macOS のデスクトップで一時的なビューワーを起動します。[検証スクリプト](../../scripts/verify-session.swift) が別プロセスから、保存直後の版と PNG の画素、エラーからの復旧、参考画像の差し替え、曲線の投影、候補比較と単独撮影の一致を確認します。視点の追加と並べ替え、グリッドの有無、シンボリックリンクからの撮影も検査します。Metal 描画と Unix ドメインソケットへの接続が必要です。
- Rust コアだけを検証する場合は `cargo test --locked -p quarry-core` で実行できます。Swift や Metal は不要です。

### 書式と静的解析

```sh
cargo fmt --all -- --check
cargo clippy --locked --workspace --all-targets -- -D warnings
xcrun swift-format lint --strict --recursive Sources Tests scripts
```

## 任意の素材を使うテスト

素材は Git 管理外です。必要なファイルがない場合、対応するローカル素材のテストはスキップされます。検査を有効にするには素材を準備した後に `make test` を実行します。

| 対象 | 準備 | 検査内容 |
|---|---|---|
| [plain-base](../examples/character-deformation.md) | `make plain-base` | GLB と照合用 JSON の部位ごとの位置、寸法、三角形数、材質と色。局所変形の方向と保護領域 |
| [Lily](../examples/lily-bangs.md) | 参考画像 3 枚と `make local/lily-bangs-base.glb` | 差し替える部位と、正面・側面から見た虹彩の遮蔽 |

Blender 5.3.1 で評価した plain-base の照合値は、18 ノード、23 プリミティブ、13 マテリアル、147,008 三角形です。寸法は X、Y、Z の順に 1,388.46 × 1,532.36 × 256.66 mm です。Blender の座標 (x, y, z) は (x, z, −y) に変換します。[頂点の対応](geometry.md)も参照してください。

## 候補比較の性能測定

衣装付きの Lily と 14 束の前髪を使い、`make bangs` で開いたセッションに次の要求を送ります。単独実行を測るときは `--standalone` を追加します。個別実行では `--values` に各値を 1 つずつ渡し、3 回の時間を合計します。

```sh
.build/release/quarry variants examples/lily-bangs.qr \
  --param tipDepth --values -24mm,-20mm,-14mm --reference front,left \
  --frame-mm 0,1450,36,320 --width 640 --height 640 --opacity 0 \
  --output output/lily-bangs
```

Apple M3 チップ、メモリ 24 GB、macOS 27.3 のリリース構成での測定例です。各条件で 1 回ウォームアップしてから 5 回測定しました。測定区間は CLI を起動してから PNG の保存と標準出力の JSON 受信が完了するまでです。

| 操作 | 中央値 | 最小〜最大 |
|---|---:|---:|
| 変更なし、常駐で正面を 1 枚撮影 | 46 ms | 34〜72 ms |
| 保存直後、常駐で正面を 1 枚撮影 | 108 ms | 103〜112 ms |
| 常駐で 3 案 × 2 視点を一括比較 | 166 ms | 124〜194 ms |
| 常駐で 1 案 × 2 視点を 3 回実行した合計 | 266 ms | 246〜364 ms |
| 単独起動で 3 案 × 2 視点を一括比較 | 361 ms | 305〜479 ms |

- 比較の 3 条件で個別 PNG 6 枚はそれぞれバイト単位で一致しました。保存直後の検査では −24 mm と −14 mm を交互に保存し、`look` の版と画像を照合しました。
- 常駐一括の `elapsedMS` の中央値は 145 ms、3 案の `evaluationMS` の合計の中央値は 22 ms です。評価ノード数は順に 72、58、58 で、後の 2 案はそれぞれ 12 投影を再利用しています。[計測範囲](evaluation.md#計測値)は CLI 全体の時間と異なります。
- 同じ比較を 55 回、52 回連続実行した別々のセッションで、プロセスの最大常駐メモリはそれぞれ 522 MiB、481 MiB でした。1 回分の追加メモリや長時間の上限はこの値から判断できません。
- JSON は一括で約 2.6 kB、3 回の合計で約 5.4 kB です。Codex の消費トークン数と制作全体の所要時間は測定に含みません。

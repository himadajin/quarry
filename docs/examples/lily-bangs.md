# Lily の前髪を作る

[1 束の作例](../../examples/lily-fringe.qr)で投影と奥行き調整を試し、[14 束の作例](../../examples/lily-bangs.qr)で頭部に合わせた前髪を確認できます。Lily のモデルと制作資料は同梱していません。手元に素材がない場合は [Scout の画像に毛束を投影する例](../modeling/curve.md)を使えます。

## 必要な素材

`local/lily-references/` に 1086 × 1448 px の原寸 PNG を置きます。前髪には `image-front.png`、`image-left.png`、`image-right.png` の 3 枚が必要です。4 方向の比較には `image-back.png` も用意します。`left` は Lily が画面の左を向く画像で、カメラは +X 側です。

| コマンド | 画像 | 追加で必要なもの | 結果 |
|---|---|---|---|
| `make fringe` | 3 枚 | なし | 1 束を参考画像に重ねる |
| `make variants` | 3 枚 | なし | 1 束の奥行きを 3 案比較する |
| `make bangs-only` | 3 枚 | なし | 14 束の輪郭を重ねる |
| `make bangs` | 3 枚 | `local/lily.blend`、Blender、Python 3 | 衣装付きモデルの前髪を差し替えて表示する |
| `make fringe-lily` | 3 枚 | `local/lily.blend`、Blender | 既存の前髪に水色の 1 束を追加する |
| `make lily` | 4 枚 | `local/lily.blend`、Blender | 衣装付きモデルと画像を比較する |
| `make reference` | 4 枚 | `local/plain-base.blend`、Blender | [素体](character-deformation.md)と画像を比較する |

`make lily` と `make fringe-lily` は初回にそれぞれ `local/lily-reference.qr` と `local/lily-fringe.qr` を作ります。以降はそのファイルを開きます。

## 1 束の奥行きを決める

`make fringe` で開き、`[` と `]` で正面と側面を切り替えます。`fringe_path` は正面の 4 点を頭部に沿う補助曲面 `hair_shell()` に投影します。`tipDepth` は最後の点だけの奥行き補正です。

```sh
.build/release/quarry variants examples/lily-fringe.qr \
  --param tipDepth --values -10mm,0mm,+10mm \
  --reference front,left --frame-mm -18,1477,62,242 \
  --width 768 --height 768 --contour --opacity 0.55 \
  --output output/lily-variants
```

`make variants` でも同じ条件で比較できます。[CLI の JSON](../cli.md#結果の読み方) にある `comparison` を開きます。青い丸が毛束の終点です。正面ではどの案も元画像の (480, 234) px に重なり、`left` では +10 mm ごとに約 7.66 px 左へ動きます。`strandEndPX` は元画像上の座標です。

## 前髪全体を確認する

`make bangs` では [準備スクリプト](../../scripts/lily-bangs-base.py) が `local/lily.glb` の表示シーンから `Hair  |  Fringe` と `Hair  |  Temple locks` を外し、`local/lily-bangs-base.glb` に保存します。元の GLB と Blender ファイルは保持します。

編集するファイルは `examples/lily-bangs.qr` です。`make bangs-only` は本体の読み込み行を除いた `output/lily-bangs-only.qr` を生成して開きます。単体表示中に元の作例を編集したら、別のターミナルで `make output/lily-bangs-only.qr` を実行して更新します。

- 正面から見える 12 束は共通の `capsule` に投影します。分け目から側頭部へ回り込む 2 束は `curve` で空間上に配置します。
- 中央の束では奥行きの変更量を終端の 3 点に 18%、53%、100% と配分し、先端の急な折れを抑えます。
- 前髪単体は 16,316 描画頂点、32,576 三角形です。衣装付きモデルと合わせて 259,344 三角形になります。

| `main` の引数 | 既定値 | 調整箇所 |
|---|---:|---|
| `tipDepth` | −20 mm | 中央の長い束の毛先と手前の曲がり |
| `lift` | −3 mm | 斜めに横切る束と細い毛の浮き |
| `openingPX` | 0 px | 両眉上の開き。正の値で毛先が外に動く |
| `tuck` | −25 mm | 頬に沿う 2 束の巻き込み |
| `turn` | 0° | モデル全体の Y 軸回転。照明に対する向きも変わる |

`make bangs` のウィンドウを開いたまま、中央の毛先を比較します。

```sh
.build/release/quarry variants examples/lily-bangs.qr \
  --param tipDepth --values -24mm,-20mm,-14mm --reference front,left \
  --frame-mm 0,1440,98,168 --width 704 --height 624 --opacity 0 \
  --output output/lily-bangs
```

中央の列が既定値です。毛束が複数ある場合、CLI は個別の毛先座標を返しません。中央の毛先の検証値は正面 (541, 249) px、左向き (466.13, 268.35) px です。

## 目の見え方を検査する

顔と毛束の間に隙間があっても、横から見ると毛束が目を隠すことがあります。[Swift のテスト](../../Tests/QuarryTests/CurveTests.swift)では、虹彩の描画頂点から正面と近い側面へ平行なレイを飛ばし、新しい前髪に当たる点を数えます。既存の髪やまぶたは対象外です。

| 視点 | 既定値で前髪が遮る点数 |
|---|---:|
| 正面から両目 | 0 / 962 |
| +X から Iris.L | 0 / 481 |
| −X から Iris.R | 0 / 481 |

これは静止姿勢での頂点サンプルの検査です。画像上の面積比や動作中の干渉は判定しません。[Rust のテスト](../../crates/quarry-core/tests/curve.rs)は外部素材なしで、閉じた形状、面の向き、法線、毛先の投影位置を確認します。

```sh
cargo test --locked -p quarry-core --test curve lily_full
make local/lily-bangs-base.glb core
swift test --filter CurveTests.testLilyBangsLeaveTheIrisesClear
```

候補比較の速度と測定条件は[開発者向けの性能測定](../development/testing.md#候補比較の性能測定)を参照してください。

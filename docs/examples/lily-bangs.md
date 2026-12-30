# Lily の前髪を作る

[1 束の作例](../../examples/lily-fringe.qr)で投影と奥行き調整を試し、[14 束の作例](../../examples/lily-bangs.qr)で頭部に合わせた前髪を確認できます。Lily のモデルと制作資料は同梱していません。手元に素材がない場合は [Scout の画像に毛束を投影する例](../modeling/curve.md)を使えます。

## 必要な素材

PNG は `local/lily-references/` に置きます。前髪には正面と左右の 3 枚、全身の位置合わせには背面を加えた 4 枚を使います。`.blend` から GLB を作る場合は Blender、作業コピーや単体表示の生成、旧前髪の除外には Python 3 が必要です。

### 作例と編集先

| コマンド（括弧内は従来名） | 表示内容 | PNG | 読み込む GLB（`local/` 内） | 編集するファイル |
|---|---|---:|---|---|
| `make lily-reference`（`reference`） | 素体と画像の位置合わせ | 4 | `plain-base.glb` | `examples/lily-reference.qr` |
| `make lily` | 衣装付きモデルと画像の位置合わせ | 4 | `lily.glb` | `local/lily-reference.qr` |
| `make lily-fringe`（`fringe`） | 1 束の輪郭 | 3 | なし | `examples/lily-fringe.qr` |
| `make lily-variants`（`variants`） | 同じ 1 束の奥行き 3 案 | 3 | なし | `examples/lily-fringe.qr` |
| `make lily-overlay`（`fringe-lily`） | 既存の髪に水色の 1 束を追加 | 3 | `lily.glb` | `local/lily-fringe.qr` |
| `make lily-bangs`（`bangs`） | 旧前髪を 14 束に差し替える | 3 | `lily-bangs-base.glb` | `examples/lily-bangs.qr` |
| `make lily-bangs-only`（`bangs-only`） | 14 束だけの輪郭 | 3 | なし | `examples/lily-bangs.qr` |

`make lily` は初回だけ `examples/lily-reference.qr` の読み込み先を衣装付き GLB に変更してコピーします。`make lily-overlay` は初回だけ `examples/lily-fringe.qr` の `main` を `isolated` に、`on_lily` を `main` に変更してコピーします。以後は `local/` の編集を維持します。新しい作例との差は次のコマンドで確認できます。`diff` の終了コード 1 は差があることを意味します。

```sh
python3 scripts/prepare-example.py dressed examples/lily-reference.qr | diff -u local/lily-reference.qr -
python3 scripts/prepare-example.py overlay examples/lily-fringe.qr | diff -u local/lily-fringe.qr -
```

### Blender と GLB の条件

[素体の変換](character-deformation.md)には `local/plain-base.blend`、衣装付きモデルには `local/lily.blend` を使います。変換コマンドは入力の `.blend` を必要とします。GLB を用意済みなら、[作例の一覧](../getting-started.md#作例の一覧)にある `make view MODEL=...` で直接開けます。

| 工程 | 検査と処理 |
|---|---|
| `make local/lily.glb` | [変換スクリプト](../../scripts/export-preview.py)の `lily` 設定。単位と材質は素体と同じ。表示中の衣装付き胴体と `Head` が必要。裏面を使う輪郭用の殻が両面描画で本体を隠すため、`Outline` モディファイアを変換中だけ無効にする。照合用 JSON は素体だけに出力 |
| `make local/lily-bangs-base.glb` | [前髪の除外](../../scripts/lily-bangs-base.py)には、シーン直下に子のないノードだけが並び、`Head`、旧前髪、旧こめかみの束が各 1 個必要。後者 2 個を表示対象から外したコピーを作り、メッシュデータと元の GLB を保つ |
| [虹彩の検査](#目の見え方を検査する) | `Head`、側髪、リボンが残り、旧前髪と旧こめかみの束が消えていることを確認。`Iris.L` と `Iris.R` の描画頂点が必要 |

名前は空白も含めて完全一致です。下は順に衣装付き胴体、旧前髪、旧こめかみの束、側髪、リボンです。

```text
03C  |  Body • dressed
Hair  |  Fringe
Hair  |  Temple locks
Hair  |  Side locks
Hair  |  Ribbons
```

### 画像の位置合わせと左右

元画像は 1086 × 1448 px の正投影です。左上の角から右へ u、下へ v を測ります。靴底から髪の上端までの実寸は全方向で 1582 mm です。`left` と `right` は人物が画面上で向く方向です。

| ファイル・登録名 | 視線 | カメラ位置 | 床の中央 `origin`（px） | 上端 `top`（px） | 人物と正面画像の対応 |
|---|---|---|---|---:|---|
| `image-front.png`・`front` | −Z | +Z | (543.5, 1314) | 114 | 画像の左（−X）は人物の右、画像の右（+X）は人物の左 |
| `image-left.png`・`left` | −X | +X | (545, 1344) | 132 | 人物の左、`Iris.L`。正面画像の右。`--camera right` と同じ側 |
| `image-right.png`・`right` | +X | −X | (538, 1344) | 132 | 人物の右、`Iris.R`。正面画像の左 |
| `image-back.png`・`back` | +Z | −Z | (543.5, 1346) | 129 | 背面。位置合わせの作例だけで使用 |

別の画像を使う場合は、同じ姿勢・水平な視線で撮影し、各方向で床の中央と上端の v 座標を測り直します。`orthographic_height` の `origin`、`top`、`height` と視線を更新し、[縮尺](../modeling/reference.md#基準点と縮尺を決める)を確認します。髪の制御点も新しい原寸画像から取り直してください。共通する 3 方向の登録値は、位置合わせ・1 束・14 束の作例で揃えます。

### 補助曲面と撮影範囲

両方の前髪作例の `hair_shell()` は、頭部を包むカプセルです。中心は (0, 1395, −3) mm、半径は (113, 127, 126) mm、直線部は 120 mm です。上の丸みは Y = 1395 + 120 / 2 = 1455 mm から始まります。別の頭部では正面と側面の輪郭に中心・半径・直線部を合わせます。

`--frame-mm` は切り取る範囲の中心 (X, Y, Z) と高さです。撮影対象の上下端の中点に中心を置き、候補全体が収まる余白を加えて高さを決めます。比較中は固定します。

| 対象 | 中心（mm） | 高さ（mm） |
|---|---|---:|
| 1 束または元の髪に重ねた 1 束 | (0, 1460, 0) | 350 |
| 1 束の奥行き比較 | (−18, 1477, 62) | 242 |
| 衣装付きの 14 束 | (0, 1440, 15) | 355 |
| 14 束の単体表示 | (0, 1465, 60) | 280 |
| 中央の毛先の比較 | (0, 1440, 98) | 168 |

## 1 束の奥行きを決める

`make lily-fringe` で開き、`[` と `]` で正面と側面を切り替えます。`fringe_path` は正面の 4 点を頭部に沿う補助曲面 `hair_shell()` に投影します。`tipDepth` は最後の点だけの奥行き補正です。最初の 3 点は単独表示では補正なし、衣装付きモデルに重ねる `on_lily` では既存の髪を避けるため手前へ 7、18、12 mm 移動します。

```sh
.build/release/quarry variants examples/lily-fringe.qr \
  --param tipDepth --values -10mm,0mm,+10mm \
  --reference front,left --frame-mm -18,1477,62,242 \
  --width 768 --height 768 --contour --opacity 0.55 \
  --output output/lily-variants
```

`make lily-variants` でも同じ条件で比較できます。[CLI の JSON](../cli.md#結果の読み方) にある `comparison` を開きます。青い丸が毛束の終点です。正面ではどの案も元画像の (480, 234) px に重なり、`left` では +10 mm ごとに約 7.66 px 左へ動きます。`candidates[i].images[j].strandEndPX` は元画像上の座標です。

### 1 束の先端と検査の許容差

- 正面の第 4 制御点は (480, 234) px です。縮尺は 1582 / (1314 − 114) = 1582 / 1200 mm/px です。床の中央との差から X = (480 − 543.5) × 1582 / 1200 ≈ −83.714 mm、Y = (1314 − 234) × 1582 / 1200 = 1423.8 mm になります。
- 三角形になった補助曲面との交点は Z ≈ 81.633 mm です。撮影テストはこの点の近くに高さ 42 mm の範囲 `-83.714,1423.8,81.632,42` を固定します。
- `left` の横座標は `545 − Z × 1212 / 1582`（Z は mm）です。深さを 10 mm 増すと 10 × 1212 / 1582 ≈ 7.66 px 左へ動きます。−10、0、+10 mm の期待値は 490.12、482.46、474.80 px、縦座標は 253.20 px です。
- [形状の検査](../../crates/quarry-core/tests/curve.rs)では、曲面の三角形分割による理論値との差を Z で 0.05 mm、丸めた側面の横座標との差を 0.01 px まで許容します。[撮影の検査](../../Tests/QuarryTests/CurveTests.swift)では元画像への再投影を 0.005 px の精度で照合します。毛先が 1 画素より細くなるため、最後に明るく写った行の画素中心と投影点の差は、出力画像の各軸で 4 px 未満とします。

## 前髪全体を確認する

編集するファイルは `examples/lily-bangs.qr` です。`make lily-bangs-only` は本体を読み込んで回転する式が 1 か所だけあることを検査し、その式を除いた `output/lily-bangs-only.qr` を生成して開きます。表示用ファイルは再生成時に置き換わります。単体表示中に元の作例を編集したら、別のターミナルで `make output/lily-bangs-only.qr` を実行して更新します。

- 正面から見える 12 束は共通の `hair_shell()` に投影します。分け目から側頭部へ回り込む 2 束は `parting` の `curve` で空間上に配置します。
- 奥行きの調整では、各先端の既定値からの差を中間点にも配分して、急な折れを抑えます。

| `main` の引数 | 既定値 | 調整箇所 |
|---|---:|---|
| `tipDepth` | −20 mm | 中央の長い束 `center`。末尾の 3 点に `tipDelta` の 18%、53%、100% を配分 |
| `lift` | −3 mm | 交差する `sweep` と細い `wisp`。先端は `liftDelta` の 100%、直前はそれぞれ 42%、48%。`wisp` の先端はさらに 4 mm 手前 |
| `openingPX` | 0 px | `imageLeftBrow` と `imageRightBrow` の開き。正の値で毛先が外に動く |
| `tuck` | −25 mm | 頬に沿う 2 束 `curl`。末尾の 2 点に `tuckDelta` の 50%、100% を配分 |
| `turn` | 0° | モデル全体の Y 軸回転。照明に対する向きも変わる |

`make lily-bangs` のウィンドウを開いたまま、中央の毛先を比較します。

```sh
.build/release/quarry variants examples/lily-bangs.qr \
  --param tipDepth --values -24mm,-20mm,-14mm --reference front,left \
  --frame-mm 0,1440,98,168 --width 704 --height 624 --opacity 0 \
  --output output/lily-bangs
```

中央の列が既定値です。毛束が複数ある場合、CLI は個別の毛先座標を返しません。正面と左向きの画像で、中央の毛先と目の位置関係を見比べます。

## 目の見え方を検査する

顔と毛束の間に隙間があっても、横から見ると毛束が目を隠すことがあります。[Swift のテスト](../../Tests/QuarryTests/CurveTests.swift)では、回転角 0 の完成形から、元の GLB と三角形の頂点座標が一致する分を枚数ごとに差し引きます。ほかの装飾の追加などで残りの枚数が 14 束分の 32,576 枚と異なる場合は、遮蔽の検査に進む前にエラーを返します。

追加された前髪を対象に、虹彩の描画頂点からカメラに向けて平行なレイを飛ばします。正面では両目、+X 側では `Iris.L`、−X 側では `Iris.R` のどのレイも、既定の前髪に当たらないことを確認します。既存の髪やまぶたは対象外です。

素材がない場合も、合成三角形を使って、目の手前だけが遮ることを検査します。実素材での検査は静止姿勢の頂点サンプルに限ります。画像上の面積比や動作中の干渉は判定しません。[Rust のテスト](../../crates/quarry-core/tests/curve.rs)は外部素材なしで、閉じた形状、面の向き、法線、毛先の投影位置を確認します。

```sh
cargo test --locked -p quarry-core --test curve lily_full
make local/lily-bangs-base.glb core
swift test --filter CurveTests.testLilyBangsLeaveTheIrisesClear
```

速度を比較する手順は[候補比較の性能測定](../development/testing.md#候補比較の性能測定)を参照してください。

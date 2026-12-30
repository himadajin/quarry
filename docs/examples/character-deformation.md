# 素体の頬と顎を調整する

[plain-face.qr](../../examples/plain-face.qr) は、口と目の周囲を保ちながら頬の張り、顎の幅、顎先の長さを調整する作例です。素体は同梱していません。外部素材がない場合は[球の局所変形](../modeling/selection.md)で同じ重みの仕組みを試せます。

## 素体を用意する

`local/plain-base.blend` と Blender を用意します。変換前に入力ファイルを開き、次を確認してください。

| 確認箇所 | 条件 |
|---|---|
| オブジェクト | `Body` と `Head` が表示中のメッシュ。現在のシーンで表示中のほかのメッシュも出力対象 |
| 単位 | シーンの `scale_length` が 1。Blender の 1 単位を 1 m として扱う |
| 材質 | 面のある各メッシュに材質を割り当てる。未使用も含め、空のスロットは埋めるか削除する |
| 姿勢 | モディファイアと姿勢を適用した静止状態を使う。面のないメッシュは除外する |

```sh
make plain-base
make face
```

`make plain-base` は [変換スクリプト](../../scripts/export-preview.py)の `plain` 設定で、`local/plain-base.glb` とテスト用の `local/plain-base.json` を生成します。どちらか一方がない場合や、入力・スクリプトより古い場合は両方を再生成します。JSON は[編集頂点の照合](../development/geometry.md#glb-の変換)に使います。`.blend` には保存しません。Blender の実行ファイルは Make 変数 `BLENDER` で指定できます。

`make face` は顔の中心 (0, 1415, 0) mm と高さ 258 mm で開きます。**F** で全身、**R** で顔に戻ります。変形前の素体だけを確認するには `make view MODEL=examples/plain-base.qr` を使います。

### 別の素体を使う場合

表示中のメッシュの名前が違う場合は、次のように `--body` と `--head` を指定できます。`local/other.blend`、`Torso`、`Face` を手元のファイルと名前に置き換えてください。

```sh
mkdir -p output
/Applications/Blender.app/Contents/MacOS/Blender -b --factory-startup --disable-autoexec \
  local/other.blend --python-exit-code 1 --python scripts/export-preview.py -- \
  plain output/other.glb --body Torso --head Face
cp -n examples/plain-face.qr output/other-face.qr
```

このオプションで変わるのは変換前の名前の検査です。GLB に残るのは入力時の名前です。`output/other-face.qr` の読み込み先を `load_mesh("other.glb")` に変更し、`select_part` と `select_material` の名前、楕円体の中心と半径を変換後のモデルに合わせます。`make view MODEL=output/other-face.qr` で開きます。

## 変形範囲を確認する

`main` の `masks` を 1 にすると、頬はオレンジ、顎の左右は水色、顎先は紫で表示されます。`masks` を 0 に戻すと元の色を確認できます。

1. `Head` のうちマテリアル名が `01a  Skin | Face` の範囲に限定し、口元の重みを反転して掛けます。名前の空白も一致させます。
2. 正面を向いた人物の左（+X）と右（−X）に対称な楕円体を置き、`pair` でまとめて左右の頬と顎を選びます。顎先は中央の楕円体で選びます。
3. 同じ基準形状で作った 3 つの選択を使い、頬の膨張、顎の拡縮、顎先の移動を順に適用します。

| 引数 | 既定値 | 変形しない値 | 効果 |
|---|---|---|---|
| `cheek` | `mm(2.5)` | `0` | 頬を法線方向へ押し出す |
| `jaw` | `0.92` | `1` | X 座標を中心面に向かって縮める |
| `chin` | `mm(1.5)` | `0` | 顎先を下げる |

## 同じ画角で比較する

`make face` のウィンドウを開いた状態で実行します。

```sh
.build/release/quarry look examples/plain-face.qr --camera front \
  --frame-mm 0,1415,0,258 --width 680 --height 780
.build/release/quarry variants examples/plain-face.qr --param jaw \
  --values 1,0.96,0.92 --camera front,right --frame-mm 0,1415,0,258 \
  --width 680 --height 780 --output output/jaw
```

顎幅以外の値を固定して比較します。`jaw` が 1 の列にも頬と顎先の設定は反映されます。

## 変形を検査する

[変形テスト](../../Tests/QuarryTests/SelectionTests.swift)は、顎幅が中心に向かって縮まり、顎先が下がることと、法線の長さや継ぎ目を検査します。変形した三角形は、変形前後の面法線の内積が正で、面積が元の 10% を超えることを確認します。自己交差の検出は含みません。

次はこの素体の静止姿勢と既定値に固有の合格条件です。別の素体に適用する場合は、保護領域としきい値も測り直してください。

- 顔の皮膚以外、目の周辺を含む Y が 1363 mm 以上の範囲、唇の周辺（|X| が 15 mm 以下、Y が 1323〜1335 mm、Z が 78 mm 超）では編集頂点を動かしません。
- 両頬で 2.4 mm を超えて前・外側に動く点があり、頬と顎先の最大変位はそれぞれ 2.5 mm、1.5 mm（許容差 0.001 mm）です。顎幅の片側の最大変位は 2 mm を超えます。
- 3 つの変形を重ねて移動する点は、全編集頂点の 1 割未満です。

[素体とビルド環境](../development/testing.md)を準備してから次のコマンドを実行します。出力の `plain-face:` で移動した編集頂点数、変形した三角形数、各変形の最大変位を確認できます。

```sh
make plain-base core
swift test --filter SelectionTests
```

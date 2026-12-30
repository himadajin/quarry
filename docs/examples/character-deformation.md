# 素体の頬と顎を調整する

[plain-face.qr](../../examples/plain-face.qr) は、口と目の周囲を保ちながら頬の張り、顎の幅、顎先の長さを調整する作例です。素体は同梱していません。外部素材がない場合は[球の局所変形](../modeling/selection.md)で同じ重みの仕組みを試せます。

## 素体を用意する

`local/plain-base.blend` と Blender が必要です。別の素体を使う場合は、作例のノード名、マテリアル名、各範囲の中心と半径をモデルに合わせて変更してください。

```sh
make plain-base
make face
```

`make plain-base` は [Blender の変換スクリプト](../../scripts/export-plain-base.py)を使い、表示中のメッシュにモディファイアと現在の姿勢を適用して `local/plain-base.glb` とテスト用の `local/plain-base.json` を生成します。変換元の `.blend` は保存しません。Blender の実行ファイルは Make 変数 `BLENDER` で指定できます。

`make face` は顔を拡大して開きます。**F** で全身、**R** で顔に戻ります。変形前の素体だけを確認するには `make view MODEL=examples/plain-base.qr` を使います。

## 変形範囲を確認する

`main` の `masks` を 1 にすると、頬はオレンジ、顎の左右は水色、顎先は紫で表示されます。`masks` を 0 に戻すと元の色を確認できます。

1. `Head` のうちマテリアル名が `01a  Skin | Face` の範囲に限定し、口元の重みを反転して掛けます。名前の空白も一致させます。
2. 基準形状上の左右対称な楕円体を `pair` でまとめ、頬と顎の左右を選びます。顎先は中央の楕円体で選びます。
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

[変形テスト](../../Tests/QuarryTests/SelectionTests.swift)は保護領域の位置や移動方向を検査します。変形した三角形は、変形前後の面法線の内積が正で、面積が元の 10% を超えることを確認します。自己交差の検出は含みません。

[素体とビルド環境](../development/testing.md)を準備してから次のコマンドを実行します。出力の `plain-face:` で移動した編集頂点数、変形した三角形数、各変形の最大変位を確認できます。

```sh
make plain-base core
swift test --filter SelectionTests
```

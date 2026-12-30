# はじめに

[Scout](../examples/scout.qr) は球や円柱で組み立てたロボットです。目の間隔を調整して、正面と側面から結果を確認します。リポジトリに含まれるファイルだけで実行できます。

## 作業用のコピーを開く

[必要な開発環境](../README.md)を用意し、リポジトリのルートで次のコマンドを実行します。`output/` は Git の管理対象外です。コピーは初回だけ作成します。既存の作業を続ける場合は `cp` を省いてください。

```sh
mkdir -p output
cp -n examples/scout.qr output/scout.qr
make view MODEL=output/scout.qr
```

起動したターミナルはそのままにして、以下のコマンドは別のターミナルから同じディレクトリで実行します。ビューワーを使わずに画像だけ作る場合は `make render MODEL=examples/scout.qr PNG=output/scout.png` が使えます。

## 保存した結果を確認する

**1** キーで正面に切り替えます。エディターで `output/scout.qr` を開き、`main` の `eyeGap: Float = 12` を `eyeGap: Float = 16` に変えて保存します。ビューワーで両目が左右に 4 mm ずつ動きます。

`eyeGap` は顔の中央から片目の中心までの距離を mm 単位の数値で指定します。`at` が内部で `mm` を呼ぶので、引数には `16` と書きます。左右の目の中心間距離は 24 mm から 32 mm に広がります。

```sh
.build/release/quarry check output/scout.qr
.build/release/quarry look output/scout.qr --camera front --width 800 --output output/front.png
```

`check` で名前や型に誤りがないことを確認します。`look` は保存済みの入力を読み直し、正面から撮影した幅 800 px の画像を `output/front.png` に保存します。成功したら JSON の `image` が指すファイルを開きます。最新の入力にエラーがあるとウィンドウには直前の正常なモデルが残ります。失敗時は診断を確認し、修正して保存します。

## 一度に複数案を比較する

```sh
.build/release/quarry variants output/scout.qr \
  --param eyeGap --values 8,12,16 --camera front,right \
  --frame-mm 0,81,0,104 --width 512 --height 512 --output output/scout-views
```

JSON の `comparison` が比較画像のパスです。上段は正面、下段は +X 側からの画像です。左から `eyeGap` は 8、12、16、左右の目の中心間距離は 16、24、32 mm です。顔の中心を高さ 81 mm に固定しているので、各案を同じ縮尺で比較できます。

![Scout の比較画像。上段では左右の目の間隔が広がり、下段では横顔が揃っている](images/scout-views.png)

`variants` はソースやウィンドウのモデルを変更しません。例えば中央の案を採用する場合は `output/scout.qr` の `main` を `eyeGap: Float = 12` に戻して保存し、次のコマンドで `output/front.png` を撮り直します。

```sh
.build/release/quarry look output/scout.qr --camera front --width 800 --output output/front.png
```

作業を再開するときは `make view MODEL=output/scout.qr` で開きます。

## 作例の一覧

`make help` で各ターゲットの入力を確認できます。`MODEL` は `make view` と `make render`、`PNG` は `make render` に適用されます。ほかの作例用ターゲットは開くファイルが決まっています。

| ファイルと用途 | 同梱のみで描画 | 追加素材 | 確認用コマンド |
|---|---|---|---|
| [cube.qr](../examples/cube.qr)・長さの単位 | 可 | なし | `make view` |
| [scout.qr](../examples/scout.qr)・基本形状の組み立て | 可 | なし | `make scout-variants` |
| [selection.qr](../examples/selection.qr)・球の局所変形 | 可 | なし | `make view MODEL=examples/selection.qr` |
| [reference.qr](../examples/reference.qr)・画像との比較 | 可 | なし（同梱 PNG を使用） | `make scout-reference` |
| [curve.qr](../examples/curve.qr)・毛束のねじれ | 可 | なし | `make view MODEL=examples/curve.qr` |
| [plain-base.qr](../examples/plain-base.qr)・素体の読み込み | 要素材 | 素体 GLB | `make view MODEL=examples/plain-base.qr` |
| [plain-face.qr](../examples/plain-face.qr)・顔の変形 | 要素材 | 素体 GLB | `make view MODEL=examples/plain-face.qr` |
| [lily-reference.qr](../examples/lily-reference.qr)・素体と画像の位置合わせ | 要素材 | 素体 GLB と 4 方向の PNG | `make view MODEL=examples/lily-reference.qr` |
| [lily-fringe.qr](../examples/lily-fringe.qr)・1 束の奥行き | 要素材 | 3 方向の PNG | `make lily-fringe` |
| [lily-bangs.qr](../examples/lily-bangs.qr)・14 束と衣装付きモデル | 要素材 | 旧前髪を外した GLB と 3 方向の PNG | `make view MODEL=examples/lily-bangs.qr` |

後半の 5 例は任意です。[素体の変換](examples/character-deformation.md)と [Lily の素材と編集先](examples/lily-bangs.md)でファイル名と準備手順を確認してください。代わりに[球の変形](modeling/selection.md)や [Scout への毛束の投影](modeling/curve.md#画像から曲面へ投影する)も試せます。

## 作業用ファイルと画像

画像の相対パスは `.qr` の場所が基準です。`reference.qr` をコピーする場合は画像も同じ階層に置きます。

```sh
mkdir -p output
cp -n examples/reference.qr examples/scout-front.png output/
make view MODEL=output/reference.qr
```

`cp -n` は既存のファイルを維持します。この例で編集するのは `output/reference.qr` です。撮影結果や自動生成する表示用ファイルとは分けて管理してください。

- 上の[比較画像](images/scout-views.png)は `make scout-variants` で同梱の `scout.qr` を単独評価した一覧です。各視点は 512 × 512 px、見出しと余白を含む原寸は 1624 × 1280 px です。縮小せずに収録しています。
- [位置合わせ用の画像](../examples/scout-front.png)は同梱の Scout の正面を 264 × 352 px で撮影した原寸です。中心を (0, 75, 0) mm、縦の範囲を 176 mm とし、1 px を 0.5 mm に合わせています。次のコマンドで同じ構図を再現できます。

```sh
mkdir -p output
.build/release/quarry render examples/scout.qr --camera front --grid off \
  --frame-mm 0,75,0,176 --width 264 --height 352 --output output/scout-recreated.png
```

カメラの操作は[ビューワー](viewer.md)、撮影の設定や接続エラーは [CLI](cli.md)、ソースの書き方は[言語仕様](language.md)を参照してください。

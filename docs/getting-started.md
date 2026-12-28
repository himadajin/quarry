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

**1** キーで正面に切り替えます。Codex に次のように依頼します。

> output/scout.qr の main で eyeGap の既定値を 12 から 16 に変更し、保存したら起動中の Quarry から正面の画像を取得してください。

`eyeGap` は顔の中心から片目までの距離です。この作例では関数 `at` が数値を mm に変換します。左右の目の中心間距離は 24 mm から 32 mm に広がります。

```sh
.build/release/quarry check output/scout.qr
.build/release/quarry look output/scout.qr --camera front --width 800 --output output/front.png
```

`check` は静的な型や名前の誤りを検査します。`look` は保存済みの入力を読み直して撮影します。成功したら JSON の `image` を開きます。最新の入力にエラーがあるとウィンドウには直前の正常なモデルが残ります。失敗時は診断を確認し、修正して保存します。

## 一度に複数案を比較する

```sh
.build/release/quarry variants output/scout.qr \
  --param eyeGap --values 8,12,16 --camera front,right \
  --frame-mm 0,81,0,104 --width 512 --height 512 --output output/scout-views
```

JSON の `comparison` が比較画像のパスです。左から 8、12、16 mm、上段は正面、下段は +X 側からの画像です。顔の中心を高さ 81 mm に固定しているので、各案を同じ縮尺で比較できます。

![Scout の比較画像。上段では左右の目の間隔が広がり、下段では横顔が揃っている](images/scout-views.png)

`variants` はソースやウィンドウのモデルを変更しません。採用したい値を Codex に伝えて `main` の既定値に反映し、`look` で確認します。作業を再開するときは `make view MODEL=output/scout.qr` で開きます。

## 同梱の作例

別のモデルを開くには **⌘O** を押すか、`make view MODEL=ファイル名` で起動します。

| ファイル | 確認できること |
|---|---|
| [cube.qr](../examples/cube.qr) | 最小のプログラムと長さの単位 |
| [selection.qr](../examples/selection.qr) | 球の上部を引き伸ばし、選択範囲を着色する |
| [reference.qr](../examples/reference.qr) | Scout の画像と立体を重ね、輪郭を比較する |
| [curve.qr](../examples/curve.qr) | 曲線に沿って毛束を作る |

カメラの操作は[ビューワー](viewer.md)、撮影の設定や接続エラーは [CLI](cli.md)、ソースの書き方は[言語仕様](language.md)を参照してください。

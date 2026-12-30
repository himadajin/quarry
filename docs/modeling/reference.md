# Reference で画像とモデルを位置合わせする

`Reference` は、元画像の画素座標と 3D 空間を正投影で対応付けます。`make view MODEL=examples/reference.qr` で[同梱の Scout](../../examples/reference.qr)を開き、**C** で輪郭を比較できます。

## 基準点と縮尺を決める

[作業用のコピー](../getting-started.md#作業用ファイルと画像)と同じ方法で `output/` に [264 × 352 px の画像](../../examples/scout-front.png)を置き、次の Quarry Language（`.qr`）のファイル全体を `output/head.qr` に保存します。`make view MODEL=output/head.qr` で確認できます。

同梱の `reference.qr` と同じ位置合わせと頭部の中心を使う簡略版です。ここでは球だけを半径 42 mm で表示します。同梱例は既定の半径が 38 mm で、胴体と足も表示します。

```quarry
fn front() -> Reference {
    orthographic(image("scout-front.png"), direction: Vec3(0, 0, -1),
                 origin: Vec2(132, 326), scale: mm(0.5), name: "front")
}

fn references() -> Reference { front() }

fn main() -> Mesh {
    let center: Vec3 = front().unproject(Vec2(132, 164));
    sphere(mm(42)).translate(center)
}
```

1. `origin` はワールド原点が写る元画像の位置です。左上の角を (0, 0) として右に u、下に v が増えます。0 始まりの画素番号 (10, 20) の中心は両成分に 0.5 を足した (10.5, 20.5) です。この例では床の中央を (132, 326) に合わせます。
2. `direction` はカメラからモデルへ向かう視線です。正面は (0, 0, −1)、+X 側からは (−1, 0, 0) です。ゼロベクトルと Y 軸に平行な方向は指定できません。
3. `scale` は元画像 1 px に対応する長さです。0.5 mm/px なら床から 162 px 上の点は高さ 81 mm です。
4. `references()` で表示する画像を返します。複数の場合は `[Reference]` を返します。`name` は一意にします。省略時は拡張子を除いたファイル名です。

名前は UTF-8 で 1〜128 バイトです。制御文字、カンマ、先頭と末尾の空白は使えません。たとえば画像ファイルが `front, A.png` なら、`name: "front A"` を指定します。ビューワーと CLI は、合成済みの「が」と「か」に結合濁点を付けた表記のように、Unicode で正準等価な名前を同じ視点として扱います。

実物の高さが分かるときは `orthographic_height` が使えます。水平な視線で、床を `origin`、高さの基準となる点の v 座標を `top` とします。`top` は原画像の上端から測った座標で、床との差は `origin.y - top` です。縮尺は `height / (origin.y - top)` です。例えば高さ 1582 mm、床が 1314 px、上端が 114 px なら約 1.318 mm/px です。

## 奥行きを決める

`unproject` は指定した画素を通る視線上に点を置きます。`depth` が 0 ならワールド原点を通る視線に垂直な平面上、正ならカメラ側です。上の例の中心は (0, 81, 0) mm です。`depth: mm(15)` を加えると (0, 81, 15) mm になります。

`project` は 3D の点を元画像の座標へ戻します。上の 2 点は正面で同じ位置に写るため、奥行きは側面からも確認します。曲面上に複数点を置く場合は [project_curve](curve.md) を使えます。

## 撮影画像から元画像の座標を得る

```sh
.build/release/quarry look examples/reference.qr --reference front --width 528 --contour
```

このコマンドは冒頭の `examples/reference.qr` を開いた状態で実行します。`look` の JSON にある `mapping.topLeft` は出力画像の左上に対応する元画像の位置、`mapping.step` は出力 1 px 当たりの元画像の画素数です。出力内の位置 `p` は `topLeft + p × step` に対応します。切り抜きや余白がある場合もこの式を使えます。[ビューワー](../viewer.md)ではマウス位置を元画像の単位で直接確認できます。

## 画像の条件

単一画像の PNG または JPEG を使います。向きは画像データに適用し、回転をメタデータだけで指定しないでください。制限は各辺 8192 px、1 枚 16,777,216 画素、1 文書の異なる画像の合計 67,108,864 画素です。

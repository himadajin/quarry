# Curve から毛束を作る

曲線で中心線を決め、各制御点の幅と厚みを指定すると、`strand` が閉じたメッシュを作ります。`make view MODEL=examples/curve.qr` で[ねじれのある毛束](../../examples/curve.qr)を表示できます。

## 空間上に制御点を置く

Quarry Language（`.qr`）のファイル全体です。これは制御点 3 個、ねじれ 15° の簡略版です。同梱の `curve.qr` は 4 点、24° で、幅・厚み・色も異なります。

```quarry
fn path() -> Curve {
    curve([Vec3(0, mm(100), 0), Vec3(mm(15), mm(50), mm(8)), Vec3(0, 0, mm(20))],
          normal: Vec3(0, 0, 1))
}

fn main(twist: Float = deg(15)) -> Mesh {
    path().strand(widths: [mm(8), mm(25), 0],
                  thicknesses: [mm(4), mm(10), 0], twist: twist)
}
```

- `curve` は順に並んだ 2〜4096 点を通ります。隣の点と同じ位置は避けます。`normal` は根元の厚み方向の基準です。ゼロベクトルと最初の区間に平行な向きは使えません。
- 中心線だけを見るには `main` を `fn main() -> Curve { path() }` に置き換えます。表示用の太さは直径 1 mm です。
- `widths` と `thicknesses` は制御点の数に合わせます。値は楕円の全幅と全厚です。通常は両方とも正にします。始点または終点を一点に閉じるには、その点の両方を 0 にします。少なくとも 1 か所には太さが必要です。
- `twist` は根元から先端までのねじれ角です。省略すると 0 です。急な折れや過度な太さでは面が交差することがあるため、側面も確認します。

## 画像から曲面へ投影する

同梱の [Scout の画像](../../examples/scout-front.png)をコピーし、下の Quarry Language（`.qr`）のファイル全体を `output/scout-strand.qr` に保存します。`make view MODEL=output/scout-strand.qr` で頭部に見立てた球と、その手前に沿った毛束を表示できます。

```sh
mkdir -p output
cp -n examples/scout-front.png output/
```

```quarry
fn front() -> Reference {
    orthographic(image("scout-front.png"), Vec3(0, 0, -1), Vec2(132, 326), mm(0.5), name: "front")
}

fn references() -> Reference { front() }

fn main(tip: Float = mm(6)) -> [Mesh] {
    let head: Mesh = sphere(mm(42)).translate(Vec3(0, mm(81), 0));
    let pixels: [Vec2] = [Vec2(132, 94), Vec2(110, 120), Vec2(114, 159)];
    let path: Curve = front().project_curve(head, pixels, [mm(3), mm(5), tip]);
    let lock: Mesh = path.strand([mm(4), mm(12), 0], [mm(2), mm(5), 0]);
    [head, lock.paint(Color(0.1, 0.5, 1))]
}
```

`project_curve` は[元画像上の点](reference.md)ごとに、カメラに最も近い面との交点を取ります。第 4 引数の `offsets` は各交点から視線に沿った補正量です。正なら手前、負なら奥へ移します。面の傾きにかかわらず、投影元の画素位置を維持します。省略すると全点が 0 になります。

`missed the target surface` が出た場合は、診断にある参考画像の登録名と点番号（1 始まり）を見て、その点が投影先の輪郭内に入るように調整します。補正量は交点が見つかった後に適用されます。

投影に使う曲面を表示する必要がなければ、`main` から毛束だけを返せます。[Lily の作例](../examples/lily-bangs.md)では頭を包む補助曲面を使っています。

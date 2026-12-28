# CLI

リポジトリのルートで `make build` を実行すると `.build/release/quarry` ができます。`.build/release/quarry --help` で書式を確認できます。以下の `FILE` は `.qr` または `.glb` です。

| コマンド | 入力と用途 | 標準出力 |
|---|---|---|
| `check FILE` | ソースの静的検査、または GLB の読み込み検査 | 結果。GLB では編集頂点数、描画頂点数、三角形数、寸法も表示 |
| `view FILE` | [ビューワー](viewer.md)を起動して変更を監視 | ウィンドウで確認 |
| `render FILE --output FILE.png` | ディスク上のモデルを単独で評価して撮影 | パス、画像サイズ、三角形数 |
| `sessions` | 起動中のセッションを列挙 | `file`、`session`、`pid` の JSON 配列 |
| `look [FILE]` | 起動中のセッションから保存済みの最新版を撮影 | 画像パス、版情報などの JSON |
| `variants [FILE.qr] --param NAME --values V1,V2,...` | 数値引数を変えて比較 | 比較画像、測定値などの JSON |

`look` と `variants` では、接続できるセッションが 1 つのときだけファイル名を省略できます。自動化する場合は対象ファイルを明示してください。

## 単独で撮影する

```sh
mkdir -p output
.build/release/quarry check examples/reference.qr
.build/release/quarry render examples/reference.qr --reference front \
  --contour --height 704 --output output/contour.png
```

`.qr` の `check` は全関数を検査し、GLB や画像は読みません。外部素材を含めて検証するには `render` を使います。`render` と `look` の出力先は入力とは別の PNG にします。親ディレクトリを先に作ってください。指定した既存の PNG は成功時に置き換わります。

## 起動中のモデルを撮影する

`make view MODEL=examples/scout.qr` を実行したまま、別のターミナルで試します。

```sh
.build/release/quarry sessions
.build/release/quarry look examples/scout.qr --camera front --width 800
```

`look` は保存通知を待たずにソースと参照ファイルを再確認します。通常は表示中のカメラ、グリッド、描画サイズを使います。撮影オプションでウィンドウの表示は変わりません。

- 成功時は `image` の絶対パスを使います。`--output` を省略すると毎回新しい一時 PNG ができます。使用後の削除は呼び出し側で行います。
- `revision` は評価した版、`displayedRevision` は表示中の正常な版です。版番号は同じ `session` の中だけで比較します。
- 最新版に型エラーなどがあると、終了コード 1 で `error` と版情報を返し、`image` は返しません。既存の出力画像が残るため、ファイルの存在だけで成功を判定しないでください。

## 撮影オプション

| オプション | 使用できるコマンド | 意味 |
|---|---|---|
| `--frame-mm X,Y,Z,HEIGHT` | `view`、`render`、`look`、`variants` | 中心の 3 座標と縦の範囲を mm で指定し、正投影する。高さは 0.001 mm 以上 |
| `--reference NAME` | 同上 | `references()` にある画像と固定視点を使う。現在のパンとズームをリセットして撮影 |
| `--opacity N` | 同上 | 参考画像の濃度。0〜1。通常の重ね合わせは 0.45。0 でモデル単体 |
| `--contour` | 同上 | 参考画像にモデルの輪郭を重ねる。濃度指定がなければ 1 |
| `--camera ANGLE` | `render`、`look`、`variants` | `current` は現在の向き。`front`、`right`、`top` は +Z、+X、+Y 側から正投影 |
| `--grid on`、`--grid off` | `render`、`look`、`variants` | 床のグリッドを表示・非表示にする。`look` と `variants` の JSON の `grid` で確認可能 |
| `--width N`、`--height N` | `render`、`look`、`variants` | ピクセル単位。各辺 1〜8192、1 枚 16,777,216 画素まで |
| `--output PATH` | `render`、`look`、`variants` | 単一画像は PNG ファイル、候補比較は保存先の親ディレクトリ |

参考画像の向きは [Reference](modeling/reference.md) が決めます。同じ視点に別方向の `--camera` は指定できません。`--opacity` と `--contour` には有効な参考画像が必要です。`--frame-mm` があれば画像全体の代わりに指定範囲を写します。参考画像がない `view` と `render` で範囲を指定した場合は正面になります。

単独撮影の `current` は、参考画像があれば先頭の画像、なければモデル全体を表示します。`front`、`right`、`top` はモデルを基準にします。同じ比較に含めたほかの視点は画角に影響しません。画像なしの単独撮影の既定サイズは 1024 × 768 px です。`--reference` を指定すると原寸を基準にします。幅か高さの一方だけを指定したとき、固定画像は元画像、通常の `look` は表示領域の縦横比を保ちます。

グリッドの既定値は、セッションで参考画像名を指定せず `current` を撮影するときだけウィンドウの設定を引き継ぎ、ほかは非表示です。セッションの `front`、`right`、`top` は表示中の中心と倍率を引き継ぎます。単独撮影と揃えるには、方向、範囲、画像サイズを固定します。

```sh
.build/release/quarry render examples/cube.qr --camera top --frame-mm 0,0,0,220 --width 512 --height 512 --grid off --output top.png
```

## 複数案を比較する

```sh
.build/release/quarry variants examples/cube.qr --param size \
  --values 80mm,100mm,120mm --camera front,right \
  --frame-mm 0,0,0,150 --width 384 --height 384 --output output/cubes
```

- `--param` で `main` の `Float` または `Int` 引数を 1 つ選びます。後続の引数の既定値は上書き後の値で計算します。
- `--values` には 1〜16 個の数値を指定します。単位なしは引数に直接渡す値です。`mm`、`cm`、`deg` の接尾辞や `'mm(-10),mm(0),mm(10)'` も使えます。`Int` には ±(2⁵³−1) 以内の整数を指定します。
- `--camera` や `--reference` の名前をカンマで区切り、合計 4 視点まで指定できます。全候補の撮影条件は共通です。大きい候補が画面に収まらない場合は `--frame-mm` の高さを広げます。画像の合計は 134,217,728 画素までです。
- 指定したファイルが開いていればそのセッションを使います。開いていなければ単独で実行します。`--standalone` とファイル名を指定すると常に単独実行です。視点の省略時はセッションの現在のカメラ、単独実行では `render` の初期カメラを使います。
- 各候補はその要求内だけで有効です。採用する値はソースに反映してください。

### 結果の読み方

標準出力の `comparison` は一覧 PNG の絶対パスです。左から入力順の候補、上から指定順の視点です。`directory` は実行ごとに作成するフォルダ、`manifest` は撮影条件と測定値を保存した JSON のパスです。`--output` を省略すると一時領域を使います。

| JSON の項目 | 意味 |
|---|---|
| `session`、`revision` | セッションと評価版。単独実行ではソースの `sourceSHA256` が入る |
| `views` | 全案が共有する視点、画像サイズ、投影、参考画像と画素の対応 |
| `candidates[i].input`、`value` | 入力表記と単位変換後の数値 |
| `candidates[i].measurements` | 編集・描画頂点数、三角形数、境界と寸法（mm） |
| `candidates[i].images[j].image` | `directory` からの相対パス。一覧の文字や印を含まない個別 PNG |
| `candidates[i].error` | その案の評価エラー。失敗した案の `images` は空 |
| `evaluationMS`、`elapsedMS` | 各案の評価時間と比較処理全体の時間。[計測範囲](development/evaluation.md)を参照 |

毛束が 1 本のときは `measurements.strandEndMM` に終点のワールド座標、参考画像を使った視点では `images[j].strandEndPX` に元画像上の座標が入ります。終点が他の形状で隠れていても座標は得られます。

### エラーの扱い

通常のモデルを評価できない場合や、引数名・視点名が不明な場合は比較を開始できません。候補ごとの評価エラーは記録し、残りの候補を処理します。1 案以上成功すると終了コードは 0 です。全案失敗すると一覧 PNG は作らず、診断を返して 1 で終了します。

接続・引数のエラーでは JSON がない場合があります。終了コードと標準エラー出力も確認してください。`No active session` なら対象を `view` で開きます。`Permission denied` が出た場合は実行環境で Unix ドメインソケットへの接続が許可されているか確認します。

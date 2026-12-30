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
| `--frame-mm X,Y,Z,HEIGHT` | `view`、`render`、`look`、`variants` | 中心の 3 座標と縦の範囲を mm で指定し、正投影する。各座標は ±10¹⁰ mm 以内、高さは 0.001〜10¹⁰ mm。すべて有限値 |
| `--reference NAME` | 同上 | `references()` にある画像と固定視点を使う。現在のパンとズームをリセットして撮影 |
| `--opacity N` | 同上 | 参考画像の濃度。0〜1。通常の重ね合わせは 0.45。0 で画像を隠す。輪郭の濃度には影響しない |
| `--contour` | 同上 | モデルの輪郭を表示する。画像の濃度は省略時 1。`--opacity 0` でも輪郭は残る |
| `--camera ANGLE` | `render`、`look`、`variants` | `current` は現在の向き。`front`、`right`、`top` は +Z、+X、+Y 側から正投影 |
| `--grid on`、`--grid off` | `render`、`look`、`variants` | 床のグリッドを表示・非表示にする。`look` と `variants` の JSON の `grid` で確認可能 |
| `--width N`、`--height N` | `render`、`look`、`variants` | ピクセル単位。各辺 1〜8192、1 枚 16,777,216 画素まで |
| `--output PATH` | `render`、`look`、`variants` | 単一画像は PNG ファイル、候補比較は保存先の親ディレクトリ |

### 視点と撮影範囲

単一の撮影（`render`、`look`）で `--reference` を使う場合、`--camera` は省略するか `current` にします。`--opacity` と `--contour` には選択中または明示した[参考画像](modeling/reference.md)が必要です。撮影範囲を指定する `--frame-mm` は向きを変えず、指定した中心と高さで正投影にします。

| 指定 | 向きと構図 |
|---|---|
| セッションで `current`（既定） | ウィンドウの向きと構図を使用。選択中の参考画像も引き継ぐ |
| 単独実行で `current`、参考画像あり | `references()` の先頭の画像に正投影で合わせる |
| 単独実行で `current`、参考画像なし | 斜めから透視投影で全体を写す。`--frame-mm` があれば正面。GLB でも同じ |
| `--reference NAME` | 指定した画像の向きで画像全体を写す。`--frame-mm` があればその範囲に絞る |
| `--camera front`、`right`、`top` | 参考画像を外し、それぞれ +Z、+X、+Y 側から写す。下の `top` の例は上からの詳細撮影 |

単独実行で画像を使わない場合の既定サイズは 1024 × 768 px です。単独で選ばれた参考画像や明示した `--reference` では原寸、通常の `look` では表示領域を基準にします。幅か高さの一方だけを指定すると基準の縦横比を保ちます。

グリッドの既定値は、セッションで参考画像の登録名を指定せず `current` を撮影するときだけウィンドウの設定を引き継ぎ、ほかは非表示です。セッションの `front`、`right`、`top` は表示中の中心と倍率を引き継ぎます。単独撮影と揃えるには、方向、範囲、画像サイズを固定します。

```sh
mkdir -p output
.build/release/quarry render examples/cube.qr --camera top --frame-mm 0,0,0,220 --width 512 --height 512 --grid off --output output/top.png
```

## 複数案を比較する

```sh
.build/release/quarry variants examples/cube.qr --param size \
  --values 80mm,100mm,120mm --camera front,right \
  --frame-mm 0,0,0,150 --width 384 --height 384 --output output/cubes
```

- `--param` で `main` の `Float` または `Int` 引数を 1 つ選びます。名前は UTF-8 で最大 256 バイトです。後続の引数の既定値は上書き後の値で計算します。
- `--values` には 1〜16 個の数値を指定します。各値は前後の空白を取り除き、符号や単位を含めて UTF-8 で最大 64 バイトです。`5e-2` のような指数表記も使えます。単位なしは引数に直接渡す値です。`mm`、`cm`、`deg` の接尾辞や `'mm(-10),mm(0),mm(10)'` も使えます。`Int` には ±(2⁵³−1) 以内の整数を指定します。
- `--camera` や `--reference` の名前をカンマで区切り、合計 4 視点まで指定できます。全候補の撮影条件は共通です。大きい候補が画面に収まらない場合は `--frame-mm` の高さを広げます。画像の合計は 134,217,728 画素までです。
- 指定したファイルが開いていればそのセッションを使います。開いていなければ単独で実行します。`--standalone` とファイル名を指定すると常に単独実行です。視点の省略時はセッションの現在のカメラ、単独実行では `render` の初期カメラを使います。
- 各候補はその要求内だけで有効です。採用する値はソースに反映してください。

単一撮影と異なり、`variants` では `--camera` と `--reference` を引数順に追加できます。次の例の 3 視点は、正面カメラ、画像 `front` の固定視点、右カメラです。`--opacity` と `--contour` は全視点に適用して検査するため、画像を使わないプリセットが混在する場合は省略します。

```sh
.build/release/quarry variants examples/reference.qr --standalone \
  --param radius --values 36mm,38mm --camera front --reference front --camera right \
  --width 384 --height 512 --output output/references
```

### 結果の読み方

一覧 PNG の候補番号は 1 始まりです。左から入力順に 1 段最大 4 案、各案の上から視点順に配置します。5 案目は次の段の左端です。`--output` の下に実行ごとのディレクトリを作ります。省略時は一時領域を使います。

| キー | 標準出力の JSON | 保存した `manifest.json` |
|---|---|---|
| `directory`、`manifest` | 実行ディレクトリと保存した JSON の絶対パス | なし。JSON の親ディレクトリが基準 |
| `comparison` | 一覧 PNG の絶対パス | `comparison.png`。全案失敗時はどちらにもキーなし |
| `candidates[i].images[j].image` | 実行ディレクトリからの相対パス | 同じ相対パス。個別 PNG に一覧用の文字や印は付かない |

配列の添字 `i`（候補）と `j`（視点）は 0 始まりです。成功した案の `candidates[i].images[j]` と `views[j]` は同じ視点です。上の例では先頭 2 枚とも `view` が `front` です。ラベルは重複するので、添字で対応付けて `views[j].camera` と `views[j].reference` を確認してください。

| 共通の JSON キー | 意味 |
|---|---|
| `file`、`parameter` | 対象ファイルの絶対パスと変更した引数名 |
| `session`、`revision`、`displayedRevision` | セッション使用時の ID、評価版、表示版 |
| `sourceSHA256` | 単独実行時に読み込んだ `.qr` 本体のバイト列のハッシュ。外部 GLB や画像は含まない |
| `views[j].camera`、`views[j].reference`、`views[j].mapping` | カメラ指定、使用した参考画像の登録名、[元画像への座標変換](modeling/reference.md)。後ろの 2 項目は画像を使う視点のみ |
| `views[j].width`、`views[j].height`、`views[j].grid` | 画像の幅と高さ（px）、グリッドの有無 |
| `candidates[i].input`、`candidates[i].value` | 入力表記と単位変換後の数値 |
| `candidates[i].measurements` | `editVertices`、`drawVertices`、`triangles` は各頂点数と三角形数。`minimumMM`、`maximumMM`、`sizeMM` は境界ボックスの最小・最大座標と寸法 |
| `candidates[i].images[j].view` | 参考画像の登録名。画像を使わない場合はカメラ名 |
| `candidates[i].error` | その案の評価エラー。失敗した案の `candidates[i].images` は空 |
| `candidates[i].evaluationMS`、`elapsedMS` | 各案の形状評価と、比較準備から PNG 書き込み完了までの実経過時間（ms） |
| `candidates[i].evaluatedNodes`、`candidates[i].reusedProjections`、`processPeakResidentBytes` | 評価した形状ノード数、再利用した投影ノード数、評価プロセスの最大常駐メモリ。[計測範囲](development/evaluation.md#計測値)を参照 |

**終点の読み方**　出力全体で記録された終点がちょうど 1 つなら、`candidates[i].measurements.strandEndMM` に変形後のワールド座標 (X, Y, Z) が入ります。`strand` の尖った毛先、厚みがある終端の中心、`Curve` の表示用メッシュの終点が対象です。一覧の **Tip world Z** はこの Z 成分です。

さらに参考画像を使う視点では、`candidates[i].images[j].strandEndPX` に元画像上の (u, v) が入ります。一覧の **Tip in source** と青い丸が対応します。ほかの形状に隠れていても座標は得られます。終点が 0 個または複数なら、両方の座標と印を省略します。

### エラーの扱い

通常のモデルを評価できない場合や、引数名・視点名が不明な場合は比較を開始できません。候補ごとの評価エラーは記録し、残りの候補を処理します。1 案以上成功すると終了コードは 0 です。全案失敗すると一覧 PNG は作らず、診断を返して 1 で終了します。

接続・引数のエラーでは JSON がない場合があります。終了コードと標準エラー出力も確認してください。`No active session` なら `quarry sessions` で開いているファイルを調べ、対象を `view` で開きます。`Permission denied` が出た場合は実行環境で Unix ドメインソケットへの接続が許可されているか確認します。

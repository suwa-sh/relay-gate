---
schema_version: distillery.feedback-request/v1
feedback_id: 20261126_133210_impl_feedback_43850d68
created_at: 2026-11-26T13:32:10+09:00
source: distillery-impl
uc_id: 43850d68
---

# 実装からの変更要求

## CR-43850d68-001: 自作の runner が実行の指示書の保存ライブラリを呼ぶときの呼び方を定める

- severity: spec-gap
- related_ids: [SPEC-004-03, SPEC-003-03, SPEC-001-01, REQ-004]
- related_files: [docs/specs/latest/_cross-cutting/api/cli-command-contract.yaml, docs/specs/latest/実装切替業務/実装切替ジョブ実行フロー/execution-spec.json を確定保存する/spec.md, docs/specs/latest/実装切替業務/実装切替ジョブ実行フロー/execution-spec.json を確定保存する/tier-facade.md]

### 観測した事実

slot runner の「保存」の段(解決した実行先と自 slot の実装版を `facade/<run_id>/execution-spec.json` の `slots.<role>` 節として一度だけ保存する)を、共通ライブラリ `lib/runner-spec.sh` に実装した。標準の slot runner は、このライブラリを読み込んで使う。

呼び方は仕様に無かったため、実装者が次のように決めた。

| 項目 | 実装者が決めた内容 |
|---|---|
| 保存の入口 | 関数 `finalize_execution_spec <script> <run_id> <job_id> <role> <mode> [PARAM...]` |
| 呼ぶ前提 | 同じシェルで、解決の入口 `resolve_execution_target` と二重起動の判定 `runner_resolve_guard_existing_result` が戻り値 0 を返した後に呼ぶ。解決の結果の変数(`EXECUTION_TARGET_*`)を読む |
| 読む環境変数 | 解決の入口と同じ前提の 3 つ(`RELAY_GATE_CONFIG_DIR` / `RELAY_GATE_ARTIFACT_ROOT`(保存先の基準)/ `RELAY_GATE_LOG_DIR`(実行ログ))に加えて、`RAPID_CROSSCHECK_MODE`、自 slot の `BLUE_IMPL` / `GREEN_IMPL`、`RELAY_GATE_NOW`(設定時。`finalized_at` に使う) |
| 読み込み | `lib/runner-spec.sh` を読み込むと、解決のライブラリ(`lib/runner-resolve.sh` と同じ関数)が未読み込みなら一緒に読まれる。既に読み込まれていれば読み直さない(解決の結果を消さないため) |
| 保存した・既にあったとき | 戻り値 0。保存先のパスを変数 `RUNNER_SPEC_URI` で受け取る |
| 保存しなかったとき | 戻り値が 0 以外。runner が終える値(2 または 6)を変数 `RUNNER_SPEC_EXIT_CODE` で受け取る。Runner Result は関数の中で揃え済み(解決の入口の `RUNNER_RESOLVE_EXIT_CODE` と同じ形) |
| 読み込んだときの性質 | 読み込む側のシェルの設定(set のオプション)と trap を変えない。プロセスの stdout / stderr に何も出さない |

機能の完了条件のシナリオ(ティア単位)のうち 3 件は、保存に成功したときの終了コード 0 を求める。一方、標準の slot runner のプロセスとしての終了コードは、後続の機能(実装スクリプトを実行して Runner Result を出力する)ができるまで仮の値 6 になる。このため、ティア単位のシナリオ 7 件は、runner を起動せずにこの関数を直接呼び、戻り値と `RUNNER_SPEC_EXIT_CODE` で判定している。テストは、実装者が決めた関数の名前と変数の名前に頼っている。

独立した検証は、この判断を「仕様に記載なし(矛盾なし)」と判定した。根拠として、CLI 契約が `runner-spec.sh` の呼び方を「まだ定めていない」としている点を挙げた。

### 現在の仕様と問題

仕様の記述は次のとおり。

| 場所 | 記述 |
|---|---|
| CLI 契約の標準の slot runner(自作の runner の項) | 自作の runner は、relay-gate が提供する共通ライブラリ 4 ファイル(`runner-resolve.sh` / `runner-spec.sh` / `runner-result.sh` / `runner-notify.sh`)を読み込んで使える、と書く |
| 同じ項の続き | 4 ファイルのうち `runner-resolve.sh` の呼び方だけを、自作の runner へ約束する入口として定める。残りの 3 ファイルの呼び方は「まだ定めていない」 |
| 共通ライブラリの約束(解決の入口)の対象外 | `runner-spec.sh` / `runner-result.sh` / `runner-notify.sh` の呼び方は、約束の対象外(まだ定めていない) |
| この機能の spec.md(計算ルール一覧) | 処理の担い手として `finalize_execution_spec`(usecase)と `save_slot_spec_once`(repository)の名前を挙げる。引数、結果の受け取り方、失敗の知らせ方は書いていない |

問題は 2 点ある。

- 自作の runner は「`runner-spec.sh` を読み込んで使える」とされているが、呼び方が書かれていない。runner を自作する利用者は、ライブラリのソースを読まないと保存の段を使えない。解決の段(`runner-resolve.sh`)は呼び方が約束されており、保存の段だけが同じ扱いになっていない
- 実装者が決めた呼び方を後で変えると、自作の runner とテストが動かなくなる。変えてよい範囲が決まっていない

元の方針資料は、`execution-spec.json` を run 開始時に一度だけ確定してリラン時の正本にすること、起動方式の違いを runner に閉じ込めることを書く。共通ライブラリの記載は無い。どの案も方針と食い違わない。

### 変更してほしいこと

共通ライブラリ `lib/runner-spec.sh` を、自作の runner へ約束する入口として扱うかどうかを定める。選択肢は次のとおり。推奨は案 A。

| 案 | 内容 | 利点 | 欠点 |
|---|---|---|---|
| A(推奨) | 約束する入口として、呼び方を仕様に書く。書くのは、保存の入口の名前・引数・呼ぶ前提(解決と二重起動の判定の後)・読む環境変数・結果の受け取り方(`RUNNER_SPEC_URI` / `RUNNER_SPEC_EXIT_CODE`)・保存しなかったときの値(2 / 6)と Runner Result の揃え方・読み込んだときの性質。内容は、上の表(いまの実装)のとおりとする。解決の入口の約束と同じく、後方互換を保つ対象にする | 実装とテストが変わらない。自作の runner が、ソースを読まずに標準の slot runner と同じ保存を使える。解決の段と同じ扱いになる | 書いた呼び方は、後で変えにくくなる |
| B | 約束しないと仕様に書く。保存の関数は relay-gate の内部のもので、自作の runner が満たすのは runner の起動の引数と成果物(`execution-spec.json` を含む)の約束だけ、とする。「`runner-spec.sh` を読み込んで使える」の記述は外す | 仕様が軽い。内部を自由に変えられる | 自作の runner は、lock・一時ファイル・一度きりの節の追加を自分で作ることになる。関数を直接呼んでいるテストの扱いも見直しになる |

案 A の場合、保存の段の規則(lock の取り方、節の追加、エラーの文言)の正本は、この機能の仕様と runner の起動の約束のままとし、新しく書くのは呼び方だけとする。残りの共通ライブラリ 2 ファイル(結果の出力、完了の通知)は、この要求の対象外とする。

### 完了条件

- 共通ライブラリ `lib/runner-spec.sh` の関数が、自作の runner へ約束する入口かどうかが、仕様から 1 つに決まる
- 案 A の場合、保存の入口の名前・引数・呼ぶ前提・読む環境変数・結果の受け取り方・保存しなかったときの値が、仕様から読み取れる
- 案 B の場合、約束しないことが仕様から読み取れ、自作の runner の項の「読み込んで使える」という記述と食い違わない

## CR-43850d68-002: facade を介さずに slot runner を起動したとき、照合モード RAPID_CROSSCHECK_MODE が無い・範囲外の場合の扱いを定める

- severity: spec-gap
- related_ids: [SPEC-004-03, REQ-004]
- related_files: [docs/specs/latest/_cross-cutting/api/cli-command-contract.yaml, docs/specs/latest/実装切替業務/実装切替ジョブ実行フロー/execution-spec.json を確定保存する/spec.md, docs/specs/latest/実装切替業務/実装切替ジョブ実行フロー/execution-spec.json を確定保存する/tier-facade.md]

### 観測した事実

slot runner の「保存」の段は、環境変数 `RAPID_CROSSCHECK_MODE` の値を `execution-spec.json` の run 単位キー `rapid_crosscheck_mode` に書く。facade.sh は feature-flag.env を検査した後の値を必ず渡すため、facade 経由の起動では値が無い・範囲外になることはない。値が無い・範囲外になるのは、facade を介さずに runner を直接起動した場合だけである。

この場合の扱いは仕様に無かったため、実装者が次のように決めた。

| 項目 | 実装者が決めた内容 |
|---|---|
| 扱い | 自 slot の `BLUE_IMPL` / `GREEN_IMPL` の欠落と同じ設定検証エラーにする。Runner Result を揃えて `exitcode.txt` に 2 を書き、runner は終了コード 2 で終える。`execution-spec.json` は作らず、既にあるファイルも変えない(null や既定値で埋めて保存しない) |
| 対象 | 通常起動(`--execution-spec` 無し)の保存の段。復元起動は保存しないため対象外 |
| 未設定・空のときの stderr.log の行 | `error: option required option=RAPID_CROSSCHECK_MODE` |
| 範囲外(foreground / background / off 以外)のときの stderr.log の行 | `error: invalid value env=RAPID_CROSSCHECK_MODE value=<値>`(値は表示用に安全な形へ直す) |
| hint の行 | 付けない |
| 検査の順 | 自 slot の `*_IMPL` → `RAPID_CROSSCHECK_MODE` の順に確かめ、最初に当たった 1 つだけを stderr.log に出す。どちらも既存の `execution-spec.json` を読むより先に行う。このため、自 slot の節が既にある再起動でも、`RAPID_CROSSCHECK_MODE` が不正なら終了コード 2 になる |

経緯は次のとおり。

- 最初の実装は、値が無いと `rapid_crosscheck_mode` に null を保存していた。独立した検証が「仕様では必須の列挙」と指摘し、差し戻した
- 前の機能のシナリオの step が、facade を介さずに runner を起動するときに `RAPID_CROSSCHECK_MODE` を渡しておらず、上の検査で終了コード 2 になった。step 側に facade と同じ形で値を渡すよう直した
- 独立した検証は、上の 3 つの判断をいずれも「仕様に記載なし(矛盾なし)」と判定した
- 利用者は最終確認で、この 3 つの判断を「実装ではなく仕様で決める」として却下した。実装は、仕様が決まるまでいまの判断のまま変えない

### 現在の仕様と問題

仕様の記述は次のとおり。

| 場所 | 記述 |
|---|---|
| この機能の spec.md(execution-spec.json のスキーマ) | `rapid_crosscheck_mode` は `foreground` / `background` / `off` のいずれか(facade から環境変数で渡された値) |
| この機能の tier-facade.md(環境変数・バリデーション) | 通常起動で自 slot の `*_IMPL` が未設定・空なら設定検証エラー(`exitcode.txt`=2、`error: option required option=GREEN_IMPL`)。`RAPID_CROSSCHECK_MODE` の検査は書いていない |
| CLI 契約の slot runner の終了コード 2 の条件 | 自 slot の `*_IMPL` の未設定・空、`RAPID_CROSSCHECK_MODE` が off 以外のときの `RAPID_CROSSCHECK_RUNNER` の欠落などを挙げる。`RAPID_CROSSCHECK_MODE` 自体の未設定・空・範囲外は無い |
| CLI 契約の slot runner の環境変数 | facade.sh / background-rerun.sh から `RAPID_CROSSCHECK_MODE` を受け取る。受け取れなかったときの扱いは書いていない |
| CLI 契約の facade.sh | feature-flag.env の範囲外の値は `error: invalid value key=RAPID_CROSSCHECK_MODE value=<値>` と `hint: use foreground, background or off` の 2 行で終了コード 2。これは feature-flag.env のキーの検査で、runner は feature-flag.env を読まない |

問題は 3 点ある。

- 必須の値が runner に届かなかったとき、止めるのか、何かの値で保存するのかが決まっていない。値の無い `rapid_crosscheck_mode` を保存すると、リランの正本になる `execution-spec.json` が仕様の列挙に合わなくなる
- その場合の終了コードと stderr.log の文言が決まっていない。runner を自作する利用者や運用者が、facade を介さない起動の失敗を仕様から読み取れない
- 検査の順(自 slot の `*_IMPL` との順、既存の節がある再起動との順)が決まっていない。値が 2 つとも欠けたときにどちらの行が出るか、再起動で止まるかどうかが実装ごとに変わりうる

元の方針資料との照合の結果は次のとおり。

- `RAPID_CROSSCHECK_MODE` は feature flag の設定で、`foreground` / `background` / `off` の 3 値をとる。runner はこの値で、完了通知を送るか・速報の管理 DB に書くかを決める(`off` は送らず書かない)。値が無い・範囲外では、runner はどちらにするかを決められない
- `off` は、運用者が feature flag で速報クロスチェックを止めるための値として書かれている。値が無いことを `off` とみなすと、運用者が選んでいないのに速報クロスチェックが止まる
- `execution-spec.json` は run 開始時に一度だけ確定し、リラン時の正本として使う。値の無い記録を確定すると、正本が欠ける
- facade を介さずに runner を起動する場合の記載は無い

### 変更してほしいこと

facade を介さずに slot runner を起動したとき、`RAPID_CROSSCHECK_MODE` が未設定・空・範囲外の場合の扱い、stderr.log の文言、検査の順を仕様で定める。選択肢は次のとおり。推奨は案 A。

| 案 | 内容 | 利点 | 欠点 |
|---|---|---|---|
| A(推奨) | 設定検証エラーとして止める。内容は上の表(いまの実装)のとおり。扱い = 終了コード 2、`exitcode.txt`=2 を含む Runner Result を揃え、`execution-spec.json` を作らず既存のファイルも変えない。文言 = 未設定・空は `error: option required option=RAPID_CROSSCHECK_MODE`、範囲外は `error: invalid value env=RAPID_CROSSCHECK_MODE value=<値>`、hint の行なし(自 slot の `*_IMPL` の欠落の文言と、環境変数の値の不正の文言 `error: invalid value env=... value=...` に揃える)。順 = 自 slot の `*_IMPL` → `RAPID_CROSSCHECK_MODE`、どちらも既存の `execution-spec.json` を読む前(既存の節がある再起動でも 2) | 実装とテストが変わらない。必須の値が欠けた記録を正本に残さない。運用者が選んでいないのに速報クロスチェックが止まることがない | facade を介さない起動では、`*_IMPL` に加えて `RAPID_CROSSCHECK_MODE` も渡す必要がある |
| B | 案 A と同じく止める。範囲外のときは、facade.sh の feature-flag.env の検査と同じく `hint: use foreground, background or off` の行を足す | 範囲外のときの直し方が stderr.log から分かる | facade.sh の文言(`key=`)と runner の文言(`env=`)の形が混ざる。実装とテストの変更が要る |
| C | 未設定・空は `off` とみなして保存し、範囲外だけを設定検証エラーにする | facade を介さない起動で渡す値が減る | 運用者が選んでいないのに速報クロスチェックが止まる。方針資料の「off は feature flag で選ぶ値」と合わない。実装とテストの変更が要る |

どの案でも、facade 経由の起動の動き(facade.sh が検査済みの値を必ず渡す)は変えない。

### 完了条件

- 通常起動の slot runner が `RAPID_CROSSCHECK_MODE` の未設定・空・範囲外を受け取ったとき、止めるか、終了コード、`execution-spec.json` を書くかどうかが、仕様から 1 つに決まる
- 未設定・空のときと範囲外のときの stderr.log の行(hint の行の有無を含む)が、仕様から読み取れる
- 自 slot の `*_IMPL` との検査の順と、自 slot の節が既にある再起動との順が、仕様から読み取れる
- CLI 契約の slot runner の終了コードの条件と、この機能の tier-facade.md のバリデーションが、決めた内容と食い違わない

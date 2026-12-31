# 実装切替ジョブ実行フロー

## 概要

ジョブスケジューラの業務ジョブ定義を変更せずに、facade が feature flag 設定で選んだ slot(blue / green)の runner を foreground / background で起動し、runner がジョブマップで解決した実行先で実装スクリプトを実行して Runner Result Contract の成果物を残す。facade は foreground slot の結果だけを無加工でジョブスケジューラへ中継し、facade は foreground を先に起動し、管理 DB への登録・background の起動・foreground 側の完了通知は、切り離して起動した検証の受け持ちが行う。検証側の不備で foreground を止めない。SSH が切れたときは、つなぎ直さずに結果不明(6)とする。同じジョブの重なりは確かめず、ジョブスケジューラに任せる。コンテナで動かすときは番人(`entrypoint.sh`)が最初のプロセスとして見届ける。運用者は並行稼働中も単独本番中も同じ見え方で業務ジョブの成否を判定する。run_id(`{ローカル yyyymmddThhmmss}-{job_id}-{8 桁 hex}`)はモードによらず facade が発行し、速報クロスチェック有効時(RAPID_CROSSCHECK_MODE が foreground / background)だけ run_id で相関付けた parallel_run / slot 実行 / rapid_run を relay-gate 内部のジョブキュー兼管理 DB に記録する。slot 実行の状態は成果物ファイル(exitcode.txt / aborted.txt)から導出する。管理 DB slot_executions.status は runner / abort-* の条件付き UPDATE(WHERE status='RUNNING')で一度だけ終端値を書く列で、abort 後に実装が走り切って exitcode.txt を公開した経路だけ導出値(exitcode.txt 優先)と一致せず ABORTED のまま残る(再同期しない。正本: rdb-schema.yaml slot_executions.status)。

## 所属 UC 一覧

| UC名 | アクター | 主な操作 | 関連情報 |
|------|---------|---------|---------|
| [slot 実行モードを選択して runner を起動する](slot%20実行モードを選択して%20runner%20を起動する/spec.md) | 運用者(受益者)/ ジョブスケジューラ(起動元) | feature flag(9 キー + 任意の 2 キー)を読み込み、両 slot foreground を拒否し、foreground の runner を起動してから検証の受け持ち(管理 DB への登録、background の起動、foreground 側の完了通知)を切り離して起動し、foreground の PID だけを待機する。起動する slot のジョブマップの場所を決めて、自 slot の runner へ環境変数で渡す。run_id は常に発行し、RAPID_CROSSCHECK_MODE が off 以外のとき速報クロスチェック設定(rapid-crosscheck.env)の管理 DB 接続参照名で接続し parallel_run を STARTED → RUNNING にする | ジョブ起動要求、feature flag 設定、slot runner 割当、速報クロスチェック設定、並行稼働実行(parallel_run)、slot 実行、速報実行(rapid_run)、実行ログ |
| [ジョブマップで JOB_ID から実行先を解決する](ジョブマップで%20JOB_ID%20から実行先を解決する/spec.md) | 運用者(受益者) | slot runner(標準の slot runner、または利用者が自作した runner)が、facade から環境変数で受け取った場所(未設定・空なら既定の場所)にある自 slot のジョブマップ(CSV)から JOB_ID の実行先(host・user・script・work_dir・fixed_params・hang_detect_limit_minutes。host / user はローカル実行では省略可)を解決し、固定引数の後ろに PARAM... を連結する。未定義なら 3 ファイルを揃えて非 0 終了 | ジョブ起動要求、ジョブマップ、ハング検知上限設定、Runner Result |
| [execution-spec.json を確定保存する](execution-spec.json%20を確定保存する/spec.md) | 運用者(受益者) | 解決済みの実行設定を `facade/<run_id>/execution-spec.json` に一時ファイル経由で一度だけ確定保存する。認証情報は参照名のみ。以後のジョブマップ変更で上書きしない | 実行設定(execution-spec)、ジョブマップ、ハング検知上限設定、並行稼働実行(parallel_run) |
| [実装スクリプトを実行して Runner Result を出力する](実装スクリプトを実行して%20Runner%20Result%20を出力する/spec.md) | 運用者(受益者)/ リモート実行ホスト・現行実装・新実装(外部) | 実行先ホストへ SSH 接続(ローカル実行では直接起動)して実装スクリプトを実行し、started-at.txt / stdout.log / stderr.log / exitcode.txt を原子的に出力する。状態はファイル正本から導出し exitcode 0 で SUCCEEDED、非 0 で FAILED(exitcode.txt が無く aborted.txt があれば ABORTED)。background slot リラン由来 run は終端時に parallel_run を COMPLETED にする | 実行設定(execution-spec)、slot 実行、Runner Result、並行稼働実行(parallel_run)、実行ログ |
| [foreground slot の結果をジョブスケジューラへ中継する](foreground%20slot%20の結果をジョブスケジューラへ中継する/spec.md) | 運用者(受益者)/ ジョブスケジューラ(応答先) | foreground の 3 ファイルを標準出力・標準エラー・終了コードとして無加工で中継する。background と速報の結果は含めず待たない。relay-gate の都合で終わるとき(実行中・結果不明・停止未確認・中断・自身のエラー)だけ、標準エラーの最後に状態の 1 行を足す。RAPID_CROSSCHECK_MODE が off 以外のとき parallel_run を COMPLETED にする | Runner Result、ジョブスケジューラ応答、並行稼働実行(parallel_run)、slot 実行 |
| [コンテナで業務ジョブを見届ける](コンテナで業務ジョブを見届ける/spec.md) | 運用者(受益者)/ ジョブスケジューラ(応答先) | コンテナの最初のプロセスとして番人が facade を起動し、facade が異常終了しても foreground の終了を待って出力と終了コードを返す。TERM / INT は停止処理につなぎ、HUP では実行を続ける。コンテナを使わないときは使わない | Runner Result、ジョブスケジューラ応答、slot 実行、実行ログ |
| [業務ジョブの実行結果を確認する](業務ジョブの実行結果を確認する/spec.md) | 運用者(受益者) | ジョブスケジューラの実行結果(foreground の応答)で業務ジョブの成否を判定する。読む UC で状態を変更しない | ジョブスケジューラ応答、Runner Result、並行稼働実行(parallel_run) |

すべての UC は tier-facade(facade / slot runner)で実現する。

## UC 横断データフロー

BUC 内の UC 間で情報がどう流れるかを示す。情報がどの UC で作成(C)・参照(R)・更新(U)されるかを明記する。

### データフロー図

```mermaid
graph LR
  SCHED["ジョブスケジューラ"]
  CFG["適用構成定義フロー(別 BUC)\nfeature flag / slot runner 割当 / ジョブマップ"]
  UC1["slot 実行モードを選択して runner を起動する"]
  UC2["ジョブマップで JOB_ID から実行先を解決する"]
  UC3["execution-spec.json を確定保存する"]
  UC4["実装スクリプトを実行して Runner Result を出力する"]
  UC5["foreground slot の結果をジョブスケジューラへ中継する"]
  UC6["業務ジョブの実行結果を確認する"]
  UC7["コンテナで業務ジョブを見届ける(コンテナを使うとき)"]
  RAPID["速報クロスチェックフロー(別 BUC)"]
  MON["background 実行監視フロー(別 BUC)"]

  SCHED -->|"ジョブ起動要求(JOB_ID, PARAM...。入口は relay-gate.sh)"| UC1
  SCHED -->|"relay-gate.sh からコンテナを起動"| UC7
  UC7 -->|"facade を起動"| UC1
  UC4 -->|"facade が異常終了したときの Runner Result"| UC7
  UC7 -->|"stdout / stderr / exit code"| SCHED
  CFG -->|"feature flag 設定 / slot runner 割当 / 速報クロスチェック設定(off 以外)"| UC1
  CFG -->|"ジョブマップ / ハング検知上限設定"| UC2
  UC1 -->|"run_id / role / mode / PARAM...(runner IF)"| UC2
  UC1 -->|"並行稼働実行(STARTED → RUNNING)/ slot 実行(RUNNING)/ 速報実行(両系未完了)"| RAPID
  UC2 -->|"解決済み実行先 + 連結済み引数"| UC3
  UC3 -->|"実行設定(execution-spec.json)"| UC4
  UC4 -->|"Runner Result(started-at / stdout / stderr / exitcode)"| UC5
  UC4 -->|"Runner Result + slot 実行(SUCCEEDED / FAILED)/ 並行稼働実行(リラン由来 run の COMPLETED)"| RAPID
  UC2 -->|"Runner Result(未定義時の 3 ファイル、exitcode 2)"| UC5
  UC3 -->|"hang_detect_limit_minutes(execution-spec)"| MON
  UC4 -->|"started-at.txt / exitcode.txt"| MON
  UC5 -->|"ジョブスケジューラ応答(stdout / stderr / exit code)"| SCHED
  SCHED -->|"実行結果"| UC6
```

### 情報 CRUD マトリクス

列の UC は起動 → 解決 → 確定保存 → 実行 → 中継 → 確認の順で、最後の列はコンテナを使うときの見届け。並行稼働実行・速報実行の C / U と background の起動は、facade から切り離した検証の受け持ちが行う。`R(間接)` は run_id による相関だけで直接読まないことを示す。

| 情報名 | slot 実行モードを選択して runner を起動する | ジョブマップで JOB_ID から実行先を解決する | execution-spec.json を確定保存する | 実装スクリプトを実行して Runner Result を出力する | foreground slot の結果をジョブスケジューラへ中継する | 業務ジョブの実行結果を確認する | コンテナで業務ジョブを見届ける |
|--------|:---:|:---:|:---:|:---:|:---:|:---:|:---:|
| ジョブ起動要求 | R | R | - | - | - | - | R(facade へそのまま渡す) |
| feature flag 設定 | R | - | - | - | - | - | - |
| slot runner 割当 | R | - | - | - | - | - | - |
| 速報クロスチェック設定 | R(off 以外。RAPID_DB_CONN_REF のみ) | - | - | - | - | - | - |
| ジョブマップ | - | R | R | - | - | - | - |
| ハング検知上限設定 | - | R | R | - | - | - | - |
| 実行設定(execution-spec) | - | - | C | R | - | - | - |
| 並行稼働実行(parallel_run) | C / U | - | R(間接) | U(リラン由来 run の COMPLETED) | U | R(間接) | - |
| slot 実行 | C / U | - | - | U | R | - | U(停止を確かめた中止) |
| 速報実行(rapid_run) | C | - | - | - | - | - | - |
| Runner Result | - | C(未定義時の 3 ファイル) | - | C | R | R(間接) | R / C(aborted.txt) |
| ジョブスケジューラ応答 | - | - | - | - | C | R | C(facade が先に消えたとき。終了コードだけ) |
| 実行ログ | C | - | - | C | - | - | C |

注記: execution_spec_uri は UC「slot 実行モードを選択して runner を起動する」が設定する。UC「execution-spec.json を確定保存する」は parallel_runs を読まず、URI の指す先へ保存するだけである。

## 状態遷移全体図

BUC 内の UC が遷移 UC になっている状態モデルは、並行稼働実行・slot 実行・速報実行の完了状況の 3 つ。STARTED / RUNNING → ABORTED(実行復旧業務。slot 実行の ABORTED は aborted.txt で記録)、両系未完了以降の完了状況の遷移(速報クロスチェックフロー)、background-rerun による `[*]` → STARTED / RUNNING(実行復旧業務)、速報比較依頼だけを新規作成したリラン由来 run の RUNNING → COMPLETED(速報クロスチェックフローの UC「比較ツールでジョブ単位比較を実行して結果を登録する」)は別 BUC の UC が担うため図に含めない。

```mermaid
stateDiagram-v2
  state "並行稼働実行(RAPID_CROSSCHECK_MODE が off 以外のみ)" as PR {
    [*] --> STARTED: slot 実行モードを選択して runner を起動する
    STARTED --> RUNNING: slot 実行モードを選択して runner を起動する
    RUNNING --> COMPLETED: foreground slot の結果をジョブスケジューラへ中継する(facade 起動の run)
    RUNNING --> COMPLETED: 実装スクリプトを実行して Runner Result を出力する(background slot リラン由来 run)
    COMPLETED --> [*]
  }
  state "slot 実行(状態はファイル正本 exitcode.txt / aborted.txt から導出)" as SE {
    state "RUNNING" as SE_RUNNING
    state "ABORTED" as SE_ABORTED
    [*] --> SE_RUNNING: slot 実行モードを選択して runner を起動する
    SE_RUNNING --> SUCCEEDED: 実装スクリプトを実行して Runner Result を出力する(exitcode.txt=0)
    SE_RUNNING --> FAILED: 実装スクリプトを実行して Runner Result を出力する(exitcode.txt≠0)
    SE_RUNNING --> SE_ABORTED: コンテナで業務ジョブを見届ける(TERM / INT を受け、停止を確かめた)
    SE_ABORTED --> [*]
    SUCCEEDED --> [*]
    FAILED --> [*]
  }
  state "速報実行の完了状況(off 以外のみ)" as RR {
    [*] --> 両系未完了: slot 実行モードを選択して runner を起動する
    両系未完了 --> [*]: 以降は速報クロスチェックフロー(別 BUC)
  }
```

### 状態遷移 UC マッピング

| 状態モデル | 遷移元 | 遷移先 | 担当 UC |
|-----------|--------|--------|--------|
| 並行稼働実行 | `[*]` | STARTED | [slot 実行モードを選択して runner を起動する](slot%20実行モードを選択して%20runner%20を起動する/spec.md) |
| 並行稼働実行 | STARTED | RUNNING | [slot 実行モードを選択して runner を起動する](slot%20実行モードを選択して%20runner%20を起動する/spec.md) |
| 並行稼働実行 | RUNNING | COMPLETED | [foreground slot の結果をジョブスケジューラへ中継する](foreground%20slot%20の結果をジョブスケジューラへ中継する/spec.md)(facade 起動の run) |
| 並行稼働実行 | RUNNING | COMPLETED | [実装スクリプトを実行して Runner Result を出力する](実装スクリプトを実行して%20Runner%20Result%20を出力する/spec.md)(background slot リラン由来 run。slot の終端時) |
| slot 実行 | `[*]` | RUNNING | [slot 実行モードを選択して runner を起動する](slot%20実行モードを選択して%20runner%20を起動する/spec.md) |
| slot 実行 | RUNNING | SUCCEEDED | [実装スクリプトを実行して Runner Result を出力する](実装スクリプトを実行して%20Runner%20Result%20を出力する/spec.md) |
| slot 実行 | RUNNING | FAILED | [実装スクリプトを実行して Runner Result を出力する](実装スクリプトを実行して%20Runner%20Result%20を出力する/spec.md) |
| slot 実行 | RUNNING | ABORTED | [コンテナで業務ジョブを見届ける](コンテナで業務ジョブを見届ける/spec.md)(TERM / INT を受けて停止を確かめたとき。コンテナを使わないときは facade が同じ停止処理を行う) |
| 速報実行の完了状況 | `[*]` | 両系未完了 | [slot 実行モードを選択して runner を起動する](slot%20実行モードを選択して%20runner%20を起動する/spec.md) |

## BUC 内共有条件一覧

BUC 内の複数 UC で共有される条件の一覧。分母は BUC.tsv でこの BUC に紐づく条件。UC spec の分岐条件一覧で追加採用されている UC は「(spec)」で示す。

| 条件名 | 条件の説明 | 適用 UC |
|--------|----------|--------|
| ジョブスケジューラ応答の決定 | ジョブスケジューラへ返す標準出力・標準エラー・終了コードは foreground slot の Runner Result をそのまま中継したものとし、background slot と速報クロスチェックの結果は反映しない。中継完了で並行稼働実行を COMPLETED にする | foreground slot の結果をジョブスケジューラへ中継する, 業務ジョブの実行結果を確認する |
| 速報結果の位置付け | 速報クロスチェックの exitcode や失敗は業務ジョブの結果としてジョブスケジューラへ返さない。速報は原因調査用で、リリース判断の正本は確報 | foreground slot の結果をジョブスケジューラへ中継する, 業務ジョブの実行結果を確認する |
| 実装固有事項の runner への閉じ込め | 実装固有の起動方式・ホスト・OS・プロトコルは slot の runner に閉じ込め、facade は設定された runner を起動するだけとする | slot 実行モードを選択して runner を起動する, 実装スクリプトを実行して Runner Result を出力する |
| 引数連結規則 | ジョブマップの固定引数(JSON 配列)の後ろに PARAM... を順序を変えずに連結する。引数の数と空白・カンマを維持し、空の固定引数は `[]` | ジョブマップで JOB_ID から実行先を解決する, 実装スクリプトを実行して Runner Result を出力する |
| Runner Result 完備条件 | 終了時に stdout.log / stderr.log / exitcode.txt が揃う。exitcode.txt は数値 1 行で runner の終了コードと一致。異常時も可能な限り 3 ファイルを出力し、0 なら SUCCEEDED、非 0 なら FAILED | ジョブマップで JOB_ID から実行先を解決する, 実装スクリプトを実行して Runner Result を出力する, foreground slot の結果をジョブスケジューラへ中継する(spec) |
| 成果物公開判定 | 一時ファイルへ出力してから確定名へリネームする。確定名のファイルが存在するときのみ書き込み完了とみなす | execution-spec.json を確定保存する, 実装スクリプトを実行して Runner Result を出力する |
| 速報クロスチェック有効判定 | RAPID_CROSSCHECK_MODE が foreground または background のとき runner は完了通知を送信し、速報管理 DB に書き込み、parallel_run を作成・更新する(両値は同じ挙動)。off のときは完了通知を送信せず管理 DB へ接続も書き込みもせず、parallel_run も作成しない | slot 実行モードを選択して runner を起動する, 実装スクリプトを実行して Runner Result を出力する(spec), foreground slot の結果をジョブスケジューラへ中継する(spec) |
| slot 起動順序 | foreground slot を先に起動し、続けて検証の受け持ちを別のプロセスとして切り離して起動し、その成否を待たずに foreground の PID だけを待機する。検証側の不備では foreground を止めない | slot 実行モードを選択して runner を起動する, コンテナで業務ジョブを見届ける |
| slot 実行の状態導出規則 | slot 実行の状態は成果物ファイルから導出する。exitcode.txt があれば 0 で SUCCEEDED / 非 0 で FAILED、無く aborted.txt があれば ABORTED、どちらも無ければ RUNNING(例外: outcome.txt が結果不明・停止未確認の slot は、aborted.txt があれば ABORTED、無ければ RUNNING とみなす)。速報クロスチェック有効時は管理 DB の slot_executions.status に aborted.txt / exitcode.txt 公開時点の状態を条件付き更新(RUNNING のときだけ)で一度だけ書き、abort-blue / abort-green で ABORTED にした後に実装が走り切って exitcode.txt を公開しても ABORTED のまま残してファイル正本の導出値へ再同期しない。管理 DB の値は条件「中止済み run の比較依頼作成除外」の判定材料に使う(BUC.tsv 上の適用 UC は実行復旧業務 / 実行監視業務。本 BUC では Runner Result を出力する UC が spec で採用) | 実装スクリプトを実行して Runner Result を出力する(spec) |

## BUC 内共有バリエーション一覧

BUC 内の複数 UC で共有されるバリエーションの一覧(UC spec のバリエーション一覧を集約)。

| バリエーション名 | 値 | 適用 UC |
|----------------|---|--------|
| 実装スロット | blue、green | slot 実行モードを選択して runner を起動する, ジョブマップで JOB_ID から実行先を解決する, 実装スクリプトを実行して Runner Result を出力する |
| slot 実行モード | foreground、background、off | slot 実行モードを選択して runner を起動する, execution-spec.json を確定保存する, 実装スクリプトを実行して Runner Result を出力する, foreground slot の結果をジョブスケジューラへ中継する, 業務ジョブの実行結果を確認する |
| 運用モード | 並行稼働、新実装の単独本番、次世代実装との並行稼働 | slot 実行モードを選択して runner を起動する, 業務ジョブの実行結果を確認する |
| 速報クロスチェックモード | foreground、background、off | slot 実行モードを選択して runner を起動する, 実装スクリプトを実行して Runner Result を出力する, foreground slot の結果をジョブスケジューラへ中継する |
| Runner Result 成果物種別 | started-at.txt、stdout.log、stderr.log、exitcode.txt、aborted.txt(abort-blue / abort-green が中止時のみ生成) | ジョブマップで JOB_ID から実行先を解決する, 実装スクリプトを実行して Runner Result を出力する, foreground slot の結果をジョブスケジューラへ中継する, 業務ジョブの実行結果を確認する |
| 設定所有区分 | feature flag、slot ジョブマップ、速報クロスチェック設定(所有者: 基盤適用設計者) | slot 実行モードを選択して runner を起動する, ジョブマップで JOB_ID から実行先を解決する |
| run role(成果物ディレクトリ区分) | blue、green、rapid-crosscheck | execution-spec.json を確定保存する, 実装スクリプトを実行して Runner Result を出力する |
| ハング検知上限設定 | 60 分(導入時既定)、ジョブごとの調整値、0(検知対象外) | ジョブマップで JOB_ID から実行先を解決する, execution-spec.json を確定保存する |
| ジョブスケジューラ起動ジョブ種別 | 業務ジョブ(facade) | slot 実行モードを選択して runner を起動する, foreground slot の結果をジョブスケジューラへ中継する, 業務ジョブの実行結果を確認する |

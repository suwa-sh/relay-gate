# source: docs/specs/latest/実装切替業務/実装切替ジョブ実行フロー/コンテナで業務ジョブを見届ける/tier-facade.md#ティア完了条件(BDD)
# 転写: 仕様の gherkin のブロックを意訳せず結合
Feature: コンテナで業務ジョブを見届ける - facade / slot runner ティア

  Scenario: entrypoint_sh は facade.sh の出力と終了コードをそのまま返す
    Given スタブの facade.sh が stdout に "ok" を書いて終了コード 3 で終わる
    When `entrypoint.sh JOB001` を実行する
    Then stdout は "ok" で、終了コード 3 で終わる

  Scenario: entrypoint_sh は facade が消えても foreground の結果を待って返す
    Given foreground のスタブ runner が 2 秒後に stdout.log へ "done"、exitcode.txt へ 5 を書く
    When `entrypoint.sh JOB001` を実行し、1 秒後に facade.sh へ KILL を送る
    Then stderr に "error: relay interrupted; output is kept run_id=" で始まる行が 1 行出て、stdout.log の内容は出さず、終了コード 5 で終わる

  Scenario: entrypoint_sh は TERM で実装を止めて 6 で終わる
    Given foreground の実装が実行中である
    When entrypoint.sh へ TERM を送る
    Then 実装のプロセスグループが消え、foreground の aborted.txt があり、終了コード 6 で終わり、stderr の最後の行が "relay-gate: status=aborted" で始まる

  Scenario: entrypoint_sh は設定エラーのとき facade.sh の終了コードを返す
    Given feature-flag.env が無い
    When `entrypoint.sh JOB001` を実行する
    Then 終了コード 2 で終わり、runner は起動されない

  Scenario: entrypoint_sh は --only が無ければ検証を起動しない
    Given GREEN_MODE=background で、green のスタブ runner は終わらない
    When `entrypoint.sh JOB001` を実行する
    Then foreground の終了コードで 10 秒以内に終わり、green の runner は起動されず、green の skipped.txt の内容は "reason=single-container" である

  Scenario: entrypoint_sh は facade と runner が消えても実装の終了を待って終了コードを返す
    Given 手元の foreground の実装が 3 秒後に標準出力へ "done" を書いて 4 で終わる
    When `entrypoint.sh JOB001` を実行し、1 秒後に facade.sh と foreground の runner へ KILL を送る
    Then 番人は実装が終わるまで待って終了コード 4 で終わり、impl-exitcode.txt は 4 で、確定名の exitcode.txt は無い

  Scenario: entrypoint_sh のもとで runner だけが消えても facade が結果を返す
    Given 手元の foreground の実装が 3 秒後に標準出力へ "done" を書いて 4 で終わる
    When `entrypoint.sh JOB001` を実行し、1 秒後に foreground の runner だけへ KILL を送る
    Then facade は running.lock が外れるのを待って exitcode.txt に 4 を公開し、stdout は "done" で、終了コード 4 で終わる

  Scenario: --only background の entrypoint_sh は本番の印に触れない
    Given run ディレクトリに foreground の started-at.txt があり、running.lock と receiver.lock はどの処理も持っていない
    When `entrypoint.sh --run-id 20260830T113000-JOB001-3f9a1c2e --only background JOB001` を実行する
    Then 実行のあいだ running.lock と receiver.lock は外れたままで、received.txt は作られない

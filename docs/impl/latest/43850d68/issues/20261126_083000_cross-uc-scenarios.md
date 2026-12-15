# 機能をまたぐシナリオの一覧と、保存フェーズの確かめ方(execution-spec.json を確定保存する)

- uc_id: 43850d68 / 段階: S2(4 段テストの足場)/ 作成: 2026-11-26T08:30:00+09:00
- 種別: 機能をまたぐシナリオの記録(test-strategy.md「実体テストの環境前提」の最後の項)
- blocker: いいえ(足場の生成と red baseline は完了。下の「決めること」は S4 の着手前に確定させる)

## 1. 何が起きているか

この機能が作るのは、runner の「保存」の段だけである。保存の後の段(実装の実行、Runner Result の公開)は後続の機能が作る。

| 段 | 担当する機能 | この機能の完了時点 |
|---|---|---|
| 引数の検査、ジョブマップの解決、二重起動の判定 | 7c41c7cd(ジョブマップで JOB_ID から実行先を解決する) | ある |
| execution-spec.json の保存(lock、一時ファイル → mv、自 slot の節の一度きりの追加、`*_IMPL` の検査) | この機能(43850d68) | ある |
| 実装の実行(ローカル / SSH)、成功時の Runner Result(exitcode.txt=0)の公開 | 5ebe8db7(実装スクリプトを実行して Runner Result を出力する) | 無い |
| 復元起動(`--execution-spec`)の検証と実行 | 5ebe8db7(検証の正本)、background-rerun.sh 側は「元の execution-spec.json から復元して新しい run_id で起動する」 | 無い |

いまの標準の slot runner は、解決に成功すると仮の終了コード 6 を返して終わる(7c41c7cd の前提)。この機能で保存の段を足しても、保存に成功した後の終わり方は 5ebe8db7 ができるまで仮の 6 のままになる。

## 2. 機能をまたぐシナリオ(UC BDD。spec.md「E2E 完了条件」10 件)

| # | シナリオ | Then のうち、この機能だけでは判定できない部分 | 担当 |
|---|---|---|---|
| 1 | run 開始時に自 slot の節を保存する(SPEC-004-03) | 「実装スクリプトの起動より前に確定保存されている」(実装を起動する段が無い間は、比べる相手が無い) | 5ebe8db7 |
| 2 | 復元起動では保存しない(SPEC-009-02) | Given の「background-rerun.sh が … コピーしている」(コピーは別の機能)。いまの runner は `--execution-spec` で何も読まず書かずに仮の 6 で終わるため、Then は保存の段の有無によらず成り立つ | 「元の execution-spec.json から復元して新しい run_id で起動する」、5ebe8db7 |
| 3 | 成果物ディレクトリへ書き込めない場合は終了コード 6 で終了する | 「実装スクリプトは起動されない」(実装を起動する段が無い間は常に成り立つ)。終了コード 6 も、いまの仮の終了コードと同じ値のため、終了コードだけでは保存の失敗と区別できない | 5ebe8db7 |

残りの 7 件(ローカル実行の null、run_id の一致、両 slot の節、既存の節を上書きしない、一時ファイル経由、認証情報の値を保存しない、残留 lock の強制取得)は、この機能の成果物(execution-spec.json・lock・一時ファイル・実行ログ)だけで判定できる。ただし次の 2 点は S6 で手当てが要る。

- #2 と #3 は、Then のうち判定できる部分(更新日時が変わらない、実行ログの `ERROR execution-spec write failed run_id=... role=green path=...`)を必ず確かめ、仮の 6 で偶然通る形にしない
- 「認証情報の値を保存しない」の Given「実行環境に SSH 秘密鍵 /home/batch/.ssh/id_green が存在する」は、テストから実在の `/home/batch` に書けない。一時ディレクトリに置いた鍵ファイルで読み替えるか、鍵の中身(例: `BEGIN` を含む行)がファイル全体に無いことだけを見るかを S6 で決め、読み替えた箇所にこの issue を書く

## 3. 機能をまたぐシナリオ(tier BDD。tier-facade.md「ティア完了条件」11 件)

tier BDD は「保存フェーズまで実行する」と書いている。次の 3 件は保存に成功した後の runner の終了コード 0 を Then に含むが、runner の終了コードは 5ebe8db7 ができるまで仮の 6 になる。

| シナリオ | 終了コード 0 を求める Then |
|---|---|
| save_slot_spec_once は同 run 同 role で再起動しても節を増やさない | 「終了コード 0 で、slots.green.host は host-green-01 のままで …」 |
| save_slot_spec_once は blue と green の同時保存で両節を揃える | 「両方が終了コード 0 で終了し、…」 |
| save_slot_spec_once は 60 秒より古い lock を強制取得する | 「終了コード 0 で保存が完了し、…」 |

残りの 8 件は、成果物・stderr.log・実行ログ・失敗時の終了コード(2 と 6)で判定できる。

## 4. 機能をまたぐシナリオ(ATDD。この機能に割り当てた 4 件)

| シナリオ | またぐ相手 | 扱い |
|---|---|---|
| SPEC-001-01-5 | 09730858(facade が `*_IMPL` を runner に渡す。実装済み) | facade から標準の runner を起動し、execution-spec.json の impl_version で判定できる |
| SPEC-004-03-1 | 09730858(Given「run を開始した」の step は実装済み) | Given は既存の step を使う。execution-spec.json の中身で判定できる |
| SPEC-004-03-2 | なし | 同じ run_id で runner を再起動して判定できる |
| SPEC-011-04-1 | 09730858(3 step とも実装済み、S7 で合格済み) | 受け入れ基準は「成果物ディレクトリ名と管理 DB の run_id が同じ」で、execution-spec.json を求めない。いまの実装で既に green。step を再定義せず、回帰の見張りとして残す |

## 5. 決めること(S4 の着手前)

**問い**: tier BDD の「保存フェーズまで実行する」の結果のうち、成功時の終了コード 0(上の 3 件)を何で確かめるか。

| 案 | 内容 | 良い点 | 気になる点 |
|---|---|---|---|
| A(推奨) | step と単体テストは runner を 1 プロセスとして起動し、保存の段の成果物(execution-spec.json・lock・一時ファイル・実行ログ)で判定する。「終了コード 0」は、共通ライブラリ lib/runner-spec.sh の保存の関数を自作の runner と同じく source して呼んだときの戻り値で確かめる。関数の名前と戻り値の受け取り方は実装者が決め、補った前提として S4 の記録に書く。あわせて S8 で、lib/runner-spec.sh の呼び方を契約(cli-command-contract.yaml の standard_runner。いまは out_of_scope)に書く要望を出す | 7c41c7cd が解決の段で選んだ確かめ方(runner_resolve_library)と揃う。保存の段だけの終了コードを、実装の実行の段を待たずに確かめられる | 呼び方が契約に載るまでは、実装者が決めた名前にテストが依存する |
| B | 3 件の「終了コード 0」だけを、5ebe8db7 ができるまで保留(cucumber の pending)にし、残りの Then は成果物で判定する | 契約に無い呼び方に依存しない | 3 件が 5ebe8db7 まで完了しない。保留を外す条件の管理が要る |

## 6. 前の機能から引き継ぐこと(S4 / S6 で見直す)

- UC BDD `features/uc/select-slot-mode-and-launch-runners.feature:94`(値が空のジョブマップの場所のキー)の保留は、execution-spec.json が無い間だけ cucumber の skipped を返す。この機能が保存の段を作ると保留が外れ、Then 2 行目(slots.green の script / work_dir / hang_detect_limit_minutes)がそのまま判定される。S6 で通ることを確かめる
- `facade/test/presentation/standard_runner_resolve.bats` の「解決に成功した場合_後続の段が無い間は成果物を書かず仮の終了コード6であること」は、role ディレクトリが空であることを見る。保存の段は run ディレクトリ(`facade/<run_id>/execution-spec.json`)に書くため role ディレクトリは空のままだが、テスト内の注記「解決フェーズは副作用を持たない」は保存の段の追加で古くなる。S4 で名前と注記を見直す
- 既存の runner の単体テスト(`standard_runner.bats` ほか)のうち、自 slot の `BLUE_IMPL` / `GREEN_IMPL` を渡さずに解決に成功する起動は、この機能の実装後に終了コード 2(`error: option required option=GREEN_IMPL`)になる。S4 でこの起動をしているテストを洗い出し、仕様どおり `*_IMPL` を渡す形に直す

# 「既存の節は上書きしない」のシナリオは、実行の段ができると前提の状態を作れない

- uc_id: 5ebe8db7 / 段階: S6(UC の統合テスト)/ 作成: 2026-12-15
- 種別: 仕様のシナリオの前提の不足(相手は「execution-spec.json を確定保存する」機能 43850d68 のシナリオ)
- blocker: いいえ(UC の統合テストは、下の読み替えで合格している)

## 仕様の記載

「execution-spec.json を確定保存する」の完了条件に、次のシナリオがある。

- 前提: run_id=20260830T113000-JOB001-3f9a1c2e の execution-spec.json に、green の節が保存済みである。その後、ジョブマップを変更した
- 操作: 同じ run_id で green の runner を再度起動する
- 結果: green の節は変わらず、実行ログに `execution-spec slot already exists run_id=... role=green` が出る

## 実装で判明した事実

実行の段(この機能)ができたので、runner は 1 回の起動で「解決 → 保存 → 実装の実行 → Runner Result の公開」まで進む。

| 1 回目の runner の終わり方 | 同じ run_id で再起動したときの動き(契約どおり) | 保存の段の「上書きしない」に届くか |
|---|---|---|
| Runner Result を公開して終わった(exitcode.txt がある) | 二重起動の判定が先に働き、`WARN runner result already published` を出して既存の終了コードで終わる | 届かない |
| 保存の後、公開の前に止まった(started-at.txt だけがある) | 通常起動は実装を再実行する | 届く(`execution-spec slot already exists` が出る) |

シナリオの前提「保存済みである」を、runner に 1 回保存させて作ると、上の表の 1 行目の状態になる。
シナリオが見たい「上書きしない」は 2 行目の状態でしか起きない。tier の実装は両方の仕様(二重起動の判定・上書きしない)に合っており、実装の食い違いではない。

## 統合テストでの扱い

| テスト | 扱い |
|---|---|
| UC の統合テスト(`features/uc/steps/persist-execution-spec.steps.js` の前提の step) | 1 回目の runner が終わった後、公開済みの 3 ファイル(stdout.log / stderr.log / exitcode.txt)を step が消し、「保存の後、公開の前に止まった」状態にしてから再起動する。合格 |
| 受入テスト `SPEC-004-03-2`(`features/atdd/steps/persist-execution-spec.steps.js`) | 同じ理由で失敗する(`execution-spec slot already exists` が出ない)。この段では受入テストの判定を変えない決まりなので、触っていない。次の受入テストの段で、UC の統合テストと同じ読み替えを入れる必要がある |

## 提案

「execution-spec.json を確定保存する」のシナリオの前提に、再起動が保存の段まで進む状態であることを書き足す。

- 例: 「green の節が保存済みで、Runner Result はまだ公開されていない(前回の runner が保存の後に停止した)」
- 受入基準 SPEC-004-03 の 2 件目も同じ書き足しが要る

# 未完備のときの標準エラーの行数について、機能の仕様と CLI コマンド契約の文面が合っていない

- uc_id: f0147a84 / 段階: S4(tier-facade の実装)/ 作成: 2026-12-19T17:00:00+09:00
- 種別: 仕様の記載どうしの食い違い(実装は止めていない)
- blocker: いいえ

## 仕様の記載

| 場所 | 記載 |
|---|---|
| この機能の tier-facade.md「出力契約」終了コード 6 | stderr に `error: foreground runner result incomplete run_id=... role=...` と、次行に `artifact_dir: <path>` の 2 行。relay-gate 自身のエラーであり中継内容ではない |
| この機能の spec.md「処理フロー」 | 同じ 2 行と終了コード 6 |
| CLI コマンド契約(cli-command-contract.yaml)commands の facade.sh の `stderr` | 中継に至る前の relay-gate 自身の検証・実行エラーのみ `error:` 1 行(+ `hint:` 1 行)。**foreground 起動後は stderr を汚さない** |

## 実装で判明した事実

- foreground の 3 ファイルが揃っているかどうかは、foreground の runner が終わった後にしか分からない。つまり未完備の `error:` 行は、必ず「foreground 起動後」に出る
- 契約の文面をそのまま読むと「foreground 起動後は何も出さない」「出すのは `error:` 1 行と `hint:` 1 行まで」となり、`artifact_dir:` の行を含む 2 行を出す tier-facade.md と両立しない
- 前の機能(slot 実行モードを選択して runner を起動する)の実装は契約の文面に従い、未完備のとき標準エラーへ何も出していなかった

## 実装での扱い

- この機能の tier-facade.md と spec.md に合わせ、未完備のときは標準エラーに 2 行を出す(オーケストレータの決定 1)
- 前の機能の単体テスト 1 件(`facade/test/presentation/facade_launch.bats` の「exitcode.txt を書かずに終わった場合」)を、2 行を期待する形へ直した

## 提案(仕様への要望)

CLI コマンド契約の facade.sh の `stderr` を、次の趣旨へ直してもらう。

- relay-gate 自身のエラーは `error:` 1 行に、`hint:` または `artifact_dir:` の 1 行が続くことがある
- 「foreground 起動後は stderr を汚さない」は「foreground の結果が揃っているときは、中継内容のほかに何も出さない」とし、未完備の報告(終了コード 6)は例外として明記する

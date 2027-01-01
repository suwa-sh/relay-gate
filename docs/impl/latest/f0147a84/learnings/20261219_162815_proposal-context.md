# 提案: relay-gate の CLAUDE.md への追記(foreground slot の結果をジョブスケジューラへ中継する から)

既存の CLAUDE.md と dev-rules は変更していない。採否は利用者が決める。

## 1. facade.sh が終わった後の並行稼働実行の行は COMPLETED

- 追記先: 「distillery-impl 実装ハーネス規約」の「プロジェクト固有」
- 追記案: 「速報クロスチェックが off 以外のとき、`facade.sh` が正常に終わった後の `parallel_runs` の行は COMPLETED(起動の段で RUNNING、中継の後に COMPLETED)。`facade.sh` を最後まで動かすテストで RUNNING を経たことを確かめるときは、`features/uc/steps/support/facade-harness.js` の `assertRunningThenCompleted`(終了後は COMPLETED + 実行ログの遷移の行)を使う」
- 理由: 後続の機能のテストも `facade.sh` を最後まで動かす。終了後の RUNNING を期待する step を新しく書かないため

## 2. facade.sh の出力をバイト単位で比べるときの補助

- 追記先: 「distillery-impl 実装ハーネス規約」の「プロジェクト固有」
- 追記案: 「`facade.sh` の標準出力・標準エラーをバイト単位で比べるテストは、起動の補助が残す生のバイト列(`resultRaw`)を使う。文字列の `result` は UTF-8 として読むため、バイナリの比較に使わない」
- 理由: 中継の内容の比較で必要になった。確報の中継など、同じ比較をする機能で作り直さないため

## 3. テスト用の runner が出力を書くと、facade.sh の出力に出る

- 追記先: 「distillery-impl 実装ハーネス規約」の「プロジェクト固有」
- 追記案: 「`facade.sh` は foreground の `stdout.log` / `stderr.log` をそのまま流す。`facade.sh` の標準出力・標準エラーが空であることを見るテストでは、テスト用の runner が空のログを書くことを前提にする。結果の 3 ファイルがそろわない場合は、標準エラーに 2 行(`error: foreground runner result incomplete ...` と `artifact_dir: ...`)が出る」
- 理由: 中継ができる前は、`facade.sh` の出力は常に空だった。前提が変わったことを後続の機能に伝えるため

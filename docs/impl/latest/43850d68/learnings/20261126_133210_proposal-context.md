# 提案: relay-gate の CLAUDE.md への追記(execution-spec.json を確定保存する から)

既存の CLAUDE.md と dev-rules は変更していない。採否は利用者が決める。

## 1. runner を直接起動するテストの環境変数

- 追記先: 「distillery-impl 実装ハーネス規約」の「プロジェクト固有」
- 追記案: 「runner を facade を介さずに起動するテスト(step・bats)は、facade が常に渡す 4 つの環境変数(`RELAY_GATE_CONFIG_DIR` / `RELAY_GATE_ARTIFACT_ROOT` / `RELAY_GATE_LOG_DIR` / `RAPID_CROSSCHECK_MODE`)と、通常起動の自 slot の `*_IMPL` を常に渡す。管理 DB を使わないテストは `RAPID_CROSSCHECK_MODE=off`」
- 理由: 前の機能の step がこの形でなく、runner の段が増えるたびに失敗した。後続の機能(実装の実行、完了の通知)でも同じことが起こりうる

## 2. bash で既存ファイルを読むときの NUL

- 追記先: 「実装規約」
- 追記案: 「既存のファイルを読んで書き戻す処理は、読む前に NUL の有無を確かめる(`wc -c` と `LC_ALL=C tr -d '\000'` 後のバイト数を比べる)。NUL があれば解釈できないファイルとして扱い、書き戻さない」
- 理由: bash の変数は NUL を黙って落とすため、不正な後半を捨てて上書きする欠陥になった

## 3. lock の回収の守る範囲

- 追記先: 「実装規約」
- 追記案: 「`execution-spec.json` の lock の回収は、回収用の印による直列化までとする。印を持った runner の強制終了・古い lock・blue / green の同時の片付けが重なる場合は守らない(利用者決定 2026-11-26。復旧はその slot の再実行)。この範囲を超える仕組みを足さない」
- 理由: 後続の機能が同じ lock を使うとき、同じ議論をやり直さないため

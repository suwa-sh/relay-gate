# 実装可能性の判定(2026-12-15 の差分更新: 共通ライブラリ lib/runner-spec.sh の呼び方・RAPID_CROSSCHECK_MODE が届かない場合)

対象は、今回の差分更新で変えた UC と CLI 契約。変えていない UC の判定は前イベントのまま。

| UC | 判定 | 根拠 |
|---|---|---|
| execution-spec.json を確定保存する | ready | 保存の入口の名前・引数・呼ぶ前提・環境変数・結果の受け取り方・読み込みの性質が CLI 契約の `runner_spec_library` から 1 つに決まる。`RAPID_CROSSCHECK_MODE` の未設定・空・範囲外の扱い(終了コード 2、書かない)、文言、検査の順(`*_IMPL` → `RAPID_CROSSCHECK_MODE`、既存の読み込みより先、実装の実行の段の検査より前)が tier-facade.md と CLI 契約の slot runner の exit_codes / environment から 1 つに決まる |
| ジョブマップで JOB_ID から実行先を解決する | ready | 「対象外」の記述を残りの 2 ファイルに改めただけで、解決の規則は変わらない |

## 反証レビューの結果

- round 1: major 1 / minor 4。すべて修正した(`round-1.yaml` の resolved)。
  - RELAY_GATE_NOW の形式の検査を保存の段に含めないこと、Runner Result の書き込み自体の失敗は 6、引数の前提と使わない側の結果変数、検査で止めたときの実行ログの行を約束しないこと、両方欠けた場面の Then。
- round 2: round 1 の 5 件の解消を確認。新規の指摘 0 件。blocker 0 / 未解決 major 0 で収束。

## 実装との関係

- 2 件とも、実装の説明欄の原文と変更要求に書かれた、いまの実装の形を仕様にした。テストが頼っていた関数名と変数名が約束の内側に入った。
- 保存の段を実装の実行の段の検査(off 以外のときの `RAPID_CROSSCHECK_RUNNER` と rapid-crosscheck.env)より前に置く順は、説明欄の「解決の直後、実装の実行の前」に合わせて決めた。コードでは確かめていない(実装の実行の段は後続の機能で作る)。

## 残っている確認事項

- 実装の説明欄に記載が無い細部は「約束しない」と明記した(判断記録 spec-decision-044 の 9、045 の 8)。いまの実装がこれらの場合にどう動くかは確かめていない。

# 前の機能の UC BDD が、実装版を渡さずに runner を直接起動している(execution-spec.json を確定保存する)

- uc_id: 43850d68 / 段階: S4(tier-facade の実装)/ 作成: 2026-11-26T09:30:00+09:00
- 種別: 機能をまたぐ影響(前の機能のテストの足場が、この機能の仕様と合わない)
- blocker: いいえ(tier-facade のゲート 1〜4 は通っている。S6 で手当てが要る)

## 仕様の記載

- tier-facade.md「コマンド契約」: 通常起動で自 slot の `BLUE_IMPL` / `GREEN_IMPL` が未設定・空なら設定検証エラー(exitcode.txt=2、stderr.log `error: option required option=GREEN_IMPL`)
- CLI 契約 commands「$BLUE_RUNNER / $GREEN_RUNNER」の environment: 通常起動では自 slot の `BLUE_IMPL` / `GREEN_IMPL` を受け取る

## 実装で判明した事実

保存の段を入れた後、リポジトリ直下の UC BDD(`npx cucumber-js --config cucumber.cjs features/uc`)で、前の機能の 1 件が失敗する。

| シナリオ | 失敗の内容 |
|---|---|
| `features/uc/resolve-execution-target-from-job-map.feature:54`「環境変数でジョブマップの場所を受け取らない起動では既定の場所のジョブマップで解決する」 | When「green runner を facade を介さずに … で起動する」の step が `GREEN_IMPL` を渡していない。解決は成功する(実行ログに `INFO job map resolved ...`)が、続く保存の段で `ERROR option required option=GREEN_IMPL` になり終了コード 2。Then の step(`assertResolved`)は「終了コード 2 でないこと」を見ているため失敗する |

- このシナリオの受け入れ基準は「既定の場所のジョブマップで解決する」ことで、実装版の受け渡しは扱っていない。facade を介さない起動でも、仕様上は自 slot の `GREEN_IMPL` が要る
- step 定義は `features/uc/steps/` にあり、tier-facade の書き込み範囲の外のため、S4 では直していない
- そのほかの UC BDD の結果: この機能の 10 件は S2 の足場のまま(未実装)。`features/uc/select-slot-mode-and-launch-runners.feature:94` の保留は、execution-spec.json が保存されるようになって外れ、通った(S2 の issue の 6 のとおり)
- ATDD 全体(`features/atdd`): 209 件 = 43 passed + 1 skipped + 162 undefined + 3 failed。failed の 3 件はこの機能の足場(未実装)で、前の機能の ATDD に新しい失敗は無い

## 提案

- S6(この機能の UC BDD)で、上の step の「facade を介さずに起動する」起動に `GREEN_IMPL` を渡す(facade を介さない起動でも、通常起動は自 slot の実装版を受け取る、という仕様どおりの形にする)。step の Then の判定(解決できたこと)は変えない

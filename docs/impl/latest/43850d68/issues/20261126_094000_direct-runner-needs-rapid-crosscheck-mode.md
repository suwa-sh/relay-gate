# facade を介さない runner の起動には、RAPID_CROSSCHECK_MODE も要る(execution-spec.json を確定保存する)

- uc_id: 43850d68 / 段階: S4 attempt 2(tier-facade の実装)/ 作成: 2026-11-26T09:40:00+09:00
- 種別: 機能をまたぐ影響(既存の issue `20261126_093000_uc-bdd-direct-runner-without-impl.md` の提案の補足)
- blocker: いいえ(tier-facade のゲート 1〜4 は通っている。S6 / S7 で step を書くときの注意)

## 仕様の記載

- spec.md「execution-spec.json スキーマ(canonical C1)」/ _api-summary.yaml: `rapid_crosscheck_mode` は foreground / background / off の必須の列挙
- CLI 契約 commands「facade.sh」notes: facade は runner へ常に RAPID_CROSSCHECK_MODE を渡す

## 実装で判明した事実

- attempt 2 で、保存の段は RAPID_CROSSCHECK_MODE が未設定・空・列挙外なら設定検証エラー(exitcode.txt=2、`error: option required option=RAPID_CROSSCHECK_MODE` または `error: invalid value env=RAPID_CROSSCHECK_MODE value=...`)にする(前提 A-005 / A-018 / A-019。`stages/attempt-2/S4_tier-impl.tier-facade.assumptions.yaml`)
- 検査の順は自 slot の `*_IMPL` → RAPID_CROSSCHECK_MODE。そのため `features/uc/resolve-execution-target-from-job-map.feature:54` の失敗は、いまは GREEN_IMPL の欠落として見えている
- その step(`features/uc/steps/resolve-execution-target-from-job-map.steps.js` の launchRunner。viaFacade でない起動)は、GREEN_IMPL も RAPID_CROSSCHECK_MODE も渡していない。既存の issue の提案どおり GREEN_IMPL だけを足すと、次は `option required option=RAPID_CROSSCHECK_MODE` で終了コード 2 になる
- この機能の UC BDD / ATDD の step(`features/uc/steps/persist-execution-spec.steps.js` / `features/atdd/steps/persist-execution-spec.steps.js`)は S2 の足場のままで、runner を直接起動する step を書くときは同じ条件がかかる
- step 定義は tier-facade の書き込み範囲の外のため、S4 では直していない

## 提案

- S6 で、上の step の「facade を介さずに起動する」起動に、自 slot の `*_IMPL` に加えて `RAPID_CROSSCHECK_MODE=off`(この機能は管理 DB に触らない)を渡す。facade が常に渡す 4 つの環境変数と同じ形にする(tier BDD は前提 A-020 で同じ形にしている)
- S6 / S7 でこの機能の step を実装するときも、runner を直接起動する場合は RAPID_CROSSCHECK_MODE を渡す

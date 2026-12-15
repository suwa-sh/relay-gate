---
schema_version: distillery.feedback-request/v1
feedback_id: 20261216_restart_same_run_execution_target
created_at: 2026-12-16T10:00:00+09:00
source: distillery-impl
uc_id: 5ebe8db7
---

# 利用者からの変更要求(同じ run_id の再起動で実装を動かす実行先)

## CR-5ebe8db7-003: 保存の後・公開の前に止まった runner を同じ run_id で再起動したときの実行先を、いまの動きのまま仕様に明記する

- severity: spec-gap
- related_ids: [SPEC-004-03, REQ-004]
- related_files: [docs/specs/latest/実装切替業務/実装切替ジョブ実行フロー/execution-spec.json を確定保存する/spec.md, docs/specs/latest/実装切替業務/実装切替ジョブ実行フロー/execution-spec.json を確定保存する/tier-facade.md, docs/specs/latest/_cross-cutting/api/cli-command-contract.yaml]

### 観測した事実

- 2026-12-16 の仕様の反映(シナリオ「既存の節は上書きしない」の前提に Runner Result 未公開を書き足した変更)のレビューで、次の不足が指摘された
- 保存の後・公開の前に止まった runner(`started-at.txt` だけがあり、`exitcode.txt` も `aborted.txt` も無い)を同じ run_id で通常起動すると、次のように動く
  - 解決の段が、そのときのジョブマップから実行先(`EXECUTION_TARGET_*`)を解決する
  - 保存の段は、自 slot の節が既にあるので何もしない(`execution-spec slot already exists` を出す)
  - 実装は、解決の段の実行先で起動する(CLI 契約の `finalize_execution_spec` の例示どおり)
- 再起動の前にジョブマップを変更していると、実装を動かす実行先と、`execution-spec.json` に保存済みの節の実行先が食い違う
- この動きは今回の変更より前から仕様にある(`started-at.txt` だけがある場合の通常起動の上書き再実行)。ただし実行先をどちらにするかは、文章では書かれていない
- 利用者は 2026-12-16 に、選択肢(A: いまの動きのまま明記 / B: 保存済みの節で再実行 / C: 設定エラーにする)を比べたうえで A を選んだ

### 現在の仕様と問題

| 場所 | 記述 |
|---|---|
| CLI 契約 slot runner の idempotency | `started-at.txt` だけがある場合は通常起動では上書き再実行。execution-spec.json への自 slot 節の追加は一度きり(既存なら何もしない) |
| CLI 契約 `finalize_execution_spec` の例示 | 保存の入口を呼んだ後、`EXECUTION_TARGET_*` と `ARGUMENT_LIST` で実装を起動する |
| 元の方針資料 | `execution-spec.json` は run 開始時に一度だけ確定し、リラン時の正本として使用する。job map を変更しても、実行済みまたはリラン対象の設定を上書きしない |

問題は 1 点である。

- 同じ run_id の通常起動での再起動で、実装を動かす実行先が保存済みの節ではなく、そのときのジョブマップの解決結果であることが、文章として書かれていない。読む人は、方針資料の「リラン時の正本」から、保存済みの節で再実行すると読み違えうる

元の方針資料との照合の結果は次のとおり。

- 方針資料の「リラン」は、`background-rerun.sh` が新しい run_id を発行し、元の `execution-spec.json` から復元して起動する経路を指す。同じ run_id での通常起動の再起動はリランに当たらない
- 案 A は保存済みの節を上書きしないため、「job map を変更しても、実行済みまたはリラン対象の設定を上書きしない」と食い違わない

### 変更してほしいこと

案 A(利用者決定)を仕様に書く。動き・操作・結果は変えない。細部の文言は推奨のまま決めてよい。

- 同じ run_id / role の通常起動の再起動(`started-at.txt` だけがあり、`exitcode.txt` も `aborted.txt` も無い)では、実装はそのときのジョブマップから解決した実行先で動かす。保存済みの節は使わず、変えもしない
- そのため、再起動の前にジョブマップを変更していると、保存済みの節と実際に動かした実行先が食い違いうることを書く
- 書く場所: CLI 契約の slot runner の idempotency(または `finalize_execution_spec` の説明)と、UC「execution-spec.json を確定保存する」の該当箇所(条件の説明やシナリオ「既存の節は上書きしない」の近く)
- シナリオの操作と結果、受入基準の文言は変えない

### 完了条件

- 同じ run_id の通常起動の再起動で実装を動かす実行先が、そのときのジョブマップの解決結果であることが、CLI 契約と UC の仕様から 1 つに読み取れる
- 保存済みの節は使わず変えないこと、食い違いうることが書かれている
- 既存のシナリオの操作と結果、受入基準の文言が変わっていない

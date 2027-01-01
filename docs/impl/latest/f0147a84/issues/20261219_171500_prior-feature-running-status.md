# 前の機能のシナリオが「facade の終了後に parallel_runs は RUNNING」と書いている

- uc_id: f0147a84 / 段階: S4(tier-facade の実装)/ 作成: 2026-12-19T17:15:00+09:00
- 種別: 機能どうしの仕様の食い違い(実装は止めていない)
- blocker: いいえ(tier-facade の範囲は対応済み。リポジトリ直下の統合テストは S6 / S7 で同じ対応が要る)

## 仕様の記載

| 場所 | 記載 |
|---|---|
| この機能の spec.md「状態遷移一覧」/ tier-facade.md「UC ロジック」 | foreground の 3 ファイルを中継し終えたら、parallel_runs を RUNNING → COMPLETED にする |
| 前の機能(slot 実行モードを選択して runner を起動する)のシナリオ | `facade.sh JOB001` を実行した後の Then が「parallel_runs に … status=RUNNING の行が 1 件ある」 |

## 実装で判明した事実

- `facade.sh` は起動の段と中継の段を 1 つのプロセスで続けて行う。プロセスが終わった時点の行は必ず COMPLETED で、RUNNING の行を終了後に見ることはできない
- 中継の段を入れると、前の機能のシナリオが次のとおり落ちる

| テストの段 | ファイル | 該当する Then |
|---|---|---|
| tier BDD(3 件。S4 で対応済み) | `facade/features/select-slot-mode-and-launch-runners.feature` の 26 / 35 / 57 行目 | status=RUNNING の行が 1 件ある |
| UC BDD(S6 で対応が要る) | `features/uc/select-slot-mode-and-launch-runners.feature` の 13 / 65 行目(49 行目は「RUNNING へ更新される」で、遷移を見る書き方) | status=RUNNING で存在する |
| ATDD | 該当する文言があれば S7 で同じ対応が要る | — |

## 実装での扱い(tier BDD)

- feature の文言は前の機能の仕様の転写のため変えていない
- step の実装だけを直した。確かめる内容は次の 2 つ
  - 終了後の行が COMPLETED である(更新は `WHERE status='RUNNING'` の条件付きのため、COMPLETED の行は RUNNING を経ている)
  - 実行ログに `parallel_run status changed from=STARTED to=RUNNING run_id=<run_id>` の行がある
- 直した step: `facade/features/steps/select-slot-mode-and-launch-runners.steps.js` の 3 件

## 提案(仕様への要望)

前の機能のシナリオの Then を、終了後の状態ではなく遷移で書いてもらう(例:「parallel_runs の行は STARTED から RUNNING へ更新される」)。
UC BDD の 49 行目が既にこの書き方になっている。

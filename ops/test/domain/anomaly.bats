#!/usr/bin/env bats
# domain/anomaly.sh・domain/visible_text.sh の単体テスト。
# 出典: UC「片付いていない異常を一覧で見る」spec.md「計算ルール一覧」・tier-ops.md「UC ロジック」、
#       cli-command-contract.yaml shared_rules.hang_alert・commands[list-anomalies.sh].notes

setup() {
	source "$BATS_TEST_DIRNAME/../../src/domain/anomaly.sh"
	source "$BATS_TEST_DIRNAME/../../src/domain/visible_text.sh"
	RUN=20260830T113000-JOB-A_1-3f9a1c2e
	DAY=86400
}

# 引数: file_name content 期待する「kind run_id role completed settled_code」
assert_mark() {
	anomaly_parse_mark_name "$1"
	anomaly_parse_mark_content "$2"
	local actual="$ANOMALY_MARK_KIND $ANOMALY_MARK_RUN_ID $ANOMALY_MARK_ROLE $ANOMALY_MARK_COMPLETED $ANOMALY_MARK_SETTLED_CODE"
	[ "$actual" = "$3" ] || {
		echo "$1: $actual"
		return 1
	}
}

@test "通知済みの印_規定の名前と中身の場合_種類と対象が決まること" {
	assert_mark "$RUN.foreground.receiver-lost" $'NOTIFIED\n' "receiver-lost $RUN foreground false "
	assert_mark "$RUN.foreground.run-vanished" $'NOTIFIED\n' "run-vanished $RUN foreground false "
	assert_mark "$RUN.foreground.result-unknown" $'SETTLED exit_code=255\n' "result-unknown $RUN foreground false 255"
	assert_mark "$RUN.foreground.stop-unconfirmed" $'NOTIFIED\n' "stop-unconfirmed $RUN foreground false "
	assert_mark "$RUN.green" $'HANG_SUSPECTED_NOTIFIED\n' "hang-suspected $RUN green false "
	assert_mark "$RUN.blue" $'EXEC_ERROR_NOTIFIED\n' "background-exec-error $RUN blue false "
	assert_mark "$RUN.green" $'COMPLETED\n' "hang-suspected $RUN green true "
	assert_mark "$RUN.rapid-crosscheck" $'COMPARE_ERROR_NOTIFIED\n' "rapid-crosscheck-error $RUN rapid-crosscheck false "
	assert_mark "$RUN.green.verification-not-started" $'NOTIFIED\n' "verification-not-started $RUN green false "
	assert_mark "$RUN.run.compare-missing" $'NOTIFIED\n' "compare-missing $RUN - false "
	assert_mark management-db $'NOTIFIED\n' "management-db-unavailable - - false "
}

@test "通知済みの印_印でない名前の場合_読まないこと" {
	local name
	for name in "$RUN.green.tmp" "$RUN" "$RUN.yellow" "$RUN.foreground.hang-suspected" "$RUN.rapid-crosscheck.verification-not-started" \
		management-db.tmp 20260830-JOB001-3f9a1c2e.blue; do
		run anomaly_parse_mark_name "$name"
		[ "$status" -eq 1 ] || {
			echo "$name"
			return 1
		}
	done
}

@test "通知済みの印_中身が規定の値でない場合_不正とすること" {
	local content
	for content in "" NOTIFIED $'NOTIFIED\r\n' $'NOTIFIED\n\n' $' NOTIFIED\n' $'SETTLED exit_code=\n' $'SETTLED exit_code=0'; do
		anomaly_parse_mark_name "$RUN.foreground.result-unknown"
		run anomaly_parse_mark_content "$content"
		[ "$status" -eq 1 ]
	done
	for content in $'MONITORING\n' $'COMPARE_ERROR_NOTIFIED\n' $'NOTIFIED\n'; do
		anomaly_parse_mark_name "$RUN.green"
		run anomaly_parse_mark_content "$content"
		[ "$status" -eq 1 ]
	done
	anomaly_parse_mark_name "$RUN.foreground.receiver-lost"
	run anomaly_parse_mark_content $'SETTLED exit_code=0\n'
	[ "$status" -eq 1 ]
}

@test "job_id_区切り文字を含む場合_時刻と乱数を除いた中央を取り出すこと" {
	anomaly_job_id "$RUN"
	[ "$ANOMALY_JOB_ID" = JOB-A_1 ]
	anomaly_job_id -
	[ "$ANOMALY_JOB_ID" = - ]
}

# 引数: 期待(closed|open) kind age completed settled aborted rerun_succeeded
assert_closed() {
	local expected="$1" actual=open
	shift
	if anomaly_is_closed "$@"; then
		actual=closed
	fi
	[ "$actual" = "$expected" ] || {
		echo "$*: $actual"
		return 1
	}
}

@test "片付いた判定_種類ごとの条件の場合_契約のとおりであること" {
	local week=$((7 * DAY))
	assert_closed open receiver-lost $((week - 1)) false "" false false
	assert_closed closed receiver-lost "$week" false "" false false
	assert_closed open result-unknown $((90 * DAY)) false "" false false
	assert_closed open result-unknown $((week - 1)) false 0 false false
	assert_closed closed run-vanished "$week" false 0 false false
	assert_closed closed stop-unconfirmed 0 false "" true false
	assert_closed open compare-missing $((DAY - 1)) false "" false false
	assert_closed closed compare-missing "$DAY" false "" false false
	assert_closed closed verification-not-started "$DAY" false "" false false
	assert_closed open hang-suspected $((90 * DAY)) false "" false false
	assert_closed closed hang-suspected 0 true "" false false
	assert_closed closed background-exec-error 0 false "" true false
	assert_closed open management-db-unavailable $((90 * DAY)) false "" false false
	assert_closed closed background-exec-error 0 false "" false true
	assert_closed closed hang-suspected 0 false "" false true
}

# 引数: 期待(process exit_code) exit outcome aborted impl settled
assert_recorded() {
	local expected="$1"
	shift
	anomaly_judge_recorded "$@" || true
	[ "$ANOMALY_PROCESS $ANOMALY_EXIT_CODE" = "$expected" ] || {
		echo "$*: $ANOMALY_PROCESS $ANOMALY_EXIT_CODE"
		return 1
	}
}

@test "業務処理の状態_終わった記録がある場合_記録の終了コードで決まること" {
	assert_recorded "stopped 1" 1 "" false "" ""
	assert_recorded "stopped 0" 0 "" true "" ""
	assert_recorded "stopped 3" 6 result-unknown false 3 ""
	assert_recorded "stopped 0" 6 result-unknown false "" 0
	assert_recorded "stopped -" 6 stop-unconfirmed true "" ""
	assert_recorded "stopped -" "" "" true 143 ""
	assert_recorded "unknown unknown" 6 result-unknown false "" ""
	run anomaly_judge_recorded 6 result-unknown false "" ""
	[ "$status" -eq 1 ]
}

@test "業務処理の状態_プロセスを調べた場合_答えと終了コードの記録で決まること" {
	anomaly_judge_probed running ""
	[ "$ANOMALY_PROCESS $ANOMALY_EXIT_CODE" = "running -" ]
	anomaly_judge_probed stopped ""
	[ "$ANOMALY_PROCESS $ANOMALY_EXIT_CODE" = "stopped unknown" ]
	anomaly_judge_probed unknown 0
	[ "$ANOMALY_PROCESS $ANOMALY_EXIT_CODE" = "stopped 0" ]
	anomaly_judge_probed unknown ""
	[ "$ANOMALY_PROCESS $ANOMALY_EXIT_CODE" = "unknown unknown" ]
}

@test "再実行の可否_本番に関わる異常の場合_動いていればwaitでそれ以外はcheckであること" {
	local kind
	for kind in receiver-lost run-vanished result-unknown stop-unconfirmed; do
		anomaly_rerun "$kind" running
		[ "$ANOMALY_RERUN" = wait ]
		anomaly_rerun "$kind" stopped
		[ "$ANOMALY_RERUN" = check ]
		anomaly_rerun "$kind" unknown
		[ "$ANOMALY_RERUN" = check ]
	done
	anomaly_rerun hang-suspected running
	[ "$ANOMALY_RERUN" = - ]
}

# 引数: 期待 kind role process unresolved host artifact_dir comparison_skipped
assert_next() {
	local expected="$1"
	shift
	anomaly_next "$@"
	[ "$ANOMALY_NEXT" = "$expected" ] || {
		echo "$*: $ANOMALY_NEXT"
		return 1
	}
}

@test "次に行うこと_種類ごとの場合_契約のとおりであること" {
	assert_next host-1 result-unknown blue unknown true host-1 /a false
	assert_next localhost run-vanished blue stopped false localhost /a false
	assert_next - run-vanished - unknown false "" /a false
	assert_next abort-green.sh stop-unconfirmed green stopped true host-1 /a false
	assert_next - stop-unconfirmed - unknown true "" /a false
	assert_next wait receiver-lost blue running false host-1 /a false
	assert_next /a receiver-lost blue stopped false host-1 /a false
	assert_next abort-green.sh hang-suspected green running false host-1 /a false
	assert_next abort-rapid-crosscheck.sh hang-suspected rapid-crosscheck - false "" /a false
	assert_next background-rerun.sh background-exec-error green stopped false host-1 /a false
	assert_next abort-green.sh background-exec-error green unknown true host-1 /a false
	assert_next background-rerun.sh rapid-crosscheck-error rapid-crosscheck - false "" /a false
	assert_next validate-config.sh verification-not-started green - false "" /a false
	assert_next background-rerun.sh compare-missing - - false "" /a false
	assert_next - compare-missing - - false "" /a true
	assert_next management-db management-db-unavailable - - false "" /a false
}

@test "可視表記_制御文字を含む場合_契約の表記に置き換わること" {
	visible_text $'a\tb\nc\x1bd\x7f\xc2\x85\\e'
	[ "$VISIBLE_TEXT" = 'a\tb\nc\u001bd\u007f\u0085\e' ]
	visible_text '業務 & * ?'
	[ "$VISIBLE_TEXT" = '業務 & * ?' ]
}

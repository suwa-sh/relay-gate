#!/usr/bin/env bats
# usecase/wait_for_background.sh(確報の前に、動いている検証側を待つ)の単体テスト(実ファイル)。
# 出典: cli-command-contract.yaml commands[final-crosscheck-runner.sh].background_wait
bats_require_minimum_version 1.5.0

setup() {
	local file
	for file in domain/visible_text domain/relay_gate_clock repository/env_file repository/background_progress gateway/execution_log \
		usecase/command_config usecase/final_config usecase/wait_for_background; do
		source "$BATS_TEST_DIRNAME/../../src/$file.sh"
	done
	execution_log_open final-crosscheck-runner.sh "$BATS_TEST_TMPDIR"
	export TZ=UTC RELAY_GATE_NOW=2026-08-30T21:00:00Z
	VAR="$BATS_TEST_TMPDIR/var"
	WAIT_FOR_BACKGROUND_INTERVAL_SEC=0.1
	RUN=20260830T113000-JOB001-00000001
	mkdir -p "$VAR/facade"
}

# 引数: run_id 本番の role 検証側の role 検証側の終了コード(空なら実行中)
place_run() {
	mkdir -p "$VAR/facade/$1/$2" "$VAR/facade/$1/$3"
	echo "$2" >"$VAR/facade/$1/running.lock"
	echo x | tee "$VAR/facade/$1/$2/started-at.txt" >"$VAR/facade/$1/$3/started-at.txt"
	[ -z "$4" ] || echo "$4" >"$VAR/facade/$1/$3/exitcode.txt"
}

# 引数: 期待する標準エラーの行...
assert_lines() {
	[ "${WAIT_FOR_BACKGROUND_LINES[*]}" = "$*" ] || {
		printf '%s\n' "${WAIT_FOR_BACKGROUND_LINES[@]}"
		return 1
	}
	run --separate-stderr wait_for_background_print
	[ "$stderr" = "$(printf '%s\n' "$@")" ]
}

@test "検証側を待つ_動いている検証側がある場合_終わってから戻り成功していれば何も出さないこと" {
	place_run "$RUN" blue green ""
	(
		sleep 0.5
		echo 0 >"$VAR/facade/$RUN/green/exitcode.txt"
	) 3>&- &
	wait_for_background "$VAR"
	[ -e "$VAR/facade/$RUN/green/exitcode.txt" ]
	assert_lines ""
}

@test "検証側を待つ_上限を過ぎた場合と成功していない検証側がある場合_一覧にすること" {
	WAIT_FOR_BACKGROUND_LIMIT_SEC=1
	place_run "$RUN" blue green ""
	place_run 20260830T113100-JOB002-00000002 green blue 9
	place_run 20260830T113200-JOB003-00000003 blue green 0
	# 対象は過去 7 日以内に始まった実行
	place_run 20260823T205959-JOB004-00000004 blue green 9
	place_run 20260823T210000-JOB006-00000006 blue green 9
	mkdir -p "$VAR/facade/20260830T113300-JOB005-00000005/blue"
	wait_for_background "$VAR"
	assert_lines "warn: background is not succeeded run_id=20260823T210000-JOB006-00000006 role=green result=failed" \
		"warn: background is not succeeded run_id=$RUN role=green result=running" \
		"warn: background is not succeeded run_id=20260830T113100-JOB002-00000002 role=blue result=failed"
}

@test "検証側を待つ_上限が0の場合_調べないこと" {
	mkdir "$BATS_TEST_TMPDIR/config"
	echo FINAL_WAIT_BACKGROUND_LIMIT_SEC=0 >"$BATS_TEST_TMPDIR/config/final-crosscheck.env"
	final_config_load "$BATS_TEST_TMPDIR/config"
	wait_for_background_load_config
	place_run "$RUN" blue green ""
	wait_for_background "$VAR"
	assert_lines ""
}

@test "検証側を待つ_実行記録の置き場が見えない場合_警告して戻ること" {
	wait_for_background "$BATS_TEST_TMPDIR/none"
	assert_lines "warn: background is not checked; artifact dir is not readable path: $BATS_TEST_TMPDIR/none/facade"
}

@test "検証側を待つ_上限の値が不正な場合_設定エラーであること" {
	mkdir "$BATS_TEST_TMPDIR/config"
	echo FINAL_WAIT_BACKGROUND_LIMIT_SEC=-1 >"$BATS_TEST_TMPDIR/config/final-crosscheck.env"
	final_config_load "$BATS_TEST_TMPDIR/config"
	run --separate-stderr wait_for_background_load_config
	[ "$status" -eq 2 ]
	[ "${stderr_lines[0]}" = "error: invalid value key=FINAL_WAIT_BACKGROUND_LIMIT_SEC value=-1 path: $BATS_TEST_TMPDIR/config/final-crosscheck.env" ]
}

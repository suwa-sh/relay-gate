#!/usr/bin/env bats
bats_require_minimum_version 1.5.0
# hang-detector.sh の統合テスト(実プロセス・実ファイル)。features の Scenario に無い境目だけを見る。
# 出典: cli-command-contract.yaml commands[hang-detector.sh]・shared_rules.hang_alert・config_files の hang-detector.env

setup() {
	DETECT="$BATS_TEST_DIRNAME/../../bin/hang-detector.sh"
	export RELAY_GATE_ARTIFACT_ROOT="$BATS_TEST_TMPDIR/var" RELAY_GATE_CONFIG_DIR="$BATS_TEST_TMPDIR/config" RELAY_GATE_LOG_DIR="$BATS_TEST_TMPDIR/log"
	export TZ=UTC RELAY_GATE_NOW=2026-08-30T12:45:00Z
	RUN=20260830T113000-JOB001-3f9a1c2e
	RUN_DIR="$RELAY_GATE_ARTIFACT_ROOT/facade/$RUN"
	MARKS="$RELAY_GATE_ARTIFACT_ROOT/hang-detector-notified"
	mkdir -p "$RUN_DIR/blue" "$RUN_DIR/green" "$RELAY_GATE_CONFIG_DIR"
	echo RAPID_CROSSCHECK_MODE=off >"$RELAY_GATE_CONFIG_DIR/feature-flag.env"
	: >"$RELAY_GATE_CONFIG_DIR/hang-detector.env"
	finished_run
}

# blue(foreground)と green(background)が正常に終わった run
finished_run() {
	spec 60
	echo blue >"$RUN_DIR/running.lock"
	: >"$RUN_DIR/receiver.lock"
	: >"$RUN_DIR/received.txt"
	echo 2026-08-30T11:30:05Z | tee "$RUN_DIR/blue/started-at.txt" >"$RUN_DIR/green/started-at.txt"
	echo 0 | tee "$RUN_DIR/blue/exitcode.txt" >"$RUN_DIR/green/exitcode.txt"
}

# 引数: green の hang_detect_limit_minutes(JSON の字面)
spec() {
	printf '{"run_id":"%s","slots":{"blue":{"mode":"foreground","host":null},"green":{"mode":"background","host":null,"hang_detect_limit_minutes":%s}}}' \
		"$RUN" "$1" >"$RUN_DIR/execution-spec.json"
}

# run のファイルを消す
# 引数: run ディレクトリからのパス...
drop() {
	local name
	for name in "$@"; do
		rm "${RUN_DIR:?}/$name"
	done
}

# 引数: 期待する終了コード 期待する標準エラーの行...
assert_patrol() {
	local expected="$1"
	shift
	run --separate-stderr "$DETECT"
	[ "$status" -eq "$expected" ] && [ -z "$output" ] && [ "$stderr" = "$(printf '%s\n' "$@")" ] || {
		echo "status=$status" "$stderr"
		return 1
	}
}

@test "hang-detector_設定の誤りの場合_走査せずに契約の文言で終了コード2であること" {
	local env="$RELAY_GATE_CONFIG_DIR/hang-detector.env" flags="$RELAY_GATE_CONFIG_DIR/feature-flag.env"
	echo BACKGROUND_ALERT_EXIT_CODE=1 >"$env"
	assert_patrol 2 "error: invalid value key=BACKGROUND_ALERT_EXIT_CODE value=1 path: $env" "hint: use 0 or 3"
	echo NOTIFY_COMMAND=notify >"$env"
	assert_patrol 2 "error: file not executable key=NOTIFY_COMMAND path=notify"
	echo "NOTIFY_COMMAND=$BATS_TEST_TMPDIR/missing" >"$env"
	assert_patrol 2 "error: file not executable key=NOTIFY_COMMAND path=$BATS_TEST_TMPDIR/missing"
	: >"$env"
	echo RAPID_CROSSCHECK_MODE=on >"$flags"
	assert_patrol 2 "error: invalid value key=RAPID_CROSSCHECK_MODE value=on" "hint: use foreground, background or off"
	echo A=1 >"$flags"
	assert_patrol 2 "error: option required option=RAPID_CROSSCHECK_MODE path: $flags"
	mv "$flags" "$flags.off"
	assert_patrol 2 "error: config file not found path: $flags"
	mv "$env" "$env.off"
	assert_patrol 2 "error: config file not found path: $env"
	[ ! -e "$RELAY_GATE_ARTIFACT_ROOT/hang-detector-last-run.txt" ]
}

@test "hang-detector_正常に終わった実行だけの場合_何も知らせず最後に見回った日時を残すこと" {
	assert_patrol 0 ""
	[ "$(cat "$RELAY_GATE_ARTIFACT_ROOT/hang-detector-last-run.txt")" = 2026-08-30T12:45:00 ]
	[ ! -e "$MARKS" ]
	grep -q ' INFO scan finished targets=1 judged=2 alerts=0$' "$RELAY_GATE_LOG_DIR/hang-detector.sh.log"
}

@test "hang-detector_最後に見回った日時を書けない場合_終了コード6で知らせること" {
	mkdir "$RELAY_GATE_ARTIFACT_ROOT/hang-detector-last-run.txt"
	assert_patrol 6 "error: last run save failed path: $RELAY_GATE_ARTIFACT_ROOT/hang-detector-last-run.txt"
}

@test "hang-detector_始まる前に失敗した検証側の場合_execution-spec.jsonに節が無くても実行エラーとして知らせること" {
	drop green/started-at.txt
	echo 2 >"$RUN_DIR/green/exitcode.txt"
	printf '{"slots":{"blue":{"mode":"foreground","host":null}}}' >"$RUN_DIR/execution-spec.json"
	assert_patrol 3 "alert: level=warning kind=background-exec-error run_id=$RUN role=green job_id=JOB001 elapsed_minutes=74"
}

@test "hang-detector_execution-spec.jsonの値を使えない場合_warnを出して本番の異常は判定を続けること" {
	local invalid="warn: execution-spec invalid run_id=$RUN key=slots.green.hang_detect_limit_minutes"
	drop green/exitcode.txt received.txt
	spec null
	assert_patrol 6 "$invalid" "alert: level=error kind=receiver-lost run_id=$RUN role=blue job_id=JOB001 elapsed_minutes=74"
	assert_patrol 0 "$invalid"
}

@test "hang-detector_始まらないまますべて消えた実行の場合_run_idの日時から数えて途中で消えたと知らせること" {
	drop {blue,green}/{started-at,exitcode}.txt received.txt execution-spec.json
	RELAY_GATE_NOW=2026-08-30T11:30:59Z assert_patrol 0 ""
	assert_patrol 6 "alert: level=error kind=run-vanished run_id=$RUN role=blue job_id=JOB001 elapsed_minutes=75"
	assert_patrol 0 ""
}

@test "hang-detector_比較を行えなかった印がある場合_比較の抜けを1回だけ知らせること" {
	echo reason=management-db >"$RUN_DIR/comparison-skipped.txt"
	assert_patrol 3 "alert: level=warning kind=compare-missing run_id=$RUN role=- job_id=JOB001 elapsed_minutes=74"
	assert_patrol 0 ""
}

@test "hang-detector_検証側が始まらない場合_FOREGROUND_START_LIMIT_SECに300秒を足した時間を過ぎてから知らせること" {
	drop green/{started-at,exitcode}.txt
	echo FOREGROUND_START_LIMIT_SEC=600 >"$RELAY_GATE_CONFIG_DIR/job-runtime.env"
	RELAY_GATE_NOW=2026-08-30T11:45:05Z assert_patrol 0 ""
	RELAY_GATE_NOW=2026-08-30T11:45:06Z assert_patrol 3 "alert: level=warning kind=verification-not-started run_id=$RUN role=green job_id=JOB001 elapsed_minutes=15"
}

@test "hang-detector_走査の窓より古い場合_追いかけている異常だけを見ること" {
	drop {blue,green}/exitcode.txt
	RELAY_GATE_NOW=2026-09-10T00:00:00Z assert_patrol 0 ""
	mkdir "$MARKS"
	echo NOTIFIED >"$MARKS/$RUN.foreground.run-vanished"
	echo EXEC_ERROR_NOTIFIED >"$MARKS/$RUN.green"
	echo 5 >"$RUN_DIR/blue/impl-exitcode.txt"
	RELAY_GATE_NOW=2026-09-10T00:00:00Z assert_patrol 6 \
		"alert: level=error kind=run-vanished run_id=$RUN role=blue job_id=JOB001 elapsed_minutes=15149 settled_exit_code=5"
	RELAY_GATE_NOW=2026-09-10T00:00:00Z assert_patrol 0 ""
}

@test "hang-detector_通知コマンドが終わらない場合_30秒で打ち切り終了コードを変えないこと" {
	# 上限の値だけを短くした写しで確かめる
	cp -r "$BATS_TEST_DIRNAME/../../bin" "$BATS_TEST_DIRNAME/../../src" "$BATS_TEST_TMPDIR/"
	grep -q '^NOTIFY_COMMAND_LIMIT_SEC=30$' "$BATS_TEST_TMPDIR/src/gateway/notify_command.sh"
	sed -i 's/^NOTIFY_COMMAND_LIMIT_SEC=30$/NOTIFY_COMMAND_LIMIT_SEC=1/' "$BATS_TEST_TMPDIR/src/gateway/notify_command.sh"
	DETECT="$BATS_TEST_TMPDIR/bin/hang-detector.sh"
	printf '#!/bin/sh\necho noise\nexec sleep 60\n' >"$BATS_TEST_TMPDIR/notify"
	chmod +x "$BATS_TEST_TMPDIR/notify"
	echo "NOTIFY_COMMAND=$BATS_TEST_TMPDIR/notify" >"$RELAY_GATE_CONFIG_DIR/hang-detector.env"
	echo 1 >"$RUN_DIR/green/exitcode.txt"
	assert_patrol 3 "alert: level=warning kind=background-exec-error run_id=$RUN role=green job_id=JOB001 elapsed_minutes=74" \
		"warn: notify command failed exit_code=124"
}

@test "hang-detector_実行ログに書けない場合_warnを出して見回りを続けること" {
	RELAY_GATE_LOG_DIR="$RUN_DIR/received.txt" assert_patrol 0 "warn: log dir is not writable path: $RUN_DIR/received.txt"
}

@test "hang-detector_前の実行を待っている検証側の場合_待つ上限の分だけ長く見てから知らせること" {
	drop green/{started-at,exitcode}.txt
	printf 'limit_sec=3000\nrun_id=x\n' >"$RUN_DIR/green/waiting.txt"
	RELAY_GATE_NOW=2026-08-30T12:30:05Z assert_patrol 0 ""
	RELAY_GATE_NOW=2026-08-30T12:30:06Z assert_patrol 3 "alert: level=warning kind=verification-not-started run_id=$RUN role=green job_id=JOB001 elapsed_minutes=60"
}

@test "hang-detector_7日の上限まで待つ検証側が消えた場合_既定の走査の窓で知らせること" {
	drop green/{started-at,exitcode}.txt
	printf 'limit_sec=604800\nrun_id=x\n' >"$RUN_DIR/green/waiting.txt"
	RELAY_GATE_NOW=2026-09-06T11:40:05Z assert_patrol 0 ""
	RELAY_GATE_NOW=2026-09-06T11:40:06Z assert_patrol 3 "alert: level=warning kind=verification-not-started run_id=$RUN role=green job_id=JOB001 elapsed_minutes=10090"
}

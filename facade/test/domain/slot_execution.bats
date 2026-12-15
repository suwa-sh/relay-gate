#!/usr/bin/env bats
# UC 5ebe8db7(実装スクリプトを実行して Runner Result を出力する)× tier-facade: domain/slot_execution.sh の単体テスト。
# 対象: spec.md「分岐条件一覧」(slot 実行の状態導出規則 / 引数連結規則)「計算ルール一覧」(状態導出 / runner 終了コード / SSH コマンド / リラン由来判定)。

bats_require_minimum_version 1.5.0

setup() {
	# shellcheck source=/dev/null
	source "$BATS_TEST_DIRNAME/../../src/domain/slot_execution.sh"
}

@test "judge_slot_status_exitcode_txtが0の場合_SUCCEEDEDであること" {
	# Act
	judge_slot_status true 0 false

	# Assert
	[ "$SLOT_EXECUTION_STATUS" = "SUCCEEDED" ]
}

@test "judge_slot_status_exitcode_txtが0以外の場合_FAILEDであること" {
	# Arrange / Act / Assert(4 は実装の失敗、6 は実行エラー、空は値を読めなかった exitcode.txt)
	local value
	for value in 4 6 255 ""; do
		judge_slot_status true "$value" false
		[ "$SLOT_EXECUTION_STATUS" = "FAILED" ]
	done
}

@test "judge_slot_status_exitcode_txtが無くaborted_txtがある場合_ABORTEDであること" {
	# Act
	judge_slot_status false "" true

	# Assert
	[ "$SLOT_EXECUTION_STATUS" = "ABORTED" ]
}

@test "judge_slot_status_どちらも無い場合_RUNNINGであること" {
	# Act
	judge_slot_status false "" false

	# Assert
	[ "$SLOT_EXECUTION_STATUS" = "RUNNING" ]
}

@test "judge_slot_status_exitcode_txtとaborted_txtの両方がある場合_exitcode_txtを優先すること" {
	# Act / Assert
	judge_slot_status true 0 true
	[ "$SLOT_EXECUTION_STATUS" = "SUCCEEDED" ]
	judge_slot_status true 4 true
	[ "$SLOT_EXECUTION_STATUS" = "FAILED" ]
}

@test "slot_execution_is_ssh_failure_255の場合だけ_ssh自身の失敗であること" {
	# Act / Assert(0〜254 はリモートの実装の終了コード)
	slot_execution_is_ssh_failure 255
	run ! slot_execution_is_ssh_failure 0
	run ! slot_execution_is_ssh_failure 6
	run ! slot_execution_is_ssh_failure 254
}

@test "slot_execution_completes_parallel_run_parent_run_idがありbackgroundの場合だけ_真であること" {
	# Act / Assert
	slot_execution_completes_parallel_run "20260830T113000-JOB001-3f9a1c2e" background
	run ! slot_execution_completes_parallel_run "" background
	run ! slot_execution_completes_parallel_run "20260830T113000-JOB001-3f9a1c2e" foreground
	run ! slot_execution_completes_parallel_run "" foreground
}

@test "slot_execution_remote_command_引数が無い場合_cdとscriptを&&でつないだ文字列であること" {
	# Act
	slot_execution_remote_command /var/app/work /opt/app/bin/job001.sh

	# Assert
	[ "$SLOT_EXECUTION_REMOTE_COMMAND" = "cd /var/app/work && /opt/app/bin/job001.sh" ]
}

@test "slot_execution_remote_command_引数がある場合_順序を保って1つずつ単一引用符で囲むこと" {
	# Act
	slot_execution_remote_command /var/app/work /opt/app/bin/job001.sh --mode "p2 p3" "it's" 'a;b' '$HOME' ""

	# Assert
	[ "$SLOT_EXECUTION_REMOTE_COMMAND" = "cd /var/app/work && /opt/app/bin/job001.sh '--mode' 'p2 p3' 'it'\\''s' 'a;b' '\$HOME' ''" ]
}

@test "slot_execution_remote_command_シェルが解釈した場合_引数が1つずつ元の値で届くこと" {
	# Arrange(改行・引用符・展開の記号を含む引数)
	local work="$BATS_TEST_TMPDIR/work dir" script="$BATS_TEST_TMPDIR/print args.sh"
	mkdir -p "$work"
	printf '%s\n' '#!/usr/bin/env bash' 'pwd' 'printf "[%s]\n" "$#" "$@"' >"$script"
	chmod +x "$script"
	local newline=$'line1\nline2'

	# Act(接続先のシェルと同じく、1 つの文字列として解釈させる)
	slot_execution_remote_command "$work" "$script" "a b" "it's" '"q"' '$(id)' '`id`' "$newline" '*'
	run sh -c "$SLOT_EXECUTION_REMOTE_COMMAND"

	# Assert
	[ "$status" -eq 0 ]
	[ "$output" = "$(cd "$work" && pwd)
[7]
[a b]
[it's]
[\"q\"]
[\$(id)]
[\`id\`]
[line1
line2]
[*]" ]
}

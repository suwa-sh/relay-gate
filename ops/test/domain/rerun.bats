#!/usr/bin/env bats
# domain/rerun_decision.sh と domain/restored_spec.sh の単体テスト。
# 出典: UC「リラン対象を検証する」tier-ops.md「事前検証表」、UC「元の execution-spec.json から復元して新しい run_id で起動する」tier-ops.md

setup() {
	source "$BATS_TEST_DIRNAME/../../src/domain/execution_spec_reader.sh"
	source "$BATS_TEST_DIRNAME/../../src/domain/rerun_decision.sh"
	source "$BATS_TEST_DIRNAME/../../src/domain/restored_spec.sh"
	SOURCE=20260830T113000-JOB001-3f9a1c2e
	NEW=20260830T124500-JOB001-7b2d9e01
	AT=2026-08-30T12:45:00Z
}

# 引数: 期待する理由(可なら空) mode status
assert_slot() {
	rerun_decision_check_slot "$SOURCE" green "$2" "$3" || true
	[ "$RERUN_DECISION_REASON" = "$1" ] || {
		echo "$2 $3: $RERUN_DECISION_REASON"
		return 1
	}
}

@test "slotの可否_modeと状態の組の場合_事前検証表のとおりであること" {
	local status
	for status in SUCCEEDED FAILED ABORTED; do
		assert_slot "" background "$status"
		assert_slot mode_not_background foreground "$status"
	done
	assert_slot source_running background RUNNING
	assert_slot source_not_started background -
	assert_slot mode_not_background off -
}

@test "依頼の可否_終わっていない場合_理由と対処を返すこと" {
	local pair
	for pair in RUNNING:request_running REQUESTED:request_not_terminal CLAIMED:request_not_terminal :request_not_found; do
		run rerun_decision_check_request "$SOURCE" "${pair%%:*}"
		[ "$status" -eq 1 ]
		rerun_decision_check_request "$SOURCE" "${pair%%:*}" || true
		[ "$RERUN_DECISION_REASON" = "${pair#*:}" ]
		[[ "$RERUN_DECISION_HINT" == "hint: "* ]]
	done
	rerun_decision_check_request "$SOURCE" ABORTED
	[ -z "$RERUN_DECISION_HINT" ]
}

@test "復元_初回の実行の文書の場合_3つのキーだけが変わること" {
	local document
	document="$(printf '{\n  "run_id": "%s",\n  "parent_run_id": null,\n  "params": ["a \\"run_id\\": \\"x\\"", "]"],\n  "slots": {"green": {"script": "/opt/run_id.sh"}}\n}' "$SOURCE")"
	execution_spec_read "$document"
	restored_spec_build "$document" "$NEW" "$SOURCE" "$AT"
	[ "$RESTORED_SPEC_PARAMS" = '["a \"run_id\": \"x\"", "]"]' ]
	[ "$RESTORED_SPEC_DOCUMENT" = "$(printf '{\n  "run_id": "%s",\n  "restored_at": "%s",\n  "parent_run_id": "%s",\n  "params": ["a \\"run_id\\": \\"x\\"", "]"],\n  "slots": {"green": {"script": "/opt/run_id.sh"}}\n}' "$NEW" "$AT" "$SOURCE")" ]
}

@test "復元_リランした文書の場合_キーを増やさずに書き換えること" {
	local document='{"run_id":"r1","restored_at":"2026-08-30T01:00:00Z","parent_run_id":"r0","params":[]}'
	execution_spec_read "$document"
	restored_spec_build "$document" "$NEW" "$SOURCE" "$AT"
	[ "$RESTORED_SPEC_DOCUMENT" = "{\"run_id\":\"$NEW\",\"restored_at\":\"$AT\",\"parent_run_id\":\"$SOURCE\",\"params\":[]}" ]
}

@test "必須キー_欠けている場合_欠けたキーをすべて返すこと" {
	execution_spec_read '{"job_id":"JOB001","slots":{"green":{"host":null,"user":null,"script":"/s","work_dir":"/w","fixed_params":[],"hang_detect_limit_minutes":60}}}'
	run restored_spec_check_keys green
	[ "$status" -eq 1 ]
	restored_spec_check_keys green || true
	[ "$RESTORED_SPEC_MISSING" = "params slots.green.impl_version" ]
}

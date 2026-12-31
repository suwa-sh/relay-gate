#!/usr/bin/env bats
# domain/housekeep_unit.sh の単体テスト。
# 出典: cli-command-contract.yaml shared_rules.housekeep_rules、判定 UC tier-ops.md「実行の単位」「実行ごとの終端判定」

setup() {
	export TZ=UTC
	source "$BATS_TEST_DIRNAME/../../src/domain/relay_gate_clock.sh"
	source "$BATS_TEST_DIRNAME/../../src/domain/local_time.sh"
	source "$BATS_TEST_DIRNAME/../../src/domain/housekeep_unit.sh"
}

# 引数: 「先頭: 単位内の実行」...
assert_units() {
	local root actual=()
	housekeep_unit_build
	for root in ${HOUSEKEEP_UNIT_ROOTS[@]+"${HOUSEKEEP_UNIT_ROOTS[@]}"}; do
		actual+=("$root: ${HOUSEKEEP_UNIT_MEMBERS[$root]}")
	done
	[ "$(printf '%s\n' "${actual[@]}" | sort)" = "$(printf '%s\n' "$@")" ] || {
		printf '%s\n' "${actual[@]}"
		return 1
	}
}

@test "単位の組み立て_親子孫と独立した実行がある場合_つながりごとに1単位であること" {
	HOUSEKEEP_UNIT_RUN_IDS=(a b c d)
	HOUSEKEEP_UNIT_PARENTS=([b]=a [d]=b)
	assert_units "a: a b d" "c: c"
}

@test "単位の組み立て_親が残っていない兄弟の場合_1単位で先頭は最も小さい実行であること" {
	HOUSEKEEP_UNIT_RUN_IDS=(b c)
	HOUSEKEEP_UNIT_PARENTS=([b]=a [c]=a)
	assert_units "b: b c"
}

@test "単位の組み立て_管理DBと成果物で親が違う場合_両方の親とつながること" {
	HOUSEKEEP_UNIT_RUN_IDS=(a b c)
	HOUSEKEEP_UNIT_PARENTS=([c]="a b")
	assert_units "a: a b c"
}

@test "単位の組み立て_親子が輪になっている場合_終わって1単位であること" {
	HOUSEKEEP_UNIT_RUN_IDS=(a b)
	HOUSEKEEP_UNIT_PARENTS=([a]=b [b]=a)
	assert_units "a: a b"
	housekeep_unit_depths a
	[ "${#HOUSEKEEP_UNIT_DEPTHS[@]}" -eq 2 ]
}

@test "親子の深さ_run_idの順が親子の順と違う場合_子孫ほど深いこと" {
	HOUSEKEEP_UNIT_RUN_IDS=(a b c)
	HOUSEKEEP_UNIT_PARENTS=([a]=b [b]=c)
	assert_units "c: a b c"
	housekeep_unit_depths c
	[ "${HOUSEKEEP_UNIT_DEPTHS[a]} ${HOUSEKEEP_UNIT_DEPTHS[b]} ${HOUSEKEEP_UNIT_DEPTHS[c]}" = "2 1 0" ]
}

# 引数: 期待する「状態 終了日時(epoch 秒。無ければ -) 日時が無いテーブル」 housekeep_unit_judge_db の引数...
assert_member() {
	local expected="$1"
	shift
	housekeep_unit_judge_db "$@"
	[ "$HOUSEKEEP_MEMBER_STATE ${HOUSEKEEP_MEMBER_ENDED:--}$HOUSEKEEP_MEMBER_NULL_TABLES" = "$expected" ] || {
		echo "$HOUSEKEEP_MEMBER_STATE ${HOUSEKEEP_MEMBER_ENDED:--}$HOUSEKEEP_MEMBER_NULL_TABLES"
		return 1
	}
}

@test "管理DBの行の判定_すべて終端の場合_最も遅い日時であること" {
	assert_member "finished 30" "COMPLETED 1970-01-01T00:00:10" \
		"foreground SUCCEEDED 1970-01-01T00:00:10;background FAILED 1970-01-01T00:00:30;" "ABORTED 1970-01-01T00:00:20" ""
	assert_member "finished 40" "ABORTED 1970-01-01T00:00:10" "" "SUCCEEDED 1970-01-01T00:00:40" ""
}

@test "管理DBの行の判定_終わっていない行がある場合_日時の抜けより先に未終了であること" {
	housekeep_unit_judge_db "COMPLETED -" "background RUNNING -;" "" ""
	[ "$HOUSEKEEP_MEMBER_STATE" = unfinished ]
	[ -z "$HOUSEKEEP_MEMBER_NULL_TABLES" ]
	housekeep_unit_judge_db "COMPLETED 1970-01-01T00:00:10" "" "CLAIMED -" ""
	[ "$HOUSEKEEP_MEMBER_STATE" = unfinished ]
}

@test "管理DBの行の判定_終端なのに日時が無い場合_判定できずテーブル名を1回ずつ挙げること" {
	housekeep_unit_judge_db "COMPLETED -" "foreground SUCCEEDED -;background SUCCEEDED -;" "FAILED -" ""
	[ "$HOUSEKEEP_MEMBER_STATE" = undeterminable ]
	[ "$HOUSEKEEP_MEMBER_NULL_TABLES" = " parallel_runs slot_executions rapid_crosscheck_requests" ]
}

@test "管理DBの行の判定_途中で消えたforegroundの場合_foregroundの行だけ終わったものとすること" {
	assert_member "finished 50" "RUNNING -" "foreground RUNNING -;background SUCCEEDED 1970-01-01T00:00:30;" "" 50
	assert_member "finished 60" "RUNNING -" "foreground RUNNING -;background SUCCEEDED 1970-01-01T00:01:00;" "" 50
	housekeep_unit_judge_db "RUNNING -" "foreground RUNNING -;background RUNNING -;" "" 50
	[ "$HOUSEKEEP_MEMBER_STATE" = unfinished ]
}

@test "単位の判定_理由が重なる場合_判定できない・終わっていない・保持日数以内の順であること" {
	local undeterminable unfinished latest reason
	while read -r undeterminable unfinished latest reason; do
		housekeep_unit_judge "$undeterminable" "$unfinished" "$latest" 100
		[ "${HOUSEKEEP_UNIT_REASON:--}" = "$reason" ]
	done <<-'TABLE'
		1 1 200 undeterminable
		0 1 50 unfinished
		0 0 100 within_retention
		0 0 99 -
	TABLE
}

#!/usr/bin/env bats
# UC 5ebe8db7(実装スクリプトを実行して Runner Result を出力する)× tier-facade: domain/execution_spec_reader.sh の単体テスト。
# 対象: tier-facade.md「UC ロジック」バリデーション(復元起動の必須フィールド。host / user の片方だけ null は不正)、
#       spec.md「分岐条件一覧」(リランの実行設定復元)、契約 runner IF の options(--run-id / --job-id は spec と一致必須)。

RUN_ID="20260830T150000-JOB001-9b8c7d6e"

bats_require_minimum_version 1.5.0

setup() {
	local src="$BATS_TEST_DIRNAME/../../src/domain"
	# shellcheck source=/dev/null
	source "$src/execution_spec.sh"
	# shellcheck source=/dev/null
	source "$src/execution_spec_reader.sh"
}

# 復元起動で読む文書を組み立てる(python3 の json。引数は上書きする Python の式)
spec_document() {
	python3 -I -c '
import json, sys
d = {"schema_version": "1", "run_id": sys.argv[1], "parent_run_id": "20260830T113000-JOB001-3f9a1c2e", "job_id": "JOB001",
     "params": ["20260830"], "rapid_crosscheck_mode": "off",
     "slots": {"green": {"mode": "background", "host": "host-green-01", "user": "batch", "script": "/opt/app/bin/job001.sh",
                         "work_dir": "/var/app/work", "fixed_params": ["--mode", "full"], "hang_detect_limit_minutes": 60,
                         "credential_ref": "ssh-key-green", "map_version": "map-v3", "impl_version": "green-1.4.0",
                         "finalized_at": "2026-08-30T11:30:00Z"}}}
g = d["slots"]["green"]
for statement in sys.argv[2:]:
    exec(statement)
print(json.dumps(d, indent=2, ensure_ascii=True))
' "$RUN_ID" "$@"
}

# 文書を読んで green の復元を試みる
restore_green() {
	execution_spec_read "$1" || return 9
	execution_spec_restore "$RUN_ID" JOB001 green
}

@test "execution_spec_restore_SSH実行の節の場合_実行先と固定引数とparamsとparent_run_idを取り出すこと" {
	# Arrange
	local document
	document="$(spec_document)"

	# Act
	restore_green "$document"

	# Assert
	[ "$EXECUTION_SPEC_RESTORE_MODE" = "background" ]
	[ "$EXECUTION_SPEC_RESTORE_HOST" = "host-green-01" ]
	[ "$EXECUTION_SPEC_RESTORE_USER" = "batch" ]
	[ "$EXECUTION_SPEC_RESTORE_SCRIPT" = "/opt/app/bin/job001.sh" ]
	[ "$EXECUTION_SPEC_RESTORE_WORK_DIR" = "/var/app/work" ]
	[ "${#EXECUTION_SPEC_RESTORE_FIXED_PARAMS[@]}" -eq 2 ]
	[ "${EXECUTION_SPEC_RESTORE_FIXED_PARAMS[0]}" = "--mode" ]
	[ "${EXECUTION_SPEC_RESTORE_FIXED_PARAMS[1]}" = "full" ]
	[ "${#EXECUTION_SPEC_RESTORE_PARAMS[@]}" -eq 1 ]
	[ "${EXECUTION_SPEC_RESTORE_PARAMS[0]}" = "20260830" ]
	[ "$EXECUTION_SPEC_RESTORE_PARENT_RUN_ID" = "20260830T113000-JOB001-3f9a1c2e" ]
	[ -z "$EXECUTION_SPEC_RESTORE_VIOLATION" ]
}

@test "execution_spec_restore_hostとuserが両方nullでparent_run_idがnullの場合_ローカル実行として空文字で取り出すこと" {
	# Arrange
	local document
	document="$(spec_document 'g["host"] = None' 'g["user"] = None' 'd["parent_run_id"] = None' 'd["params"] = []' 'g["fixed_params"] = []')"

	# Act
	restore_green "$document"

	# Assert
	[ -z "$EXECUTION_SPEC_RESTORE_HOST" ]
	[ -z "$EXECUTION_SPEC_RESTORE_USER" ]
	[ -z "$EXECUTION_SPEC_RESTORE_PARENT_RUN_ID" ]
	[ "${#EXECUTION_SPEC_RESTORE_PARAMS[@]}" -eq 0 ]
	[ "${#EXECUTION_SPEC_RESTORE_FIXED_PARAMS[@]}" -eq 0 ]
}

@test "execution_spec_restore_引数にエスケープが必要な文字がある場合_元の値に戻して順序を保つこと" {
	# Arrange(JSON のエスケープ: 引用符・バックスラッシュ・改行・タブ・\uXXXX(非 ASCII とサロゲートの対))
	local document expected_newline=$'a\nb' expected_tab=$'c\td'
	document="$(spec_document 'd["params"] = ["x y", "q\"r", "back\\slash", "a\nb", "c\td", "日本語", "\U0001F600", ""]')"

	# Act
	restore_green "$document"

	# Assert
	[ "${#EXECUTION_SPEC_RESTORE_PARAMS[@]}" -eq 8 ]
	[ "${EXECUTION_SPEC_RESTORE_PARAMS[0]}" = "x y" ]
	[ "${EXECUTION_SPEC_RESTORE_PARAMS[1]}" = 'q"r' ]
	[ "${EXECUTION_SPEC_RESTORE_PARAMS[2]}" = 'back\slash' ]
	[ "${EXECUTION_SPEC_RESTORE_PARAMS[3]}" = "$expected_newline" ]
	[ "${EXECUTION_SPEC_RESTORE_PARAMS[4]}" = "$expected_tab" ]
	[ "${EXECUTION_SPEC_RESTORE_PARAMS[5]}" = "日本語" ]
	[ "${EXECUTION_SPEC_RESTORE_PARAMS[6]}" = "$(printf '\xf0\x9f\x98\x80')" ]
	[ -z "${EXECUTION_SPEC_RESTORE_PARAMS[7]}" ]
}

@test "execution_spec_restore_必須の項目が欠けている場合_最初の違反をmissingで返すこと" {
	# Arrange / Act / Assert(組: 文書への操作 | 期待する違反)
	local -a cases=(
		'del d["run_id"]|missing=run_id'
		'del d["job_id"]|missing=job_id'
		'del d["params"]|missing=params'
		'del d["slots"]["green"]|missing=slots.green'
		'del d["slots"]|missing=slots.green'
		'del g["mode"]|missing=mode'
		'del g["host"]|missing=host'
		'del g["user"]|missing=user'
		'del g["script"]|missing=script'
		'del g["work_dir"]|missing=work_dir'
		'del g["fixed_params"]|missing=fixed_params'
		'g["script"] = ""|missing=script'
		'g["work_dir"] = ""|missing=work_dir'
	)
	local entry document status
	for entry in "${cases[@]}"; do
		document="$(spec_document "${entry%%|*}")"
		status=0
		restore_green "$document" || status=$?
		[ "$status" -eq 1 ] && [ "$EXECUTION_SPEC_RESTORE_VIOLATION" = "${entry##*|}" ] || {
			echo "case=[$entry] status=$status violation=$EXECUTION_SPEC_RESTORE_VIOLATION"
			return 1
		}
	done
}

@test "execution_spec_restore_hostとuserの片方だけがnullの場合_nullの側をmissingで返すこと" {
	# Arrange
	local document status=0

	# Act / Assert
	document="$(spec_document 'g["host"] = None')"
	restore_green "$document" || status=$?
	[ "$status" -eq 1 ]
	[ "$EXECUTION_SPEC_RESTORE_VIOLATION" = "missing=host" ]

	status=0
	document="$(spec_document 'g["user"] = None')"
	restore_green "$document" || status=$?
	[ "$status" -eq 1 ]
	[ "$EXECUTION_SPEC_RESTORE_VIOLATION" = "missing=user" ]
}

@test "execution_spec_restore_run_idかjob_idが引数と違う場合_mismatchで返すこと" {
	# Arrange
	local document status=0

	# Act / Assert
	document="$(spec_document 'd["run_id"] = "20260830T113000-JOB001-3f9a1c2e"')"
	restore_green "$document" || status=$?
	[ "$status" -eq 1 ]
	[ "$EXECUTION_SPEC_RESTORE_VIOLATION" = "mismatch=run_id" ]

	status=0
	document="$(spec_document 'd["job_id"] = "JOB002"')"
	restore_green "$document" || status=$?
	[ "$status" -eq 1 ]
	[ "$EXECUTION_SPEC_RESTORE_VIOLATION" = "mismatch=job_id" ]
}

@test "execution_spec_restore_項目の型や値が違う場合_invalidで返すこと" {
	# Arrange / Act / Assert
	local -a cases=(
		'd["run_id"] = [sys.argv[1]]|invalid=run_id'
		'd["parent_run_id"] = 1|invalid=parent_run_id'
		'd["parent_run_id"] = ""|invalid=parent_run_id'
		'd["params"] = "20260830"|invalid=params'
		'd["params"] = ["a", 1]|invalid=params'
		'd["slots"]["green"] = []|invalid=slots.green'
		'g["mode"] = "later"|invalid=mode'
		'g["host"] = 1|invalid=host'
		'g["host"] = ""|invalid=host'
		'g["user"] = ["batch"]|invalid=user'
		'g["script"] = None|invalid=script'
		'g["work_dir"] = 1|invalid=work_dir'
		'g["fixed_params"] = None|invalid=fixed_params'
		'g["fixed_params"] = [["a"]]|invalid=fixed_params'
	)
	local entry document status
	for entry in "${cases[@]}"; do
		document="$(spec_document "${entry%%|*}")"
		status=0
		restore_green "$document" || status=$?
		[ "$status" -eq 1 ] && [ "$EXECUTION_SPEC_RESTORE_VIOLATION" = "${entry##*|}" ] || {
			echo "case=[$entry] status=$status violation=$EXECUTION_SPEC_RESTORE_VIOLATION"
			return 1
		}
	done
}

@test "execution_spec_restore_parent_run_idのキーが無い場合_nullと同じに扱うこと" {
	# Arrange
	local document
	document="$(spec_document 'del d["parent_run_id"]')"

	# Act
	restore_green "$document"

	# Assert
	[ -z "$EXECUTION_SPEC_RESTORE_PARENT_RUN_ID" ]
}

@test "execution_spec_read_JSONとして解釈できない文書の場合_1を返すこと" {
	# Arrange / Act / Assert
	local -a documents=(
		''
		'[]'
		'"text"'
		'{"run_id": '
		'{"run_id": "r1",}'
		'{"run_id": "r1"} trailing'
		'{"run_id": "r1", "run_id": "r2"}'
		'{"slots": {"green": {}, "green": {}}}'
		'{"run\u005Fid": "r1"}'
		'{"params": ["a\u0000b"]}'
		'{"params": ["\ud83d"]}'
		'{"params": [01]}'
	)
	local document
	for document in "${documents[@]}"; do
		run execution_spec_read "$document"
		[ "$status" -eq 1 ] || {
			echo "document=[$document] status=$status"
			return 1
		}
	done
}

@test "execution_spec_read_入れ子の値がある文書の場合_道筋ごとに型と値を控えること" {
	# Act
	execution_spec_read '{"a": {"b": [1, "two", null, true, {"c": "d"}]}, "e": -1.5e3}'

	# Assert
	execution_spec_read_get a b
	[ "$EXECUTION_SPEC_READ_TYPE" = a ] && [ "$EXECUTION_SPEC_READ_VALUE" = 5 ]
	execution_spec_read_get a b 0
	[ "$EXECUTION_SPEC_READ_TYPE" = n ] && [ "$EXECUTION_SPEC_READ_VALUE" = 1 ]
	execution_spec_read_get a b 1
	[ "$EXECUTION_SPEC_READ_TYPE" = s ] && [ "$EXECUTION_SPEC_READ_VALUE" = two ]
	execution_spec_read_get a b 2
	[ "$EXECUTION_SPEC_READ_TYPE" = z ]
	execution_spec_read_get a b 3
	[ "$EXECUTION_SPEC_READ_TYPE" = l ]
	execution_spec_read_get a b 4 c
	[ "$EXECUTION_SPEC_READ_TYPE" = s ] && [ "$EXECUTION_SPEC_READ_VALUE" = d ]
	execution_spec_read_get e
	[ "$EXECUTION_SPEC_READ_TYPE" = n ] && [ "$EXECUTION_SPEC_READ_VALUE" = "-1.5e3" ]
	execution_spec_read_get missing
	[ -z "$EXECUTION_SPEC_READ_TYPE" ]
}

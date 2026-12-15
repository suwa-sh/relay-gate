#!/usr/bin/env bats
# UC 43850d68 × tier-facade: domain ExecutionSpec / SlotSpec(src/domain/execution_spec.sh)の単体テスト。
# 仕様: spec.md「計算ルール一覧」(JSON 組み立て: 文字列は JSON エスケープ、配列は要素順保持、jq 非依存 / 節追加: 既存節と
#       run 単位キーは文字列として保持する)「execution-spec.json スキーマ(canonical C1)」/ 分岐条件「認証情報の非保存」
#       (credential_ref は加工せずに転記する)。
# JSON の妥当性は python3 の json モジュールで確かめる(テストの道具。実装は jq / python / node を使わない)。

bats_require_minimum_version 1.5.0

setup() {
	# shellcheck source=../../src/domain/execution_spec.sh
	source "$BATS_TEST_DIRNAME/../../src/domain/execution_spec.sh"
}

# JSON 文書の値を python3 で取り出す(引数: 文書 式)。式はこのファイルに固定で書いたものだけで、外部の入力を評価しない
json_eval() {
	python3 -I -c 'import json,sys; d=json.loads(sys.argv[1]); print(json.dumps(eval(sys.argv[2]), ensure_ascii=False))' "$1" "$2"
}

@test "json_string_二重引用符とバックスラッシュと制御文字を含む場合_JSONの文字列として元の値に戻ること" {
	# Arrange
	local value=$'a"b\\c\td\ne\x01f/g'

	# Act
	execution_spec_json_string "$value"

	# Assert
	[ "$(python3 -I -c 'import json,sys; print(json.loads(sys.argv[1]) == sys.argv[2])' "$EXECUTION_SPEC_JSON" "$value")" = "True" ]
}

@test "json_string_非ASCIIの値の場合_バイト列を変えずに転記すること" {
	# Act
	execution_spec_json_string "鍵-ref"

	# Assert
	[ "$EXECUTION_SPEC_JSON" = '"鍵-ref"' ]
}

@test "slot_json_空のhostとuserとcredential_refとmap_versionの場合_JSONのnullにして固定引数の順序を保つこと" {
	# Act
	execution_spec_slot_json blue foreground "" "" /opt/s.sh /var/w 060 "" "" blue-2.9.1 2026-08-30T11:30:01Z "p2 p3" "a,b" p1

	# Assert
	local document="{$EXECUTION_SPEC_SLOT_JSON}"
	[ "$(json_eval "$document" 'd["blue"]["host"]')" = "null" ]
	[ "$(json_eval "$document" 'd["blue"]["user"]')" = "null" ]
	[ "$(json_eval "$document" 'd["blue"]["credential_ref"]')" = "null" ]
	[ "$(json_eval "$document" 'd["blue"]["map_version"]')" = "null" ]
	[ "$(json_eval "$document" 'd["blue"]["hang_detect_limit_minutes"]')" = "60" ]
	[ "$(json_eval "$document" 'd["blue"]["fixed_params"]')" = '["p2 p3", "a,b", "p1"]' ]
	[ "$(json_eval "$document" 'list(d["blue"].keys())')" = '["mode", "host", "user", "script", "work_dir", "fixed_params", "hang_detect_limit_minutes", "credential_ref", "map_version", "impl_version", "finalized_at"]' ]
}

@test "slot_json_hang_detect_limit_minutesが0の場合_数値の0にすること" {
	# Act
	execution_spec_slot_json green background h u /s /w 0 ref v g 2026-08-30T11:30:00Z

	# Assert
	[ "$(json_eval "{$EXECUTION_SPEC_SLOT_JSON}" 'd["green"]["hang_detect_limit_minutes"]')" = "0" ]
}

@test "new_document_run単位キーと空のslotsで作り_parent_run_idをnullにすること" {
	# Act
	execution_spec_new_document 20260830T113000-JOB001-3f9a1c2e JOB001 background 20260830 "x y"

	# Assert
	[ "$(json_eval "$EXECUTION_SPEC_DOCUMENT" '[d["schema_version"], d["run_id"], d["parent_run_id"], d["job_id"], d["params"], d["rapid_crosscheck_mode"], d["slots"]]')" = '["1", "20260830T113000-JOB001-3f9a1c2e", null, "JOB001", ["20260830", "x y"], "background", {}]' ]
}

@test "append_slot_空白の入れ方が違う既存の文書の場合_既存の部分を変えずにslotsの末尾へ節を足すこと" {
	# Arrange(他の書き手の整形。1 行に詰めた文書)
	local document='{"schema_version":"1","run_id":"R1","parent_run_id":null,"job_id":"JOB001","params":[],"rapid_crosscheck_mode":"off","slots":{"blue":{"mode":"foreground","x":{"green":1}}}}'
	execution_spec_slot_json green background h u /s /w 60 ref v g t

	# Act
	execution_spec_scan "$document" R1
	execution_spec_append_slot "$document" "$EXECUTION_SPEC_SLOT_JSON"

	# Assert
	local kept="${document:0:${#document}-2}"
	[ "${EXECUTION_SPEC_DOCUMENT:0:${#kept}}" = "$kept" ]
	[ "$(json_eval "$EXECUTION_SPEC_DOCUMENT" 'list(d["slots"].keys())')" = '["blue", "green"]' ]
	[ "$(json_eval "$EXECUTION_SPEC_DOCUMENT" 'd["slots"]["blue"]')" = '{"mode": "foreground", "x": {"green": 1}}' ]
}

@test "scan_slotsの下の入れ子にroleの名前がある場合_slotsの直下の節だけを数えること" {
	# Arrange
	local document='{"run_id": "R1", "other": {"slots": {"green": 1}}, "slots": {"blue": {"a": [1, {"green": 2}]}}}'

	# Act
	execution_spec_scan "$document" R1

	# Assert
	execution_spec_has_slot blue
	run ! execution_spec_has_slot green
}

@test "scan_解析できない文書の場合_1を返すこと" {
	# 閉じ括弧の不足 / slots が無い / slots がオブジェクトでない / run_id が違う / 末尾に余計な文字 / 文字列の中の生の改行
	run ! execution_spec_scan '{"run_id": "R1", "slots": {}' R1
	run ! execution_spec_scan '{"run_id": "R1"}' R1
	run ! execution_spec_scan '{"run_id": "R1", "slots": []}' R1
	run ! execution_spec_scan '{"run_id": "R2", "slots": {}}' R1
	run ! execution_spec_scan '{"run_id": "R1", "slots": {}} x' R1
	run ! execution_spec_scan $'{"run_id": "R1\n", "slots": {}}' R1
	run ! execution_spec_scan '' R1
}

@test "scan_run_idが文字列でない場合_子要素の文字列が期待値と一致しても1を返すこと" {
	# 配列 / オブジェクト / 数値
	run ! execution_spec_scan '{"run_id": ["R1"], "slots": {}}' R1
	run ! execution_spec_scan '{"run_id": {"value": "R1"}, "slots": {}}' R1
	run ! execution_spec_scan '{"run_id": [["R1"]], "slots": {}}' R1
	run ! execution_spec_scan '{"run_id": 1, "slots": {}}' 1
}

@test "scan_slotsの直下のキーかrun_idがエスケープを含む場合_デコードせず1を返すこと" {
	run ! execution_spec_scan '{"run_id": "R1", "slots": {"gr\u0065en": {}}}' R1
	run ! execution_spec_scan '{"run_id": "\u00521", "slots": {}}' R1
	run ! execution_spec_scan '{"run_id": "R1", "slots": {"blue\"x": {}}}' R1
}

@test "scan_トップレベルのキーがエスケープを含む場合_別の表記のslotsを同じキーとみなさず1を返すこと" {
	run ! execution_spec_scan '{"run_id": "R1", "slots": {}, "sl\u006fts": {"green": {}}}' R1
	run ! execution_spec_scan '{"run_\u0069d": "R0", "run_id": "R1", "slots": {}}' R1
}

@test "scan_slotsの節の中の値やキーがエスケープを含む場合_節を足せる文書として0を返すこと" {
	# Act
	execution_spec_scan '{"run_id": "R1", "params": ["a\"b"], "slots": {"blue": {"work_dir": "C:\\w", "x\u0041": 1}}}' R1

	# Assert
	execution_spec_has_slot blue
}

@test "scan_自分で組み立てた文書がDELを含む場合_読み戻して節を足せる文書として0を返すこと" {
	# Arrange(DEL は JSON でエスケープ不要。生成はそのまま書くので、走査も受け付ける必要がある)
	local document
	execution_spec_new_document R1 JOB001 off $'abc\x7fdef'
	document="$EXECUTION_SPEC_DOCUMENT"

	# Act
	execution_spec_scan "$document" R1

	# Assert
	run ! execution_spec_has_slot green
	[ "$(json_eval "$document" "d['params'] == ['abc\\x7fdef']")" = "true" ]
}

@test "scan_文字列の中に生の制御文字U+0001からU+001Fがある場合_1を返すこと" {
	run ! execution_spec_scan $'{"run_id": "R1", "params": ["a\x01b"], "slots": {}}' R1
	run ! execution_spec_scan $'{"run_id": "R1", "params": ["a\x1fb"], "slots": {}}' R1
	run ! execution_spec_scan $'{"run_id": "R1", "params": ["a\tb"], "slots": {}}' R1
}

@test "is_rapid_crosscheck_mode_列挙の3値だけを受け付けること" {
	execution_spec_is_rapid_crosscheck_mode foreground
	execution_spec_is_rapid_crosscheck_mode background
	execution_spec_is_rapid_crosscheck_mode off
	run ! execution_spec_is_rapid_crosscheck_mode ""
	run ! execution_spec_is_rapid_crosscheck_mode Off
	run ! execution_spec_is_rapid_crosscheck_mode maybe
}

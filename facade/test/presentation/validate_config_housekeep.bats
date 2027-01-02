#!/usr/bin/env bats
# UC 24161a85 × tier-facade: presentation 層 validate-config.sh --housekeep の単体テスト(tier BDD に無い境目)。
# 仕様: tier-facade.md「コマンド契約 / 出力契約 / 検証規則(domain retention_days_rule)」
bats_require_minimum_version 1.5.0

setup() {
	SCRIPT="$BATS_TEST_DIRNAME/../../bin/validate-config.sh"
	ENV_FILE="$BATS_TEST_TMPDIR/housekeep.env"
}

@test "validate-config_sh_--housekeepで値に制御文字がある場合_可視表記で出すこと" {
	printf 'HOUSEKEEP_RETENTION_DAYS=3\0330\n' >"$ENV_FILE"

	run --separate-stderr "$SCRIPT" --housekeep "$ENV_FILE"

	[ "$status" -eq 2 ]
	[ "${stderr_lines[0]}" = "error: invalid value key=HOUSEKEEP_RETENTION_DAYS value=3\\u001b0 path: $ENV_FILE" ]
}

@test "validate-config_sh_--housekeepでCRがある場合_値を使わずerror行の数を違反数にすること" {
	printf 'HOUSEKEEP_RETENTION_DAYS=30\r\nHOUSEKEEP_DB_CONN_REF=x\r\n' >"$ENV_FILE"

	run --separate-stderr "$SCRIPT" --housekeep "$ENV_FILE"

	[ "$status" -eq 2 ]
	[ "${lines[2]}" = "retention_days=-" ]
	[ "${lines[4]}" = "violations=2" ]
	[ "$(grep -c '^hint:' <<<"$stderr")" -eq 1 ]
}

@test "validate-config_sh_--housekeepで未知のキーだけがある場合_warnを出して終了コード0であること" {
	printf 'RETENTION=30\n' >"$ENV_FILE"

	run --separate-stderr "$SCRIPT" --housekeep "$ENV_FILE"

	[ "$status" -eq 0 ]
	[ "${lines[2]}" = "retention_days=90" ]
	[ "$stderr" = "warn: unknown key key=RETENTION path: $ENV_FILE" ]
}

@test "validate-config_sh_--housekeepで入力を複製できない場合_終了コード6でstdoutを出さないこと" {
	printf 'HOUSEKEEP_RETENTION_DAYS=30\n' >"$ENV_FILE"

	TMPDIR="$BATS_TEST_TMPDIR/missing" run --separate-stderr "$SCRIPT" --housekeep "$ENV_FILE"

	[ "$status" -eq 6 ]
	[ -z "$output" ]
	[ "${stderr_lines[0]}" = "error: config snapshot failed path: $ENV_FILE" ]
}

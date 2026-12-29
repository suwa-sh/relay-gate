#!/usr/bin/env bats
# bin/relay-gate.sh(業務ジョブの入口)の単体テスト。出典: cli-command-contract.yaml commands の relay-gate.sh / config_files の relay-gate.env。
# facade.sh は RELAY_GATE_HOME に置く記録用のスタブ(本物とつないだ動きは UC BDD で確かめる)。

bats_require_minimum_version 1.5.0

setup() {
	export LAUNCHER_DIR="$BATS_TEST_TMPDIR/launcher" RELAY_GATE_HOME="$BATS_TEST_TMPDIR/home"
	export RELAY_GATE_CONFIG_DIR="$BATS_TEST_TMPDIR/config" RELAY_GATE_ARTIFACT_ROOT="$BATS_TEST_TMPDIR/artifacts" RELAY_GATE_LOG_DIR="$BATS_TEST_TMPDIR/logs"
	export CALLS="$BATS_TEST_TMPDIR/calls"
	mkdir -p "$LAUNCHER_DIR" "$RELAY_GATE_HOME" "$RELAY_GATE_CONFIG_DIR" "$CALLS"
	cp "$BATS_TEST_DIRNAME/../../bin/relay-gate.sh" "$LAUNCHER_DIR/"
	printf 'LAUNCH_WITH=host\nVERIFICATION=on\n' >"$LAUNCHER_DIR/relay-gate.env"
}

# facade.sh のスタブ。--only foreground で起動されると body を行う(run_id は $2、JOB_ID は $5)
write_facade() {
	cat >"$RELAY_GATE_HOME/facade.sh" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >"\$CALLS/\$4.args"
printf '%s\n' "\${RELAY_GATE_LAUNCHER:-}|\${RELAY_GATE_VERIFICATION:-}|\$RELAY_GATE_CONFIG_DIR" >"\$CALLS/\$4.env"
[ "\$4" = foreground ] || exit 0
blue="\$RELAY_GATE_ARTIFACT_ROOT/facade/\$2/blue"
$1
EOF
	chmod +x "$RELAY_GATE_HOME/facade.sh"
}

STARTED='mkdir -p "$blue"; echo x >"$blue/started-at.txt"'

wait_file() {
	local i
	for ((i = 0; i < 100; i++)); do
		[ -s "$1" ] && return 0
		sleep 0.1
	done
	return 1
}

@test "relay_gate_通常の場合_同じrun_idで本番と検証を別々に起動し本番の出力と終了コードを返すこと" {
	# Arrange
	write_facade "$STARTED; echo out; echo err >&2; exit 7"
	# Act
	run --separate-stderr "$LAUNCHER_DIR/relay-gate.sh" JOB001 --a "b c"
	# Assert
	[ "$status" -eq 7 ]
	[ "$output" = out ]
	[ "$stderr" = err ]
	local run_id
	run_id="$(ls "$RELAY_GATE_ARTIFACT_ROOT/facade")"
	[[ "$run_id" =~ ^[0-9]{8}T[0-9]{6}-JOB001-[0-9a-f]{8}$ ]]
	[ "$(cat "$CALLS/foreground.args")" = "--run-id $run_id --only foreground JOB001 --a b c" ]
	wait_file "$CALLS/background.env"
	[ "$(cat "$CALLS/background.args")" = "--run-id $run_id --only background JOB001 --a b c" ]
	[ "$(cat "$CALLS/foreground.env")" = "1|separate|$RELAY_GATE_CONFIG_DIR" ]
	[ -s "$RELAY_GATE_ARTIFACT_ROOT/facade/$run_id/received.txt" ]
}

@test "relay_gate_VERIFICATIONがoffの場合_検証を起動しないこと" {
	# Arrange
	write_facade "$STARTED; exit 0"
	printf 'LAUNCH_WITH=host\nVERIFICATION=off\n' >"$LAUNCHER_DIR/relay-gate.env"
	# Act
	run "$LAUNCHER_DIR/relay-gate.sh" JOB001
	sleep 0.5
	# Assert
	[ "$status" -eq 0 ]
	[ ! -e "$CALLS/background.args" ]
	[ "$(cat "$CALLS/foreground.env")" = "1||$RELAY_GATE_CONFIG_DIR" ]
}

@test "relay_gate_何も起動せずに終わった場合_空のrunディレクトリを残さないこと" {
	# Arrange
	write_facade 'echo "error: bad config" >&2; exit 2'
	# Act
	run "$LAUNCHER_DIR/relay-gate.sh" JOB001
	# Assert
	[ "$status" -eq 2 ]
	[ "$output" = "error: bad config" ]
	[ -z "$(ls "$RELAY_GATE_ARTIFACT_ROOT/facade")" ]
}

@test "relay_gate_facadeが強制終了され実装の終了コードの記録がある場合_その値と保存先の1行を返すこと" {
	# Arrange
	write_facade "$STARTED; echo blue >\"\$blue/../running.lock\"; echo 4 >\"\$blue/impl-exitcode.txt\"; kill -KILL \$\$"
	# Act
	run --separate-stderr "$LAUNCHER_DIR/relay-gate.sh" JOB001
	# Assert
	[ "$status" -eq 4 ]
	[[ "$stderr" == "error: relay interrupted; output is kept run_id="*" path: $RELAY_GATE_ARTIFACT_ROOT/facade/"*"/blue" ]]
}

@test "relay_gate_facadeが強制終了され何も記録が無い場合_errorの状態行を出して6で終わること" {
	# Arrange
	write_facade "$STARTED; echo blue >\"\$blue/../running.lock\"; kill -KILL \$\$"
	# Act
	run --separate-stderr "$LAUNCHER_DIR/relay-gate.sh" JOB001
	# Assert
	[ "$status" -eq 6 ]
	[[ "${stderr##*$'\n'}" == "relay-gate: status=error rerun=check run_id="* ]]
}

@test "relay_gate_止めた実装の終了コードとaborted_txtがある場合_実装の終了コードを使わず中断として返すこと" {
	# Arrange
	write_facade "$STARTED; echo blue >\"\$blue/../running.lock\"; echo 143 >\"\$blue/impl-exitcode.txt\"; echo x >\"\$blue/aborted.txt\"; kill -KILL \$\$"
	# Act
	run --separate-stderr "$LAUNCHER_DIR/relay-gate.sh" JOB001
	# Assert
	[ "$status" -eq 6 ]
	[[ "${stderr##*$'\n'}" == "relay-gate: status=aborted rerun=yes run_id="* ]]
}

@test "relay_gate_業務処理自身が137を返した場合_そのまま返して行を足さないこと" {
	# Arrange
	write_facade "$STARTED; echo blue >\"\$blue/../running.lock\"; echo 137 >\"\$blue/exitcode.txt\"; exit 137"
	# Act
	run "$LAUNCHER_DIR/relay-gate.sh" JOB001
	# Assert
	[ "$status" -eq 137 ]
	[ -z "$output" ]
}

@test "relay_gate_成果物の置き場を作れない場合_本番を起動すること" {
	# Arrange
	write_facade 'echo done; exit 5'
	: >"$BATS_TEST_TMPDIR/file"
	export RELAY_GATE_ARTIFACT_ROOT="$BATS_TEST_TMPDIR/file/artifacts"
	# Act
	run "$LAUNCHER_DIR/relay-gate.sh" JOB001
	# Assert
	[ "$status" -eq 5 ]
	[ "$output" = done ]
}

@test "relay_gate_LAUNCH_WITHがpodmanの場合_未実装として6で終わり何も起動しないこと" {
	# Arrange
	write_facade 'exit 0'
	printf 'LAUNCH_WITH=podman\n' >"$LAUNCHER_DIR/relay-gate.env"
	# Act
	run "$LAUNCHER_DIR/relay-gate.sh" JOB001
	# Assert
	[ "$status" -eq 6 ]
	[ "$output" = "error: container launch is not implemented launch_with=podman" ]
	[ ! -e "$CALLS/foreground.args" ]
}

@test "relay_gate_relay_gate_envに置き場がある場合_環境変数より優先して渡すこと" {
	# Arrange
	write_facade "$STARTED; exit 0"
	printf 'LAUNCH_WITH=host\nRELAY_GATE_CONFIG_DIR="%s"\n' "$BATS_TEST_TMPDIR/other config" >"$LAUNCHER_DIR/relay-gate.env"
	# Act
	run "$LAUNCHER_DIR/relay-gate.sh" JOB001
	# Assert
	[ "$status" -eq 0 ]
	[ "$(cat "$CALLS/foreground.env")" = "1|separate|$BATS_TEST_TMPDIR/other config" ]
}

# 引数: 期待する 1 行目(後ろの一致は見ない)
assert_env_rejected() {
	write_facade 'exit 0'
	run "$LAUNCHER_DIR/relay-gate.sh" JOB001
	[ "$status" -eq 2 ]
	[[ "${lines[0]}" == "$1"* ]] || {
		echo "actual: ${lines[0]}"
		return 1
	}
	[ ! -e "$CALLS/foreground.args" ]
}

@test "relay_gate_relay_gate_envが無い場合_終了コード2で何も起動しないこと" {
	rm "$LAUNCHER_DIR/relay-gate.env"
	assert_env_rejected "error: config file not found path: $LAUNCHER_DIR/relay-gate.env"
}

@test "relay_gate_LAUNCH_WITHの値が不正な場合_終了コード2で何も起動しないこと" {
	printf 'LAUNCH_WITH=lxc\n' >"$LAUNCHER_DIR/relay-gate.env"
	assert_env_rejected "error: invalid value key=LAUNCH_WITH value=lxc"
}

@test "relay_gate_relay_gate_envの行末がCRLFの場合_終了コード2で行番号を出すこと" {
	printf 'LAUNCH_WITH=host\r\n' >"$LAUNCHER_DIR/relay-gate.env"
	assert_env_rejected "error: carriage return is not allowed line=1 path: "
}

@test "relay_gate_relay_gate_envに同じキーが2行ある場合_終了コード2で行番号を出すこと" {
	printf 'LAUNCH_WITH=host\nLAUNCH_WITH=host\n' >"$LAUNCHER_DIR/relay-gate.env"
	assert_env_rejected "error: duplicate key key=LAUNCH_WITH lines=1,2 path: "
}

@test "relay_gate_relay_gate_envに等号の無い行がある場合_終了コード2で行番号を出すこと" {
	printf '# comment\nLAUNCH_WITH\n' >"$LAUNCHER_DIR/relay-gate.env"
	assert_env_rejected "error: invalid line line=2 path: "
}

@test "relay_gate_relay_gate_envの値にコマンド置換がある場合_実行しないこと" {
	printf 'LAUNCH_WITH=$(touch %s)\n' "$BATS_TEST_TMPDIR/pwned" >"$LAUNCHER_DIR/relay-gate.env"
	assert_env_rejected "error: invalid value key=LAUNCH_WITH"
	[ ! -e "$BATS_TEST_TMPDIR/pwned" ]
}

@test "relay_gate_relay_gate_envに未知のキーがある場合_warnを出して本番を動かすこと" {
	# Arrange
	write_facade "$STARTED; exit 0"
	printf 'LAUNCH_WITH=host\nFOO=1\n' >"$LAUNCHER_DIR/relay-gate.env"
	# Act
	run "$LAUNCHER_DIR/relay-gate.sh" JOB001
	# Assert
	[ "$status" -eq 0 ]
	[ "$output" = "warn: unknown key key=FOO path: $LAUNCHER_DIR/relay-gate.env" ]
}

@test "relay_gate_引数が無い場合_JOB_ID_requiredで終了コード2であること" {
	run "$LAUNCHER_DIR/relay-gate.sh"
	[ "$status" -eq 2 ]
	[ "$output" = "error: JOB_ID required" ]
}

@test "relay_gate_JOB_IDにスラッシュを含む場合_置き場にディレクトリを作らずfacadeの検査に任せること" {
	# Arrange
	cat >"$RELAY_GATE_HOME/facade.sh" <<'EOF'
#!/usr/bin/env bash
echo "$*"
exit 2
EOF
	chmod +x "$RELAY_GATE_HOME/facade.sh"
	# Act
	run "$LAUNCHER_DIR/relay-gate.sh" ../x
	# Assert
	[ "$status" -eq 2 ]
	[ "$output" = "--only foreground ../x" ]
	[ ! -e "$RELAY_GATE_ARTIFACT_ROOT" ]
}

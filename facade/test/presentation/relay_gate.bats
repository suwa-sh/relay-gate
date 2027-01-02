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

assert_killed_facade_incomplete() {
	write_facade "$STARTED"'; echo blue >"$blue/../running.lock"; '"$1"'; kill -KILL $$'
	run --separate-stderr "$LAUNCHER_DIR/relay-gate.sh" JOB001
	[ "$status" -eq 6 ]
	[ -z "$output" ]
	local run_id
	run_id="$(ls "$RELAY_GATE_ARTIFACT_ROOT/facade")"
	[ "$stderr" = "error: foreground runner result incomplete run_id=$run_id role=blue
artifact_dir: $RELAY_GATE_ARTIFACT_ROOT/facade/$run_id/blue" ]
}

@test "relay_gate_facade強制終了後にexitcodeが2行の場合_implの記録があっても完備違反を返すこと" {
	assert_killed_facade_incomplete 'printf "0\n1\n" >"$blue/exitcode.txt"; echo 0 >"$blue/impl-exitcode.txt"; touch "$blue/stdout.log" "$blue/stderr.log"'
}

@test "relay_gate_facade強制終了後にimpl_exitcodeが2行の場合_結果不明として6を返すこと" {
	write_facade "$STARTED"'; echo blue >"$blue/../running.lock"; printf "0\n9\n" >"$blue/impl-exitcode.txt"; kill -KILL $$'
	run --separate-stderr "$LAUNCHER_DIR/relay-gate.sh" JOB001
	[ "$status" -eq 6 ]
	[[ "${stderr##*$'\n'}" == "relay-gate: status=error rerun=check run_id="* ]]
}

@test "relay_gate_facade強制終了後にログが欠落した場合_完備違反を返すこと" {
	assert_killed_facade_incomplete 'echo 0 >"$blue/exitcode.txt"; touch "$blue/stdout.log"'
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
	write_facade "$STARTED; echo blue >\"\$blue/../running.lock\"; echo 137 >\"\$blue/exitcode.txt\"; touch \"\$blue/stdout.log\" \"\$blue/stderr.log\"; exit 137"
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

# podman のスタブ。渡された引数を 1 行ずつ残し、run では本番の番なら body を行う(run_id は $run)
write_podman() {
	mkdir -p "$BATS_TEST_TMPDIR/bin"
	cat >"$BATS_TEST_TMPDIR/bin/podman" <<EOF
#!/usr/bin/env bash
mode=foreground
case " \$* " in *" --only background "*) mode=background ;; esac
printf '%s\n' "\$@" >"\$CALLS/podman.\$mode.tmp" && mv "\$CALLS/podman.\$mode.tmp" "\$CALLS/podman.\$mode"
[ "\$mode" = foreground ] || exit 0
name="\$3"
blue="\$RELAY_GATE_ARTIFACT_ROOT/facade/\${name#relay-gate-}/blue"
$1
EOF
	chmod +x "$BATS_TEST_TMPDIR/bin/podman"
	PATH="$BATS_TEST_TMPDIR/bin:$PATH"
}

write_container_env() {
	printf '%s\n' LAUNCH_WITH=podman RELAY_GATE_IMAGE=rg:1 JOB_IMAGE=job:1 "$@" >"$LAUNCHER_DIR/relay-gate.env"
}

@test "relay_gate_LAUNCH_WITHがpodmanの場合_番人を最初のプロセスにした2つのコンテナを起動し本番の結果を返すこと" {
	# Arrange
	write_podman "$STARTED; echo out; echo err >&2; exit 7"
	printf '# 業務データ\n\n--volume=/srv/a b:/data\n--env=X=$HOME' >"$LAUNCHER_DIR/args"
	write_container_env "CONTAINER_ARGS_FILE=$LAUNCHER_DIR/args"
	printf 'STOP_TIMEOUT_SEC=5\n' >"$RELAY_GATE_CONFIG_DIR/job-runtime.env"
	# Act
	run --separate-stderr "$LAUNCHER_DIR/relay-gate.sh" JOB001 "b c"
	# Assert
	[ "$status" -eq 7 ]
	[ "$output" = out ]
	[ "$stderr" = err ]
	local run_id
	run_id="$(ls "$RELAY_GATE_ARTIFACT_ROOT/facade")"
	diff - "$CALLS/podman.foreground" <<EOF
run
--name
relay-gate-$run_id
--rm
--pull=never
--stop-timeout=65
--mount=type=bind,source=$RELAY_GATE_CONFIG_DIR,destination=$RELAY_GATE_CONFIG_DIR,readonly
--mount=type=bind,source=$RELAY_GATE_ARTIFACT_ROOT,destination=$RELAY_GATE_ARTIFACT_ROOT
--mount=type=bind,source=$RELAY_GATE_LOG_DIR,destination=$RELAY_GATE_LOG_DIR
--mount=type=image,source=rg:1,destination=/opt/relay-gate
--env=RELAY_GATE_CONFIG_DIR=$RELAY_GATE_CONFIG_DIR
--env=RELAY_GATE_ARTIFACT_ROOT=$RELAY_GATE_ARTIFACT_ROOT
--env=RELAY_GATE_LOG_DIR=$RELAY_GATE_LOG_DIR
--env=RELAY_GATE_LAUNCHER=1
--env=RELAY_GATE_VERIFICATION=separate
--volume=/srv/a b:/data
--env=X=\$HOME
--entrypoint=/opt/relay-gate/facade/bin/entrypoint.sh
job:1
--run-id
$run_id
--only
foreground
JOB001
b c
EOF
	wait_file "$CALLS/podman.background"
	[ "$(sed -n 2,4p "$CALLS/podman.background" | tr '\n' ' ')" = "--detach --name relay-gate-$run_id-verification " ]
	! grep -q RELAY_GATE_VERIFICATION "$CALLS/podman.background"
}

@test "relay_gate_slotごとのイメージがある場合_本番と検証のslotのイメージを使うこと" {
	# Arrange
	write_podman "$STARTED"
	write_container_env JOB_IMAGE_BLUE=blue:2 JOB_IMAGE_GREEN=green:3
	printf 'BLUE_MODE=background\nGREEN_MODE = "foreground"\n' >"$RELAY_GATE_CONFIG_DIR/feature-flag.env"
	# Act
	run "$LAUNCHER_DIR/relay-gate.sh" JOB001
	# Assert
	[ "$status" -eq 0 ]
	grep -qx green:3 "$CALLS/podman.foreground"
	wait_file "$CALLS/podman.background"
	grep -qx blue:2 "$CALLS/podman.background"
}

@test "relay_gate_RELAY_GATE_IMAGEがnoneの場合_イメージを重ねないこと" {
	# Arrange
	write_podman "$STARTED"
	write_container_env
	sed -i 's/^RELAY_GATE_IMAGE=.*/RELAY_GATE_IMAGE=none/' "$LAUNCHER_DIR/relay-gate.env"
	# Act
	run "$LAUNCHER_DIR/relay-gate.sh" JOB001
	# Assert
	[ "$status" -eq 0 ]
	! grep -q type=image "$CALLS/podman.foreground"
}

@test "relay_gate_コンテナで停止に時間がかかる場合_操作コマンドへのTERMは1回だけにしコンテナへ送り直すこと" {
	# Arrange: 操作コマンドの代わり。Docker と同じく、TERM を 3 回受けると自分だけ 1 で終わる。止まるまでに 5 秒かかる
	write_podman '[ "$1" = run ] || { printf "%s\n" "$*" >>"$CALLS/podman.other"; exit 0; }
'"$STARTED"'
count=0
trap '\''count=$((count + 1)); [ "$count" -lt 3 ] || exit 1'\'' TERM
while [ "$count" -eq 0 ]; do sleep 0.1; done
for ((i = 0; i < 50; i++)); do sleep 0.1; done
echo x >"$blue/aborted.txt"
exit 6'
	write_container_env
	# Act
	"$LAUNCHER_DIR/relay-gate.sh" JOB001 2>/dev/null &
	local launcher=$! status=0 i
	for ((i = 0; i < 100; i++)); do
		compgen -G "$RELAY_GATE_ARTIFACT_ROOT/facade/*/blue/started-at.txt" >/dev/null && break
		sleep 0.1
	done
	kill -TERM "$launcher"
	wait "$launcher" || status=$?
	# Assert
	[ "$status" -eq 6 ]
	grep -qx "kill --signal=TERM relay-gate-$(ls "$RELAY_GATE_ARTIFACT_ROOT/facade")" "$CALLS/podman.other"
}

@test "relay_gate_コンテナを作れない場合_状態行を出して6で終わりrunディレクトリを残さないこと" {
	# Arrange
	write_podman '[ "$1" = run ] || exit 0; echo "Error: no such image" >&2; exit 125'
	write_container_env
	# Act
	run --separate-stderr "$LAUNCHER_DIR/relay-gate.sh" JOB001
	# Assert
	[ "$status" -eq 6 ]
	[ "${#stderr_lines[@]}" -eq 2 ]
	[ "${stderr_lines[0]}" = "Error: no such image" ]
	[[ "${stderr_lines[1]}" == "relay-gate: status=error rerun=check run_id="* ]]
	[ -z "$(ls "$RELAY_GATE_ARTIFACT_ROOT/facade")" ]
}

@test "relay_gate_コンテナの設定に不備がある場合_終了コード2で何も起動しないこと" {
	# Arrange
	write_podman 'exit 0'
	local case expected
	while IFS='|' read -r case expected; do
		write_container_env "$case"
		if [ "$case" = missing ]; then
			printf 'LAUNCH_WITH=podman\nRELAY_GATE_IMAGE=rg:1\n' >"$LAUNCHER_DIR/relay-gate.env"
		fi
		# Act
		run "$LAUNCHER_DIR/relay-gate.sh" JOB001
		# Assert
		[ "$status" -eq 2 ]
		[ "$output" = "$expected" ]
	done <<EOF
missing|error: missing key key=JOB_IMAGE path: $LAUNCHER_DIR/relay-gate.env
CONTAINER_ARGS_FILE=/nope|error: config file not found path: /nope
CONTAINER_ARGS_FILE=$CALLS|error: config file is not readable path: $CALLS
RELAY_GATE_CONFIG_DIR=/nope|error: config file not found path: /nope/feature-flag.env
EOF
	write_container_env
	run "$LAUNCHER_DIR/relay-gate.sh" ../x
	[ "$status" -eq 2 ]
	[ "$output" = "error: invalid value key=JOB_ID value=../x" ]
	[ ! -e "$CALLS/podman.foreground" ]
}

@test "relay_gate_relay_gate_envに不正なUTF8の行がある場合_終了コード2で行番号を出すこと" {
	# Arrange
	printf '# 日本語\nLAUNCH_WITH=host\nX=\xff\nY=\xed\xa0\x80\n' >"$LAUNCHER_DIR/relay-gate.env"
	# Act
	run "$LAUNCHER_DIR/relay-gate.sh" JOB001
	# Assert
	[ "$status" -eq 2 ]
	[ "$output" = "error: encoding is not utf-8 line=3 path: $LAUNCHER_DIR/relay-gate.env
error: encoding is not utf-8 line=4 path: $LAUNCHER_DIR/relay-gate.env" ]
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

@test "relay_gate_単独配布用の終了コード読み取りがfilesystem_adapterと一致すること" {
	local function_body='/^filesystem_adapter_read_single_exit_code[(][)] [{]$/,/^}$/p'
	diff <(sed -n "$function_body" "$LAUNCHER_DIR/relay-gate.sh") \
		<(sed -n "$function_body" "$BATS_TEST_DIRNAME/../../src/gateway/filesystem_adapter.sh")
}

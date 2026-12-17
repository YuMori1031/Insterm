#!/bin/bash
set -euo pipefail

if [[ $# -lt 1 ]]; then
    echo "Usage: $0 <iOS Simulator UDID> [--all | --terminal-ui | --terminal-sftp | --legacy | --sftp | --telnet | --telnet-login | --telnet-quick-login] [xcodebuild options]" >&2
    exit 2
fi

script_path="$(cd "$(dirname "$0")" && pwd)/$(basename "$0")"
simulator_id=$1
shift
required_test='InstermTests/testRSAAuthenticationAndHostKeyVerification()'
test_description='RSA integration test'
selection=(-only-testing:InstermTests/InstermTests/testRSAAuthenticationAndHostKeyVerification)
run_all=false
terminal_ui=false
terminal_sftp=false
legacy=false
sftp=false
execution_allowance=60
case ${1:-} in
    --all)
        shift
        run_all=true
        execution_allowance=180
        test_description="General regression tests"
        # 第1段階では通常のアプリ操作と現行SSHを検証する。旧式SSH・対話UIは別のフィクスチャで後から実行する。
        selection=(-only-testing:InstermTests -only-testing:InstermUITests
            -skip-testing:InstermTests/InstermTests/testSFTPListsAndTransfersFiles
            -skip-testing:InstermUITests/InstermUITests/testQuickConnectOpensSFTPFiles
            -skip-testing:InstermUITests/InstermUITests/testTelnetQuickConnectWithLocalServer
            -skip-testing:InstermUITests/InstermUITests/testSavedTelnetHostLogsInWithOneTap
            -skip-testing:InstermUITests/InstermUITests/testTelnetQuickConnectLogsInWithCredentials
            -skip-testing:InstermUITests/InstermUITests/testTerminalOpensSFTPAndReturnsToSameShell
            -skip-testing:InstermUITests/InstermUITests/testIPadOpensLogListWhileRecording
            -skip-testing:InstermUITests/InstermUITests/testNativeTerminalInteractsWithLocalSSH)
        ;;
    # 旧方式のみのサーバーを起動し、現行方式での拒否と自動再試行後の認証を同じフィクスチャで確認する。
    --sftp)
        shift
        sftp=true
        required_test='InstermTests/testSFTPListsAndTransfersFiles()'
        test_description='SFTP integration test'
        selection=(-only-testing:InstermTests/InstermTests/testSFTPListsAndTransfersFiles)
        execution_allowance=180
        export TEST_RUNNER_INSTERM_SFTP_TEST=1
        ;;
    --terminal-sftp)
        shift
        terminal_ui=true
        terminal_sftp=true
        execution_allowance=180
        required_test='InstermUITests/testTerminalOpensSFTPAndReturnsToSameShell()'
        test_description='Terminal SFTP UI test'
        selection=(-only-testing:InstermUITests/InstermUITests/testTerminalOpensSFTPAndReturnsToSameShell)
        export TEST_RUNNER_INSTERM_TERMINAL_SFTP_TEST=1
        ;;
    --legacy)
        shift
        legacy=true
        export TEST_RUNNER_INSTERM_SSH_TEST_LEGACY=1
        ;;
    # 実際のアプリからPTYを開いて操作するため、通常のライブラリ接続テストとは別に実行する。
    --terminal-ui)
        shift
        terminal_ui=true
        execution_allowance=180
        required_test='InstermUITests/testNativeTerminalInteractsWithLocalSSH()'
        test_description='Native terminal UI test'
        selection=(-only-testing:InstermUITests/InstermUITests/testNativeTerminalInteractsWithLocalSSH)
        export TEST_RUNNER_INSTERM_NATIVE_TERMINAL_UI_TEST=1
        ;;
esac
telnet_mode=
case ${1:-} in
    --telnet|--telnet-login|--telnet-quick-login)
        telnet_mode=$1
        shift
        ;;
esac

cd "$(dirname "$0")/.."

# 呼び出し側が保存先を指定した場合は、同じ結果バンドルを検証する。
result_bundle=
xcode_options=()
next_is_result_path=false
for option in "$@"; do
    if "$next_is_result_path"; then
        result_bundle=$option
        next_is_result_path=false
    elif [[ $option == -resultBundlePath ]]; then
        next_is_result_path=true
    else
        xcode_options+=("$option")
    fi
done
if "$next_is_result_path"; then
    echo "-resultBundlePath requires a path." >&2
    exit 2
fi
if [[ -z $result_bundle ]]; then
    result_dir=$(mktemp -d "${TMPDIR:-/tmp}/insterm-test-results.XXXXXX")
    result_bundle="$result_dir/InstermTests.xcresult"
fi

# 全段階で同じビルドを使う。接続用の環境変数はビルド後、各テストの実行時だけ設定する。
has_derived_data=false
for option in ${xcode_options[@]+"${xcode_options[@]}"}; do
    if [[ $option == -derivedDataPath ]]; then has_derived_data=true; fi
done
if ! "$has_derived_data"; then
    xcode_options+=(-derivedDataPath "${result_bundle%.xcresult}-build")
fi
xcode_run() {
    xcodebuild -project Insterm.xcodeproj -scheme Insterm \
        -destination "platform=iOS Simulator,id=$simulator_id" "${xcode_options[@]}" "$@"
}
if [[ ${INSTERM_REGRESSION_REUSE_BUILD:-0} != 1 ]]; then
    build_log="${result_bundle%.xcresult}-build.log"
    echo "Building test targets once"
    if ! xcode_run build-for-testing >"$build_log" 2>&1; then
        tail -25 "$build_log" >&2
        exit 1
    fi
fi

run_selected_tests() {
    local test_log="${result_bundle%.xcresult}.log"
    echo "Running $test_description"
    if ! xcode_run -resultBundlePath "$result_bundle" -parallel-testing-enabled NO \
        -testLanguage en -testRegion US -test-timeouts-enabled YES \
        -default-test-execution-time-allowance "$execution_allowance" \
        "${selection[@]}" test-without-building >"$test_log" 2>&1; then
        echo "$test_description failed. Log: $test_log" >&2
        return 1
    fi
    echo "$test_description finished. Results: $result_bundle"
}

require_passed() {
    local test_id=$1
    if ! xcrun xcresulttool get test-results test-details --path "$result_bundle" --test-id "$test_id" |
        python3 -c 'import json, sys; sys.exit(json.load(sys.stdin).get("testResult") != "Passed")'; then
        echo "$test_id did not pass or was not run. Results: $result_bundle" >&2
        return 1
    fi
}

if [[ -n $telnet_mode ]]; then
    telnet_test=testTelnetQuickConnectWithLocalServer
    if [[ $telnet_mode == --telnet-login ]]; then
        telnet_test=testSavedTelnetHostLogsInWithOneTap
    elif [[ $telnet_mode == --telnet-quick-login ]]; then
        telnet_test=testTelnetQuickConnectLogsInWithCredentials
    fi

    # 古い機器のように交渉するループバック専用サーバーを起動する。実機や認証情報は不要。
    fixture=$(mktemp -d /tmp/insterm-telnet-ui.XXXXXX)
    python3 - "$fixture/port" "$telnet_mode" <<'PYTHON' &
import pathlib
import socket
import sys

with socket.socket() as server:
    server.bind(("127.0.0.1", 0))
    server.listen(1)
    pathlib.Path(sys.argv[1]).write_text(str(server.getsockname()[1]))
    server.settimeout(300)
    conn, _ = server.accept()
    with conn:
        conn.settimeout(30)
        if sys.argv[2] in ("--telnet-login", "--telnet-quick-login"):
            # 認証情報ごとにプロンプトを待つ通常のTelnetサーバーを再現する。
            with conn.makefile("rb") as incoming:
                for prompt, expected in ((b"fixture login: ", b"fixture-user\r\n"),
                                         (b"\r\nPassword: ", b"fixture-password\r\n")):
                    conn.sendall(prompt)
                    if incoming.readline(256) != expected:
                        raise RuntimeError("Unexpected Telnet login input")
            conn.sendall(b"\r\nFixture shell ready\r\n")
            while conn.recv(4096):
                pass
            sys.exit(0)
        # ECHO、TERMINAL-TYPE、NAWSを交渉し、端末にログインプロンプトを表示する。
        conn.sendall(bytes([255, 251, 1, 255, 253, 24, 255, 253, 31]))
        conn.sendall(bytes([255, 250, 24, 1, 255, 240]) + b"Legacy device login: ")
        received = bytearray()
        while b"show status\r\n" not in received:
            chunk = conn.recv(4096)
            if not chunk:
                raise RuntimeError("Connection closed before the command")
            received.extend(chunk)
            if len(received) > 65536:
                raise RuntimeError("Unexpected fixture input")
        for expected in (bytes([255, 253, 1]), bytes([255, 250, 24, 0]) + b"XTERM",
                         bytes([255, 250, 31])):
            if expected not in received:
                raise RuntimeError("Missing Telnet negotiation reply")
        conn.sendall(b"\r\nInterface is up\r\n")
        while conn.recv(4096):
            pass
PYTHON
    server_pid=$!
    trap 'kill "$server_pid" 2>/dev/null || true; rm -rf "$fixture"' EXIT
    for attempt in {1..50}; do
        if [[ -s "$fixture/port" ]]; then break; fi
        kill -0 "$server_pid"
        sleep 0.1
    done
    export TEST_RUNNER_INSTERM_TELNET_UI_PORT
    TEST_RUNNER_INSTERM_TELNET_UI_PORT=$(cat "$fixture/port")
    test_description="$telnet_test"
    execution_allowance=180
    selection=(-only-testing:"InstermUITests/InstermUITests/$telnet_test")
    run_selected_tests
    require_passed "InstermUITests/$telnet_test()"
    wait "$server_pid"
    exit
fi
fixture_dir=$(mktemp -d /tmp/insterm-ssh-regression.XXXXXX)
server_pid=
cleanup() {
    if [[ -n $server_pid ]]; then
        kill "$server_pid" 2>/dev/null || true
        wait "$server_pid" 2>/dev/null || true
    fi
    rm -rf "$fixture_dir"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# テスト鍵は毎回生成して終了時に破棄する。SSHサーバーはループバックだけで待ち受ける。
passphrase=insterm-fixture-passphrase
ssh-keygen -q -t rsa -b 3072 -N "$passphrase" -f "$fixture_dir/client"
if ! "$legacy" && ! "$sftp" && ! "$terminal_ui"; then
    # 本番と同じSwiftコードで鍵を生成し、公開鍵だけを認証用ファイルに追加する。
    cat > "$fixture_dir/main.swift" <<'SWIFT'
import Foundation

let directory = URL(fileURLWithPath: CommandLine.arguments[1])
for algorithm in SSHKeyAlgorithm.allCases {
    let key = try algorithm.generate()
    let path = directory.appendingPathComponent("generated-" + String(describing: algorithm))
    try key.privateKey.write(to: path)
    try (key.publicKey + "\n").write(to: path.appendingPathExtension("pub"), atomically: true, encoding: .utf8)
}
SWIFT
    xcrun swiftc Insterm/Models/SSHKeyModel.swift "$fixture_dir/main.swift" -o "$fixture_dir/generate"
    (umask 077; "$fixture_dir/generate" "$fixture_dir")
    cat "$fixture_dir"/generated-*.pub >> "$fixture_dir/client.pub"
fi
if "$legacy"; then
    ssh-keygen -q -t rsa -b 2048 -N '' -f "$fixture_dir/host"
else
    ssh-keygen -q -t ed25519 -N '' -f "$fixture_dir/host"
fi
port=$(python3 - <<'PY'
import socket
with socket.socket() as probe:
    probe.bind(("127.0.0.1", 0))
    print(probe.getsockname()[1])
PY
)
# 任意のコマンドを実行せず、PTYのサイズと受け取った1行を確認用に返す。
cat > "$fixture_dir/shell-fixture" <<'FIXTURE'
#!/bin/sh
stty -echo
IFS= read -r input || exit 1
printf 'PTY:%s\nINPUT:%s\n' "$(stty size)" "$input"
FIXTURE
if "$terminal_ui"; then
    # リモート入力をシェルとして解釈せず、検証対象の2コマンドと固定の応答だけを提供する。
    cat > "$fixture_dir/shell-fixture" <<'FIXTURE'
#!/bin/sh
# sshdの既定ロケールに依存せず、Vimに日本語をUTF-8として読み込ませる。
export LC_ALL=en_US.UTF-8
sample="$(dirname "$0")/vim-sample.txt"
printf 'Insterm Vim Fixture\n日本語の確認\n' > "$sample"
stty icrnl echo
printf 'Insterm terminal ready\n'
while IFS= read -r input; do
    case "$input" in
        size) printf 'PTY: %s\n' "$(stty size)" ;;
        vim)
            /usr/bin/vim -Nu NONE -i NONE -n -M "$sample"
            stty icrnl echo
            printf 'Returned from Vim\n'
            ;;
        top)
            /usr/bin/top -s 1 -n 5
            stty icrnl echo
            printf 'Returned from Top\n'
            ;;
        'encoding-check '*)
            # シェルに届いた実バイトと、そのまま送り返した文字列を別々に検証する。
            payload=${input#encoding-check }
            printf 'Wire bytes: %s\n' "$(printf '%s' "$payload" | od -An -v -tx1 | tr -d '[:space:]')"
            printf 'Input received: %s\n' "$payload"
            ;;
        *) printf 'Input received: %s\n' "$input" ;;
    esac
done
FIXTURE
fi
chmod 700 "$fixture_dir/shell-fixture"
cat > "$fixture_dir/sshd_config" <<CONFIG
Port $port
ListenAddress 127.0.0.1
HostKey $fixture_dir/host
AuthorizedKeysFile $fixture_dir/client.pub
StrictModes no
PasswordAuthentication no
KbdInteractiveAuthentication no
UsePAM no
PubkeyAcceptedAlgorithms rsa-sha2-512,rsa-sha2-256,ssh-ed25519
ForceCommand $fixture_dir/shell-fixture
PidFile $fixture_dir/sshd.pid
CONFIG
if "$terminal_sftp"; then
    mkdir -p "$fixture_dir/files"
    printf 'fixture\n' > "$fixture_dir/files/terminal-sftp-example.txt"
    # 同じSSH接続でシェルとSFTPを受け付ける。クライアント指定のコマンドは実行しない。
    cat > "$fixture_dir/dispatch" <<'FIXTURE'
#!/bin/sh
directory="$(dirname "$0")"
if [ "$SSH_ORIGINAL_COMMAND" = /usr/libexec/sftp-server ]; then
    exec /usr/libexec/sftp-server -d "$directory/files"
fi
exec "$directory/shell-fixture"
FIXTURE
    chmod 700 "$fixture_dir/dispatch"
    sed -i '' "s|^ForceCommand .*|ForceCommand $fixture_dir/dispatch|" "$fixture_dir/sshd_config"
    printf '%s\n' 'Subsystem sftp /usr/libexec/sftp-server' >> "$fixture_dir/sshd_config"
fi
if "$sftp"; then
    # SFTPはOpenSSHの実装を使い、一時ルートへの転送に限定する。
    mkdir -p "$fixture_dir/files/sftp-folder"
    printf 'fixture\n' > "$fixture_dir/files/sftp-example.txt"
    sed -i '' "s|^ForceCommand .*|ForceCommand internal-sftp -d $fixture_dir/files|" "$fixture_dir/sshd_config"
    printf '%s\n' 'Subsystem sftp internal-sftp' >> "$fixture_dir/sshd_config"
fi
if "$legacy"; then
    # 桧原ルータと同じく、鍵交換とホスト鍵は旧式、ユーザー認証とMACはSHA-2に制限する。
    printf '%s\n' 'KexAlgorithms diffie-hellman-group14-sha1' 'HostKeyAlgorithms ssh-rsa' \
        'Ciphers aes128-ctr' 'MACs hmac-sha2-256' >> "$fixture_dir/sshd_config"
fi
/usr/sbin/sshd -D -e -f "$fixture_dir/sshd_config" > "$fixture_dir/sshd.log" 2>&1 &
server_pid=$!
# ポートが開くまで待ち、sshdが起動できなかった場合は接続テストに進まない。
for attempt in {1..50}; do
    if ! kill -0 "$server_pid" 2>/dev/null; then
        cat "$fixture_dir/sshd.log" >&2
        exit 1
    fi
    if nc -z 127.0.0.1 "$port"; then
        break
    fi
    if [[ $attempt -eq 50 ]]; then
        cat "$fixture_dir/sshd.log" >&2
        exit 1
    fi
    sleep 0.1
done

fingerprint=$(ssh-keygen -lf "$fixture_dir/host.pub" -E sha256 | awk '{print $2}')
# XcodeがTEST_RUNNER_を外してテストプロセスに渡す。テスト用の秘密鍵をソースやビルド成果物に埋め込まない。
export TEST_RUNNER_INSTERM_SSH_TEST_FIXTURE
TEST_RUNNER_INSTERM_SSH_TEST_FIXTURE=$(python3 - "$fixture_dir/client" "$port" "$(id -un)" "$passphrase" "$fingerprint" <<'PY'
import base64
import json
import sys
from pathlib import Path

key_path, port, username, passphrase, fingerprint = sys.argv[1:]
print(json.dumps(dict(
    port=int(port),
    username=username,
    key=base64.b64encode(Path(key_path).read_bytes()).decode("ascii"),
    passphrase=passphrase,
    fingerprint=fingerprint,
    generatedKeys=[base64.b64encode(key.read_bytes()).decode("ascii")
                   for key in sorted(Path(key_path).parent.glob("generated-*")) if not key.suffix],
)))
PY
)

status=0
run_selected_tests || status=1

# XCTestを単体で実行すると、接続情報がない場合にRSAテストはスキップされる。
# スクリプト経由ではxcodebuildの終了コードに加え、指定したSSHテストが実際に通ったことを確かめる。
require_passed "$required_test" || status=1
if "$sftp"; then
    # 同じサーバーとビルドを使い、単体テストのホストアプリとUIテストの起動を分ける。
    result_bundle="${result_bundle%.xcresult}-ui.xcresult"
    test_description='SFTP quick connect UI test'
    selection=(-only-testing:InstermUITests/InstermUITests/testQuickConnectOpensSFTPFiles)
    run_selected_tests || status=1
    require_passed 'InstermUITests/testQuickConnectOpensSFTPFiles()' || status=1
fi

if "$run_all"; then
    # 結果バンドルとサーバーを段階ごとに分ける。同じシミュレータで順番に走らせ、接続先や起動引数の混線を防ぐ。
    result_prefix="${result_bundle%.xcresult}"
    cleanup
    echo "General regression stage status: $status"
    server_pid=
    unset TEST_RUNNER_INSTERM_SSH_TEST_FIXTURE
    for stage in legacy terminal-ui terminal-sftp sftp telnet telnet-login telnet-quick-login; do
        INSTERM_REGRESSION_REUSE_BUILD=1 bash "$script_path" "$simulator_id" "--$stage" \
            "${xcode_options[@]}" -resultBundlePath "$result_prefix-$stage.xcresult" || status=1
    done
    # iPad固有の画面遷移はiPhone上でスキップせず、iPadを宛先に切り替えて同じ成果物で実行する。
    ipad_id=$(xcrun simctl list devices booted -j | python3 -c '
import json, sys
devices = [device for group in json.load(sys.stdin)["devices"].values() for device in group]
print(next((device["udid"] for device in devices if device["name"].startswith("iPad")), ""))
')
    if [[ -z $ipad_id ]]; then
        ipad_id=$(xcrun simctl list devices available -j | python3 -c '
import json, sys
devices = [device for group in json.load(sys.stdin)["devices"].values() for device in group]
print(next((device["udid"] for device in devices if device["name"].startswith("iPad")), ""))
')
    fi
    if [[ -n $ipad_id ]]; then
        simulator_id=$ipad_id
        result_bundle="$result_prefix-ipad.xcresult"
        test_description="iPad navigation regression"
        selection=(-only-testing:InstermUITests/InstermUITests/testIPadOpensLogListWhileRecording)
        run_selected_tests || status=1
        require_passed 'InstermUITests/testIPadOpensLogListWhileRecording()' || status=1
    else
        echo "No iPad simulator is available for the iPad navigation regression." >&2
        status=1
    fi

fi
exit "$status"

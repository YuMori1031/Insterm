#!/bin/bash
set -euo pipefail

if [[ $# -lt 1 ]]; then
    echo "Usage: $0 <iOS Simulator UDID> [--all | --terminal-ui | --legacy | --sftp | --telnet] [xcodebuild options]" >&2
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
legacy=false
sftp=false
execution_allowance=60
case ${1:-} in
    --all)
        shift
        run_all=true
        # 第1段階では通常のアプリ操作と現行SSHを検証する。旧式SSH・対話UIは別のフィクスチャで後から実行する。
        selection=(-only-testing:InstermTests -only-testing:InstermUITests
            -skip-testing:InstermTests/InstermTests/testSFTPListsAndTransfersFiles
            -skip-testing:InstermUITests/InstermUITests/testQuickConnectOpensSFTPFiles
            -skip-testing:InstermUITests/InstermUITests/testTelnetQuickConnectWithLocalServer
            -skip-testing:InstermUITests/InstermUITests/testLaunchPerformance
            -skip-testing:InstermUITests/InstermUITests/testNativeTerminalInteractsWithLocalSSH)
        ;;
    # 旧方式のみのサーバーを起動し、現行方式での拒否と自動再試行後の認証を同じフィクスチャで確認する。
    --sftp)
        shift
        sftp=true
        required_test='InstermTests/testSFTPListsAndTransfersFiles()'
        test_description='SFTP integration test'
        selection=(-only-testing:InstermTests/InstermTests/testSFTPListsAndTransfersFiles
            -only-testing:InstermUITests/InstermUITests/testQuickConnectOpensSFTPFiles)
        execution_allowance=120
        export TEST_RUNNER_INSTERM_SFTP_TEST=1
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
if [[ ${1:-} == --telnet ]]; then
    shift
    cd "$(dirname "$0")/.."
    # 古い機器のように交渉するループバック専用サーバーを起動する。実機や認証情報は不要。
    fixture=$(mktemp -d /tmp/insterm-telnet-ui.XXXXXX)
    python3 - "$fixture/port" <<'PYTHON' &
import pathlib
import socket
import sys

with socket.socket() as server:
    server.bind(("127.0.0.1", 0))
    server.listen(1)
    pathlib.Path(sys.argv[1]).write_text(str(server.getsockname()[1]))
    server.settimeout(180)
    conn, _ = server.accept()
    with conn:
        conn.settimeout(30)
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
    xcodebuild -project Insterm.xcodeproj -scheme Insterm \
        -destination "platform=iOS Simulator,id=$simulator_id" -parallel-testing-enabled NO \
        -test-timeouts-enabled YES -default-test-execution-time-allowance 120 \
        -only-testing:InstermUITests/InstermUITests/testTelnetQuickConnectWithLocalServer "$@" test
    wait "$server_pid"
    exit
fi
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
PubkeyAcceptedAlgorithms rsa-sha2-512,rsa-sha2-256
ForceCommand $fixture_dir/shell-fixture
PidFile $fixture_dir/sshd.pid
CONFIG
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
)))
PY
)

xcodebuild -project Insterm.xcodeproj -scheme Insterm \
    -destination "platform=iOS Simulator,id=$simulator_id" \
    ${xcode_options[@]+"${xcode_options[@]}"} -resultBundlePath "$result_bundle" -parallel-testing-enabled NO \
    -test-timeouts-enabled YES -default-test-execution-time-allowance "$execution_allowance" \
    "${selection[@]}" test

# XCTestを単体で実行すると、接続情報がない場合にRSAテストはスキップされる。
# スクリプト経由ではxcodebuildの終了コードに加え、指定したSSHテストが実際に通ったことを確かめる。
if ! xcrun xcresulttool get test-results test-details --path "$result_bundle" \
    --test-id "$required_test" |
    python3 -c 'import json, sys; sys.exit(json.load(sys.stdin).get("testResult") != "Passed")'; then
    echo "$test_description did not pass or was not run. Results: $result_bundle" >&2
    exit 1
fi
echo "$test_description passed. Results: $result_bundle"

if "$run_all"; then
    # 結果バンドルとサーバーを段階ごとに分ける。同じシミュレータで順番に走らせ、接続先や起動引数の混線を防ぐ。
    result_prefix="${result_bundle%.xcresult}"
    cleanup
    server_pid=
    unset TEST_RUNNER_INSTERM_SSH_TEST_FIXTURE
    bash "$script_path" "$simulator_id" --legacy ${xcode_options[@]+"${xcode_options[@]}"} -resultBundlePath "$result_prefix-legacy.xcresult"
    bash "$script_path" "$simulator_id" --terminal-ui ${xcode_options[@]+"${xcode_options[@]}"} -resultBundlePath "$result_prefix-terminal-ui.xcresult"
    bash "$script_path" "$simulator_id" --sftp ${xcode_options[@]+"${xcode_options[@]}"} -resultBundlePath "$result_prefix-sftp.xcresult"
    bash "$script_path" "$simulator_id" --telnet ${xcode_options[@]+"${xcode_options[@]}"} -resultBundlePath "$result_prefix-telnet.xcresult"
fi

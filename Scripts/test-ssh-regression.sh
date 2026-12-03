#!/bin/bash
set -euo pipefail

if [[ $# -lt 1 ]]; then
    echo "Usage: $0 <iOS Simulator UDID> [xcodebuild options]" >&2
    exit 2
fi

simulator_id=$1
shift
cd "$(dirname "$0")/.."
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
ssh-keygen -q -t ed25519 -N '' -f "$fixture_dir/host"
port=$(python3 - <<'PY'
import socket
with socket.socket() as probe:
    probe.bind(("127.0.0.1", 0))
    print(probe.getsockname()[1])
PY
)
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
ForceCommand /bin/echo insterm-ssh-regression-ok
PidFile $fixture_dir/sshd.pid
CONFIG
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
    "$@" \
    -parallel-testing-enabled NO \
    -only-testing:InstermTests/InstermTests/testRSAAuthenticationAndHostKeyVerification test

#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
d=$(mktemp -d "$HOME/.window-loop.XXXXXXXX")
trap 'if [[ -n "${daemon:-}" ]]; then kill "$daemon" 2>/dev/null || true; fi; rm -rf "$d"' EXIT
ssh-keygen -q -t ed25519 -N '' -f "$d/server"
ssh-keygen -q -t ed25519 -N '' -f "$d/client"
port=$(( 49000 + RANDOM % 15000 ))
cat > "$d/config" <<CFG
ListenAddress 127.0.0.1
Port $port
HostKey $d/server
PidFile $d/pid
AuthorizedKeysFile $d/client.pub
PasswordAuthentication no
KbdInteractiveAuthentication no
AuthenticationMethods publickey
AllowUsers $(id -un)
DisableForwarding yes
Subsystem sftp internal-sftp -d $d
CFG
/usr/sbin/sshd -D -e -f "$d/config" &
daemon=$!
sleep 1
echo "[127.0.0.1]:$port $(cat "$d/server.pub")" > "$d/known"
ssh -F /dev/null -o "UserKnownHostsFile=$d/known" -o StrictHostKeyChecking=yes -o BatchMode=yes -o IdentitiesOnly=yes -i "$d/client" -p "$port" 127.0.0.1 'printf window-ok'
WINDOW_TEST_DIR="$d" WINDOW_TEST_PORT="$port" swift test --filter loopback

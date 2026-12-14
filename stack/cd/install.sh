#!/usr/bin/env bash
# Run once as administrator from a reviewed checkout. Does not deploy or log in to Docker.
set -euo pipefail
[[ $EUID == 0 ]] || { echo 'Run as root' >&2; exit 1; }
cd "$(dirname "$0")"
source_env=${1:-/home/azureuser/snippet-searcher-stack/env/dev.env}
[[ -f "$source_env" && ! -L "$source_env" ]] || { echo 'Missing regular dev.env' >&2; exit 1; }
id deploy >/dev/null 2>&1 || useradd --create-home --shell /bin/bash deploy
[[ $(getent passwd deploy | cut -d: -f6) == /home/deploy ]] || { echo 'Unexpected deploy home' >&2; exit 1; }
# No docker group, no generic sudo. Membership would bypass this wrapper entirely.
if id -nG deploy | tr ' ' '\n' | grep -Eq '^(sudo|docker|admin)$'; then
  echo 'Remove deploy from sudo/docker/admin groups before installation' >&2
  exit 1
fi
install -d -o root -g root -m 700 /etc/snippet-searcher /var/lib/snippet-searcher-cd
if [[ ! -e /etc/snippet-searcher/dev.env ]]; then
  install -o root -g root -m 600 "$source_env" /etc/snippet-searcher/dev.env
fi
[[ -f /etc/snippet-searcher/dev.env && ! -L /etc/snippet-searcher/dev.env ]]
[[ $(stat -c '%U:%G:%a' /etc/snippet-searcher/dev.env) == root:root:600 ]]
install -o root -g root -m 755 deploy.py /usr/local/sbin/snippet-searcher-deploy
sudoers=$(mktemp)
trap 'rm -f "$sudoers"' EXIT
printf '%s\n' 'deploy ALL=(root) NOPASSWD: /usr/local/sbin/snippet-searcher-deploy /home/deploy/release-* dev' > "$sudoers"
visudo -cf "$sudoers"
install -o root -g root -m 440 "$sudoers" /etc/sudoers.d/snippet-searcher-deploy
install -o root -g root -m 755 refresh.py /usr/local/sbin/snippet-searcher-refresh-dev
install -o root -g root -m 644 snippet-searcher-refresh.service /etc/systemd/system/
install -o root -g root -m 644 snippet-searcher-refresh.timer /etc/systemd/system/
systemctl daemon-reload
systemctl enable --now snippet-searcher-refresh.timer
echo 'Installed dev wrapper and image refresh timer. Configure the SSH authorized key separately.'

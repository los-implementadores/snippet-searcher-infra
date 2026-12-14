#!/usr/bin/env bash
# GitHub runner only. No registry credentials or environment files leave the VM.
set -euo pipefail
umask 077
: "${DEPLOY_HOST:?set dev variable DEPLOY_HOST}"
: "${DEPLOY_USER:?set dev variable DEPLOY_USER}"
: "${DEPLOY_PATH:?set dev variable DEPLOY_PATH}"
: "${DEPLOY_SSH_PRIVATE_KEY:?set dev secret DEPLOY_SSH_PRIVATE_KEY}"
: "${DEPLOY_KNOWN_HOSTS:?set dev secret DEPLOY_KNOWN_HOSTS}"
[[ $DEPLOY_HOST =~ ^[a-zA-Z0-9][a-zA-Z0-9.-]*$ ]]
[[ $DEPLOY_USER == deploy && $DEPLOY_PATH == /home/deploy/snippet-searcher-stack ]]
# The VM is intentionally stopped 02:00–08:00 Argentina (UTC-3). Poll again after boot.
# Push/manual runs always attempt deployment, so operators receive a real failure if offline.
hour=$(date -u +%H)
if [[ ${EVENT_NAME:-} == schedule && $hour -ge 5 && $hour -lt 11 ]]; then
  echo 'Scheduled shutdown window; next poll after 08:00 Argentina.'
  exit 0
fi
cd "$(git rev-parse --show-toplevel)"
sha=$(git rev-parse HEAD)
[[ $sha =~ ^[0-9a-f]{40}$ ]]
[[ ${GITHUB_RUN_ID:?} =~ ^[0-9]+$ && ${GITHUB_RUN_ATTEMPT:?} =~ ^[0-9]+$ ]]
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
printf '%s\n' "$DEPLOY_SSH_PRIVATE_KEY" > "$scratch/key"
printf '%s\n' "$DEPLOY_KNOWN_HOSTS" > "$scratch/known_hosts"
unset DEPLOY_SSH_PRIVATE_KEY DEPLOY_KNOWN_HOSTS
ssh_options=(-i "$scratch/key" -o IdentitiesOnly=yes -o BatchMode=yes
  -o StrictHostKeyChecking=yes -o "UserKnownHostsFile=$scratch/known_hosts"
  -o ConnectTimeout=15 -o ServerAliveInterval=15 -o ServerAliveCountMax=3)
release="release-$sha"
mkdir "$scratch/$release"
# Explicit allowlist: no env files, Terraform state, credentials, or untracked files.
git archive HEAD stack/deploy.sh stack/docker-stack.yml stack/secrets-env.sh \
  stack/nginx/entrypoint.sh stack/nginx/http.conf.template stack/nginx/https.conf.template \
  stack/certbot/entrypoint.sh | tar -x --strip-components=1 -C "$scratch/$release"
# Upload to a unique directory, then atomically rename. No shell expansion of untrusted input.
remote="/home/deploy/$release"
upload="/home/deploy/upload-${sha}-${GITHUB_RUN_ID:?}-${GITHUB_RUN_ATTEMPT:?}"
ssh "${ssh_options[@]}" "$DEPLOY_USER@$DEPLOY_HOST" bash -s -- "$upload" <<'REMOTE'
set -euo pipefail
mkdir -m 700 "$1"
REMOTE
scp "${ssh_options[@]}" -r "$scratch/$release/." "$DEPLOY_USER@$DEPLOY_HOST:$upload/"
ssh "${ssh_options[@]}" "$DEPLOY_USER@$DEPLOY_HOST" bash -s -- "$upload" "$remote" <<'REMOTE'
set -euo pipefail
rm -rf -- "$2"
mv -- "$1" "$2"
sudo -n /usr/local/sbin/snippet-searcher-deploy "$2" dev
REMOTE
# Remove only the upload owned by this workflow. Root keeps the successful digest manifest.
ssh "${ssh_options[@]}" "$DEPLOY_USER@$DEPLOY_HOST" bash -s -- "$remote" <<'REMOTE'
set -euo pipefail
rm -rf -- "$1"
REMOTE

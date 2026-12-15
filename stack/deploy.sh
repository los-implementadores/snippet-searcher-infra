#!/usr/bin/env bash
# Deploys or updates the whole stack in one environment:
#
#   ./deploy.sh dev
#
# Docker has to point at that environment's Swarm manager, for example with a context over SSH:
#
#   docker context create snippet-searcher-dev --docker host=ssh://azureuser@<ip>
#   DOCKER_CONTEXT=snippet-searcher-dev ./deploy.sh dev
set -euo pipefail
cd "$(dirname "$0")"

stack=snippet-searcher
env=${1:?usage: ./deploy.sh dev|prod}
case "$env" in
  dev | prod) ;;
  *) echo "Unknown environment: $env (dev or prod)" >&2; exit 1 ;;
esac

# Settings (none is secret): from env/<env>.env if it exists (see env/example.env), or already
# exported, as in the CI.
if [[ -f "env/$env.env" ]]; then
  set -a
  # shellcheck source=/dev/null
  source "env/$env.env"
  set +a
fi
: "${DOMAIN:?set DOMAIN (see env/example.env)}"
: "${CERTBOT_EMAIL:?set CERTBOT_EMAIL (see env/example.env)}"
: "${AUTH_ISSUER_URI:?set AUTH_ISSUER_URI (see env/example.env)}"
: "${AUTH_AUDIENCE:?set AUTH_AUDIENCE (see env/example.env)}"
: "${AUTH0_MANAGEMENT_URL:?set AUTH0_MANAGEMENT_URL (see env/example.env)}"
: "${AUTH0_MANAGEMENT_CLIENT_ID:?set AUTH0_MANAGEMENT_CLIENT_ID (see env/example.env)}"
: "${AUTH0_CONNECTIONS:?set AUTH0_CONNECTIONS (see env/example.env)}"
: "${AUTH0_SPA_CLIENT_ID:?set AUTH0_SPA_CLIENT_ID (see env/example.env)}"

export ENVIRONMENT=$env
# The UI wants the bare tenant domain: the issuer without https:// and the final /.
UI_AUTH0_DOMAIN=${AUTH_ISSUER_URI#https://}
export UI_AUTH0_DOMAIN=${UI_AUTH0_DOMAIN%/}
export IMAGE_TAG=${IMAGE_TAG:-$env}
# CD supplies immutable digests. Manual deploys retain the environment tag default.
export UI_IMAGE=${UI_IMAGE:-ghcr.io/los-implementadores/snippet-searcher-ui:$IMAGE_TAG}
export SNIPPETS_IMAGE=${SNIPPETS_IMAGE:-ghcr.io/los-implementadores/snippet-searcher-snippets-service:$IMAGE_TAG}
export PRINTSCRIPT_IMAGE=${PRINTSCRIPT_IMAGE:-ghcr.io/los-implementadores/snippet-searcher-printscript-service:$IMAGE_TAG}
export PERMISSIONS_IMAGE=${PERMISSIONS_IMAGE:-ghcr.io/los-implementadores/snippet-searcher-permissions-service:$IMAGE_TAG}
# Swarm configs can't change: each version of the files gets a new name.
CONFIG_VERSION=$(cat nginx/entrypoint.sh nginx/http.conf.template nginx/https.conf.template \
  certbot/entrypoint.sh secrets-env.sh | sha256sum | cut -c1-12)
export CONFIG_VERSION

# The secrets are created by hand on the manager (see README): fail before deploying if one is missing.
for secret in snippets_db_password printscript_db_password permissions_db_password newrelic_license_key auth0_management_client_secret; do
  if ! docker secret inspect "$secret" > /dev/null 2>&1; then
    echo "Missing Docker secret: $secret (see README)" >&2
    exit 1
  fi
done

docker stack deploy --with-registry-auth --compose-file docker-stack.yml "$stack"

# Old config versions: the ones still in use can't be removed and stay.
docker config ls --filter "label=com.docker.stack.namespace=$stack" -q \
  | xargs -r docker config rm > /dev/null 2>&1 || true

docker stack services "$stack"

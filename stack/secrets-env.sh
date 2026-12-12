#!/bin/sh
# Entrypoint for images that read their settings from environment variables, such as Spring's
# DB_PASSWORD or the New Relic agent's NEW_RELIC_LICENSE_KEY: exports each Docker secret mounted in
# /run/secrets as a variable named after its file (the secret's target in the stack), then runs the
# image's command. The values stay out of the service definition and `docker service inspect`.
set -eu

for secret in /run/secrets/*; do
  [ -f "$secret" ] || continue
  name=$(basename "$secret")
  value=$(cat "$secret")
  export "$name=$value"
done

exec "$@"

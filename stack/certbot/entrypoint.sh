#!/bin/sh
# Gets the certificate for $DOMAIN the first time and renews it every 12 hours (certbot renews it
# only when less than 30 days are left). nginx answers the challenge from /var/www/certbot and
# reloads on its own when the files change (see ../nginx/entrypoint.sh).
#
# CERTBOT_STAGING=1 asks Let's Encrypt's staging server: certificates browsers don't trust, but
# without the production rate limits. Useful while the DNS or the firewall are not right yet.
set -u
: "${DOMAIN:?DOMAIN is required}" "${CERTBOT_EMAIL:?CERTBOT_EMAIL is required}"

staging=""
if [ -n "${CERTBOT_STAGING:-}" ]; then
  staging="--staging"
fi

until [ -f "/etc/letsencrypt/renewal/$DOMAIN.conf" ]; do
  # shellcheck disable=SC2086 # $staging is empty or one flag
  if certbot certonly --webroot --webroot-path /var/www/certbot \
    --domain "$DOMAIN" --email "$CERTBOT_EMAIL" \
    --agree-tos --no-eff-email --non-interactive $staging; then
    break
  fi
  # Let's Encrypt allows few failed validations per hour: waiting keeps it from blocking the domain.
  echo "Could not get the certificate for $DOMAIN. Does its DNS point to this VM, with port 80 open? Retrying in 30 minutes."
  sleep 1800
done

while :; do
  certbot renew --quiet
  sleep 43200
done

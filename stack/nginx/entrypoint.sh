#!/bin/sh
# Renders the nginx config for $DOMAIN and starts nginx.
#
# The HTTPS server needs the certificate, and certbot needs nginx to answer Let's Encrypt's
# challenge before it can get one. So, until the certificate exists, nginx serves only HTTP (the
# challenge and the redirect). A loop checks the certificate every minute: when it appears or is
# renewed, it adds HTTPS and reloads nginx, without restarting the container.
set -eu
: "${DOMAIN:?DOMAIN is required}"

templates=/etc/nginx/snippet-searcher
cert=/etc/letsencrypt/live/$DOMAIN/fullchain.pem

render() {
  rm -f /etc/nginx/conf.d/*.conf
  envsubst '$DOMAIN' < "$templates/http.conf.template" > /etc/nginx/conf.d/http.conf
  if [ -f "$cert" ]; then
    envsubst '$DOMAIN' < "$templates/https.conf.template" > /etc/nginx/conf.d/https.conf
  else
    echo "No certificate for $DOMAIN yet: serving HTTP only until certbot gets it"
  fi
}

# Changes when the certificate is issued or renewed (live/ holds links to the current files).
cert_version() {
  stat -L -c %Y "$cert" 2> /dev/null || echo none
}

render

(
  seen=$(cert_version)
  while sleep 60; do
    now=$(cert_version)
    if [ "$now" != "$seen" ]; then
      seen=$now
      echo "Certificate for $DOMAIN changed: reloading nginx"
      render
      nginx -s reload
    fi
  done
) &

exec nginx -g 'daemon off;'

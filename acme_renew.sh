#!/bin/bash
# Obtains and renews the Let's Encrypt certificates of ka-proxy.
#
# Started in the background at container startup. For each app of apps.json
# without "certsPath", it asks Let's Encrypt for a certificate covering all its
# domains (HTTP-01 challenge, served by Nginx from /var/www/certbot).
# certbot only contacts Let's Encrypt when the certificate is missing, when its
# domains changed, or when it expires in less than 30 days.
# When a certificate changes, the Nginx config is regenerated and reloaded.
#
# Environment (all optional):
#   ACME_EMAIL         email given to Let's Encrypt (expiry notices)
#   ACME_STAGING=1     use the Let's Encrypt staging server (tests)
#   ALERT_WEBHOOK_URL  URL that receives a POST (plain text) on failure,
#                      e.g. https://ntfy.sh/<your-topic>
#   ACME_INTERVAL      seconds between two checks when all is fine (default 43200 = 12 h)
#   ACME_RETRY         seconds before retrying after a failure (default 3600 = 1 h)

APPS_JSON_FILE="/etc/nginx/apps.json"
ACME_WEBROOT="/var/www/certbot"
LE_LIVE_DIR="/etc/letsencrypt/live"
GENERATE_SCRIPT="/docker-entrypoint.d/40-generate-nginx-config.sh"
RELOAD_FLAG="/tmp/ka-proxy-reload-needed"
ACME_INTERVAL="${ACME_INTERVAL:-43200}"
ACME_RETRY="${ACME_RETRY:-3600}"
EXPIRY_WARNING_SECONDS=$((14 * 24 * 3600))

log() { echo "[ka-proxy][acme] $(date -u '+%Y-%m-%dT%H:%M:%SZ') $*"; }

alert() {
  log "ERROR: $*"
  if [ -n "$ALERT_WEBHOOK_URL" ]; then
    curl -fsS -m 10 -H "Title: ka-proxy: certificate problem" \
      --data-binary "ka-proxy ($(hostname)): $*" "$ALERT_WEBHOOK_URL" > /dev/null \
      || log "WARNING: could not send the alert to ALERT_WEBHOOK_URL"
  fi
}

certbot_args=(--non-interactive --agree-tos --keep-until-expiring --expand)
if [ -n "$ACME_EMAIL" ]; then
  certbot_args+=(--email "$ACME_EMAIL")
else
  certbot_args+=(--register-unsafely-without-email)
fi
if [ "$ACME_STAGING" = "1" ]; then
  certbot_args+=(--staging)
fi

# Leave Nginx the time to start before the first challenge
sleep 10

while true; do
  failed=0
  rm -f "$RELOAD_FLAG"

  while IFS= read -r app_json; do
    name=$(echo "$app_json" | jq -r '.domains[0]')
    domain_args=()
    while IFS= read -r d; do domain_args+=(-d "$d"); done < <(echo "$app_json" | jq -r '.domains[]')

    if certbot certonly --webroot -w "$ACME_WEBROOT" --cert-name "$name" \
        "${domain_args[@]}" "${certbot_args[@]}" \
        --deploy-hook "touch $RELOAD_FLAG" > /tmp/certbot-last.log 2>&1; then
      log "OK: certificate ${name} is valid."
    else
      failed=1
      tail -n 20 /tmp/certbot-last.log | sed 's/^/    /'
      alert "could not obtain or renew the certificate ${name} ($(echo "$app_json" | jq -r '.domains | join(", ")')). Next attempt in ${ACME_RETRY} s. Check that the domains point to this server and that port 80 is reachable."
    fi

    cert="${LE_LIVE_DIR}/${name}/fullchain.pem"
    if [ -f "$cert" ] && ! openssl x509 -checkend "$EXPIRY_WARNING_SECONDS" -noout -in "$cert" > /dev/null; then
      alert "the certificate ${name} expires in less than 14 days ($(openssl x509 -enddate -noout -in "$cert"))."
    fi
  done < <(jq -c '.[] | select((.certsPath // "") == "")' "$APPS_JSON_FILE")

  if [ -f "$RELOAD_FLAG" ]; then
    log "New certificate(s): regenerating the Nginx configuration and reloading."
    if "$GENERATE_SCRIPT" > /dev/null && nginx -t -q && nginx -s reload; then
      log "Nginx reloaded."
    else
      alert "the Nginx configuration could not be reloaded with the new certificate(s)."
    fi
  fi

  if [ "$failed" = "1" ]; then sleep "$ACME_RETRY"; else sleep "$ACME_INTERVAL"; fi
done

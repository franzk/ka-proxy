#!/bin/bash
# Generates /etc/nginx/nginx.conf from /etc/nginx/apps.json.
#
# Run at container startup (from /docker-entrypoint.d) and again by
# acme_renew.sh each time a Let's Encrypt certificate is obtained or renewed.
#
# Certificates, for each app:
#   - "certsPath" set    -> manual certificate: <certsPath>/fullchain.pem + privkey.pem
#   - "certsPath" absent -> Let's Encrypt certificate, named after the first domain:
#                           /etc/letsencrypt/live/<first domain>/fullchain.pem + privkey.pem
# If the certificate files do not exist (yet), a self-signed placeholder is used
# so that Nginx always starts. It is replaced as soon as the real one exists.
set -e

APPS_JSON_FILE="/etc/nginx/apps.json"
NGINX_CONFIG_FILE="/etc/nginx/nginx.conf"
LE_LIVE_DIR="/etc/letsencrypt/live"
ACME_WEBROOT="/var/www/certbot"
PLACEHOLDER_DIR="/etc/nginx/ka-placeholder"
# Default max upload size (Nginx's own default is 1m); override per app with "maxBodySize"
DEFAULT_MAX_BODY_SIZE="10m"

log() { echo "[ka-proxy] $*"; }

if ! command -v jq &> /dev/null; then
  log "ERROR: jq is not installed. Please add it to the Docker image."
  exit 1
fi

if ! jq -e 'type == "array"' "$APPS_JSON_FILE" > /dev/null; then
  log "ERROR: $APPS_JSON_FILE is not a valid JSON array."
  exit 1
fi

mkdir -p "$ACME_WEBROOT"

# Self-signed placeholder certificate, used while a real certificate is missing
if [ ! -f "$PLACEHOLDER_DIR/fullchain.pem" ]; then
  mkdir -p "$PLACEHOLDER_DIR"
  openssl req -x509 -nodes -newkey rsa:2048 -days 3650 \
    -subj "/CN=ka-proxy-placeholder" \
    -keyout "$PLACEHOLDER_DIR/privkey.pem" \
    -out "$PLACEHOLDER_DIR/fullchain.pem" 2> /dev/null
fi

NGINX_CONFIG=$(cat <<EOF
events {}

http {
  include       mime.types;
  default_type  application/octet-stream;
  sendfile      on;

  # Max request body (uploads). Per app: "maxBodySize" in apps.json.
  client_max_body_size ${DEFAULT_MAX_BODY_SIZE};

  # Docker's internal DNS: services are resolved at request time,
  # so Nginx starts even if a service is not running (it answers 502 instead).
  resolver 127.0.0.11 valid=30s;

  ########################################################################
  # Default servers: unknown domains are refused
  ########################################################################
  server {
    listen 80 default_server;
    location /.well-known/acme-challenge/ {
      root ${ACME_WEBROOT};
    }
    location / {
      return 444;
    }
  }

  server {
    listen 443 ssl default_server;
    ssl_reject_handshake on;
  }

EOF
)

while IFS= read -r app_json; do
  domains=$(echo "$app_json" | jq -r '.domains | join(" ")')
  first_domain=$(echo "$app_json" | jq -r '.domains[0]')
  service=$(echo "$app_json" | jq -r '.service')
  port=$(echo "$app_json" | jq -r '.port')
  certsPath=$(echo "$app_json" | jq -r '.certsPath // empty')
  maxBodySize=$(echo "$app_json" | jq -r --arg d "$DEFAULT_MAX_BODY_SIZE" '.maxBodySize // $d')

  if [ -n "$certsPath" ]; then
    cert_dir="$certsPath"
    cert_source="manual (${certsPath})"
  else
    cert_dir="${LE_LIVE_DIR}/${first_domain}"
    cert_source="Let's Encrypt"
  fi

  if [ -f "${cert_dir}/fullchain.pem" ] && [ -f "${cert_dir}/privkey.pem" ]; then
    ssl_cert="${cert_dir}/fullchain.pem"
    ssl_key="${cert_dir}/privkey.pem"
  else
    log "WARNING: no certificate in ${cert_dir} for ${domains} (${cert_source}): using the self-signed placeholder for now."
    ssl_cert="${PLACEHOLDER_DIR}/fullchain.pem"
    ssl_key="${PLACEHOLDER_DIR}/privkey.pem"
  fi

  NGINX_CONFIG="${NGINX_CONFIG}

  ########################################################################
  # ${service} - on ${domains} - certificate: ${cert_source}
  ########################################################################
  server {
    listen 80;
    server_name ${domains};

    # Let's Encrypt HTTP-01 challenge
    location /.well-known/acme-challenge/ {
      root ${ACME_WEBROOT};
    }

    location / {
      return 301 https://\$host\$request_uri;
    }
  }

  server {
    listen 443 ssl;
    server_name ${domains};

    ssl_certificate ${ssl_cert};
    ssl_certificate_key ${ssl_key};

    client_max_body_size ${maxBodySize};

    location / {
      set \$upstream_url http://${service}:${port};
      proxy_pass \$upstream_url;
      proxy_set_header Host \$host;
      proxy_set_header X-Real-IP \$remote_addr;
      proxy_set_header X-Forwarded-Proto https;
    }
  }
"
done < <(jq -c '.[]' "$APPS_JSON_FILE")

NGINX_CONFIG="${NGINX_CONFIG}
}
"

echo "$NGINX_CONFIG" > "$NGINX_CONFIG_FILE"

log "Nginx configuration generated:"
cat "$NGINX_CONFIG_FILE"

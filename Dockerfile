FROM nginx:stable-alpine

# bash and jq: config generation; certbot: Let's Encrypt; openssl: placeholder certificate; curl: alerts
RUN apk add --no-cache bash jq certbot openssl curl

# remove the default Nginx configuration
RUN rm /etc/nginx/conf.d/default.conf

# copy the list of applications data used to generate the Nginx configuration
COPY apps.json /etc/nginx/apps.json

# Scripts in /docker-entrypoint.d are run by the Nginx image before Nginx starts:
# 1. generate the Nginx configuration from apps.json
# 2. start the Let's Encrypt loop in the background (obtains and renews certificates)
COPY generate_nginx_config.sh /docker-entrypoint.d/40-generate-nginx-config.sh
COPY acme_renew.sh /usr/local/bin/acme_renew.sh
RUN chmod +x /docker-entrypoint.d/40-generate-nginx-config.sh /usr/local/bin/acme_renew.sh \
 && printf '#!/bin/sh\n/usr/local/bin/acme_renew.sh &\n' > /docker-entrypoint.d/50-start-acme.sh \
 && chmod +x /docker-entrypoint.d/50-start-acme.sh

CMD ["nginx", "-g", "daemon off;"]

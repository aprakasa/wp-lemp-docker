#!/bin/sh
set -eu

NGINX_CONF_DIR="/etc/nginx"
SNIPPETS="${NGINX_CONF_DIR}/snippets"
CONF_DIR="/tmp/nginx-conf"

mkdir -p /var/cache/nginx/fastcgi
mkdir -p /var/log/nginx
mkdir -p "${CONF_DIR}"

DOMAIN="${DOMAIN:-localhost}"
CACHE_MODE="${CACHE_MODE:-fastcgi-cache}"
WP_MULTISITE="${WP_MULTISITE:-no}"
SSL="${SSL:-0}"
# Seconds between checks for a renewed certificate
CERT_CHECK_INTERVAL="${CERT_CHECK_INTERVAL:-300}"

CACHE_SNIPPET="${SNIPPETS}/${CACHE_MODE}.conf"
if [ ! -f "${CACHE_SNIPPET}" ]; then
    echo "WARNING: Cache mode '${CACHE_MODE}' snippet not found, falling back to fastcgi-cache"
    CACHE_MODE="fastcgi-cache"
fi

echo "Active cache mode: ${CACHE_MODE}"

if [ "${WP_MULTISITE}" = "subdomain" ]; then
    echo "Configured for multisite subdomain mode"
elif [ "${WP_MULTISITE}" = "subdirectory" ]; then
    echo "Configured for multisite subdirectory mode"
else
    echo "Configured for single site mode"
fi

CERT_DIR="/etc/letsencrypt/${DOMAIN}"

cert_ready() {
    [ -s "${CERT_DIR}/fullchain.pem" ] && [ -s "${CERT_DIR}/privkey.pem" ]
}

cert_fingerprint() {
    cat "${CERT_DIR}/fullchain.pem" "${CERT_DIR}/privkey.pem" 2>/dev/null | md5sum
}

# Includes shared by every server block that serves WordPress.
# Order matters: nginx uses the first matching regex location, so the deny rules
# in security.conf and static-assets.conf must come before the "\.php$" location
# in the cache snippet. The multisite rewrites must come last, because "last"
# would skip the $skip_cache rules in the cache snippet.
site_includes() {
    echo "    include /etc/nginx/snippets/security.conf;"
    echo "    include /etc/nginx/snippets/static-assets.conf;"
    echo "    include /etc/nginx/snippets/${CACHE_MODE}.conf;"
    if [ "${WP_MULTISITE}" = "subdirectory" ]; then
        echo "    include /etc/nginx/snippets/multisite-subdirectory.conf;"
    fi
}

# HTTP server that serves WordPress. $1 = server_name
http_site() {
    echo "server {"
    echo "    listen 80;"
    echo "    listen [::]:80;"
    echo "    server_name $1;"
    echo ""
    echo "    root /var/www/html;"
    echo "    index index.php index.html;"
    echo ""
    echo "    include /etc/nginx/snippets/letsencrypt.conf;"
    site_includes
    echo "}"
    echo ""
}

# HTTP server that only redirects to HTTPS. $1 = server_name, $2 = target host
http_redirect() {
    echo "server {"
    echo "    listen 80;"
    echo "    listen [::]:80;"
    echo "    server_name $1;"
    echo ""
    echo "    include /etc/nginx/snippets/letsencrypt.conf;"
    echo ""
    echo "    location / {"
    echo "        return 301 https://$2\$request_uri;"
    echo "    }"
    echo "}"
    echo ""
}

# HTTPS server that serves WordPress. $1 = server_name
https_site() {
    echo "server {"
    echo "    listen 443 ssl;"
    echo "    listen [::]:443 ssl;"
    echo "    http2 on;"
    echo "    listen 443 quic;"
    echo "    listen [::]:443 quic;"
    echo "    server_name $1;"
    echo ""
    echo "    root /var/www/html;"
    echo "    index index.php index.html;"
    echo ""
    echo "    ssl_certificate ${CERT_DIR}/fullchain.pem;"
    echo "    ssl_certificate_key ${CERT_DIR}/privkey.pem;"
    echo "    include /etc/nginx/snippets/ssl.conf;"
    echo ""
    echo "    add_header Alt-Svc 'h3=\":443\"; ma=86400' always;"
    echo "    add_header x-quic 'h3' always;"
    echo ""
    echo "    include /etc/nginx/snippets/letsencrypt.conf;"
    site_includes
    echo "}"
    echo ""
}

# $1 = 1 to serve HTTPS, 0 for HTTP only
render_config() {
    echo "Rendering nginx configuration (SSL=$1)..."
    {
        if [ "$1" = "1" ]; then
            http_redirect "${DOMAIN} www.${DOMAIN}" "\$server_name"
            https_site "${DOMAIN} www.${DOMAIN}"
            if [ "${WP_MULTISITE}" = "subdomain" ]; then
                http_redirect "*.${DOMAIN}" "\$host"
                https_site "*.${DOMAIN}"
            fi
        else
            http_site "${DOMAIN} www.${DOMAIN}"
            if [ "${WP_MULTISITE}" = "subdomain" ]; then
                http_site "*.${DOMAIN}"
            fi
        fi
    } > "${CONF_DIR}/wordpress.conf"
}

# Runs in the background for as long as nginx does. Switches to HTTPS when the
# first certificate appears and reloads nginx whenever acme-sh renews it.
# $1 = fingerprint of the certificate in use, empty when serving HTTP only
watch_certificates() {
    active="$1"
    while :; do
        if [ -n "${active}" ]; then
            sleep "${CERT_CHECK_INTERVAL}"
        else
            sleep 5
        fi

        cert_ready || continue
        current="$(cert_fingerprint)"
        [ "${current}" != "${active}" ] || continue

        # Skip this round if acme-sh is still writing the files
        sleep 2
        [ "$(cert_fingerprint)" = "${current}" ] || continue

        echo "=== New certificate detected, reloading nginx ==="
        render_config "1"
        if nginx -t && nginx -s reload; then
            active="${current}"
            echo "=== HTTPS is active with the new certificate ==="
        else
            echo "=== Reload failed, keeping the current configuration ==="
            [ -n "${active}" ] || render_config "0"
            sleep 60
        fi
    done
}

if [ "${SSL}" != "1" ]; then
    echo "SSL disabled - HTTP only mode"
    render_config "0"
elif cert_ready; then
    echo "SSL enabled - certificate found"
    render_config "1"
    watch_certificates "$(cert_fingerprint)" &
else
    echo "SSL enabled - no certificate yet, serving HTTP until acme-sh provides one"
    render_config "0"
    watch_certificates "" &
fi

echo "Testing nginx configuration..."
nginx -t
echo "Nginx setup complete."
exec /docker-entrypoint.sh nginx -g "daemon off;"

#!/bin/sh
set -eu

DOMAIN="${DOMAIN:-localhost}"
SSL="${SSL:-0}"
SSL_EMAIL="${SSL_EMAIL:-admin@${DOMAIN}}"
SSL_STAGING="${SSL_STAGING:-0}"
SSL_WWW="${SSL_WWW:-0}"
SSL_DNS_API="${SSL_DNS_API:-}"
WP_MULTISITE="${WP_MULTISITE:-no}"
CERT_DIR="/etc/letsencrypt/${DOMAIN}"
WEBROOT="/webroot"
STATE_CONF="/acme.sh/${DOMAIN}_ecc/${DOMAIN}.conf"
RETRY_DELAY=900

if [ "${SSL}" != "1" ]; then
    echo "SSL is disabled, acme-sh is not needed."
    exec sleep infinity
fi

if [ -z "${DOMAIN}" ] || [ "${DOMAIN}" = "localhost" ]; then
    echo "ERROR: DOMAIN must be set to a real domain name"
    exit 1
fi

if [ "${SSL_STAGING}" = "1" ]; then
    ACME_SERVER="letsencrypt_test"
else
    ACME_SERVER="letsencrypt"
fi

if [ -n "${SSL_DNS_API}" ]; then
    # DNS-01 is the only way to get a wildcard, which also covers www
    set -- --dns "${SSL_DNS_API}" -d "${DOMAIN}" -d "*.${DOMAIN}"
else
    set -- --webroot "${WEBROOT}" -d "${DOMAIN}"
    if [ "${SSL_WWW}" = "1" ]; then
        set -- "$@" -d "www.${DOMAIN}"
    fi
    if [ "${WP_MULTISITE}" = "subdomain" ]; then
        echo "WARNING: subdomain sites need a wildcard certificate. Set SSL_DNS_API, see README."
    fi
fi

mkdir -p "${CERT_DIR}"

# Safe to run on every start: acme.sh returns 2 and does nothing when the
# certificate is not due for renewal and the list of domains is unchanged.
obtain_certificate() {
    rc=0
    acme.sh --issue --server "${ACME_SERVER}" --accountemail "${SSL_EMAIL}" \
        --keylength ec-384 "$@" || rc=$?
    if [ "${rc}" -ne 0 ] && [ "${rc}" -ne 2 ]; then
        # acme.sh saves the new domain list before it succeeds. Drop the renewal
        # date so the next attempt is not skipped as "not due yet".
        if [ -f "${STATE_CONF}" ]; then
            sed -i '/^Le_NextRenewTime=/d' "${STATE_CONF}"
        fi
        return 1
    fi

    # The key must be readable by the non-root nginx. nginx reloads by itself when
    # the files change (watch_certificates in nginx/entrypoint.sh).
    acme.sh --install-cert -d "${DOMAIN}" --ecc \
        --fullchain-file "${CERT_DIR}/fullchain.pem" \
        --key-file "${CERT_DIR}/privkey.pem" \
        --reloadcmd "chmod 644 ${CERT_DIR}/privkey.pem"
}

echo "=== Checking SSL certificate for ${DOMAIN} ==="
until obtain_certificate "$@"; do
    # Let's Encrypt allows 5 failed validations per hour
    echo "=== Failed to obtain certificate, retrying in ${RETRY_DELAY}s ==="
    sleep "${RETRY_DELAY}"
done

echo "Starting acme.sh daemon for auto-renewal..."
exec /entry.sh daemon

#!/bin/bash
set -euo pipefail

WORDPRESS_DIR="/var/www/html"
WP_CLI="wp --path=${WORDPRESS_DIR} --allow-root"
PHP_FPM_SOCKET="/var/run/php-fpm/php-fpm.sock"

# Setup directories
echo "Setting up PHP-FPM directories..."
mkdir -p /var/run/php-fpm
chown 100:101 /var/run/php-fpm
mkdir -p /var/log/php
# Shared with nginx and wp-cron, which both run as 100:101
mkdir -p /var/cache/nginx/fastcgi
chown 100:101 /var/cache/nginx /var/cache/nginx/fastcgi

# Wait for MariaDB before WordPress setup
echo "Waiting for MariaDB..."
max_tries=30
counter=0
until mysqladmin ping -h "${MARIADB_HOST:-mariadb}" -u "${MARIADB_USER}" -p"${MARIADB_PASSWORD}" --silent 2>/dev/null; do
    counter=$((counter + 1))
    if [ $counter -ge $max_tries ]; then
        echo "ERROR: MariaDB not available after ${max_tries} attempts"
        exit 1
    fi
    sleep 2
done
echo "MariaDB is ready."

# Validate passwords
if [ "${MARIADB_PASSWORD:-}" = "changeme" ] || [ "${MARIADB_ROOT_PASSWORD:-}" = "changeme" ] \
   || [ "${WORDPRESS_ADMIN_PASSWORD:-}" = "changeme" ]; then
    echo "ERROR: Default passwords detected. Set secure passwords in .env"
    exit 1
fi

# Download WordPress if not present
if [ ! -f "${WORDPRESS_DIR}/wp-settings.php" ]; then
    echo "Downloading WordPress..."
    mkdir -p "${WORDPRESS_DIR}"
    $WP_CLI core download --version="${WP_VERSION:-latest}" --locale="${WP_LOCALE:-en_US}"
fi

# Create wp-config.php if not present
if [ ! -f "${WORDPRESS_DIR}/wp-config.php" ]; then
    echo "Configuring WordPress..."
    $WP_CLI config create \
        --dbname="${MARIADB_DATABASE}" \
        --dbuser="${MARIADB_USER}" \
        --dbpass="${MARIADB_PASSWORD}" \
        --dbhost="${MARIADB_HOST:-mariadb}" \
        --dbcharset=utf8mb4 \
        --dbcollate=utf8mb4_unicode_ci

    # WordPress settings
    $WP_CLI config set WP_REDIS_SCHEME unix
    $WP_CLI config set WP_REDIS_PATH "${REDIS_HOST:-/var/run/redis/redis.sock}"
    $WP_CLI config set WP_REDIS_DATABASE 1 --raw
    $WP_CLI config set WP_CACHE true --raw
    $WP_CLI config set DISABLE_WP_CRON true --raw
    $WP_CLI config set WP_MEMORY_LIMIT '256M'
    $WP_CLI config set WP_MAX_MEMORY_LIMIT '512M'
    $WP_CLI config set FS_METHOD 'direct'
    $WP_CLI config set DISALLOW_FILE_EDIT true --raw

    $WP_CLI config set RT_WP_NGINX_HELPER_CACHE_PATH '/var/cache/nginx/fastcgi' --type=constant

    $WP_CLI config shuffle-salts
fi

# Install WordPress if not installed
if ! $WP_CLI core is-installed 2>/dev/null; then
    echo "Installing WordPress..."
    if [ "${WP_MULTISITE:-no}" != "no" ]; then
        # Also writes the multisite constants to wp-config.php. They must not be set
        # earlier: WordPress refuses to load as multisite before its tables exist.
        SUBDOMAINS_FLAG=""
        if [ "${WP_MULTISITE}" = "subdomain" ]; then
            SUBDOMAINS_FLAG="--subdomains"
        fi
        $WP_CLI core multisite-install \
            --url="$([ "${SSL:-0}" = "1" ] && echo "https" || echo "http")://${DOMAIN:-localhost}" \
            --title="${WORDPRESS_SITE_TITLE:-WordPress}" \
            --admin_user="${WORDPRESS_ADMIN_USER:-admin}" \
            --admin_password="${WORDPRESS_ADMIN_PASSWORD}" \
            --admin_email="${WORDPRESS_ADMIN_EMAIL}" \
            ${SUBDOMAINS_FLAG}
    else
        $WP_CLI core install \
            --url="$([ "${SSL:-0}" = "1" ] && echo "https" || echo "http")://${DOMAIN:-localhost}" \
            --title="${WORDPRESS_SITE_TITLE:-WordPress}" \
            --admin_user="${WORDPRESS_ADMIN_USER:-admin}" \
            --admin_password="${WORDPRESS_ADMIN_PASSWORD}" \
            --admin_email="${WORDPRESS_ADMIN_EMAIL}"
    fi
    # Only on first install, so a structure chosen later in wp-admin is kept
    $WP_CLI rewrite structure '/%postname%/'
    echo "WordPress installed successfully."
fi

# Ask WordPress instead of WP_MULTISITE, which may be changed after the install
IS_MULTISITE="no"
ACTIVATE="--activate"
if $WP_CLI core is-installed --network 2>/dev/null; then
    IS_MULTISITE="yes"
    ACTIVATE="--activate-network"
elif [ "${WP_MULTISITE:-no}" != "no" ]; then
    echo "WARNING: WP_MULTISITE=${WP_MULTISITE} ignored, WordPress is already installed as a single site"
fi

# Move the site to HTTPS when SSL is enabled after the first install
if [ "${SSL:-0}" = "1" ]; then
    $WP_CLI config set FORCE_SSL_ADMIN true --raw
    if [ "${IS_MULTISITE}" = "yes" ]; then
        SITE_URLS="$($WP_CLI site list --field=url)"
    else
        SITE_URLS="$($WP_CLI option get home)"
    fi
    for site_url in ${SITE_URLS}; do
        for option in home siteurl; do
            current="$($WP_CLI option get "${option}" --url="${site_url}")"
            case "${current}" in
                "http://${DOMAIN}"|"http://${DOMAIN}/"*|"http://"*".${DOMAIN}"|"http://"*".${DOMAIN}/"*)
                    $WP_CLI option update "${option}" "https://${current#http://}" --url="${site_url}"
                    ;;
            esac
        done
    done
fi

# Install nginx-helper and make it purge by deleting cache files. The settings are
# applied once, so later changes in wp-admin are kept.
setup_nginx_helper() {
    $WP_CLI plugin install nginx-helper "${ACTIVATE}" || return 0
    $WP_CLI eval '
        if ( ! get_site_option( "wp_lemp_docker_purge_configured" ) ) {
            $options = (array) get_site_option( "rt_wp_nginx_helper_options", array() );
            $options["enable_purge"] = 1;
            $options["cache_method"] = "enable_fastcgi";
            $options["purge_method"] = "unlink_files";
            update_site_option( "rt_wp_nginx_helper_options", $options );
            update_site_option( "wp_lemp_docker_purge_configured", 1 );
        }' || echo "WARNING: could not configure nginx-helper, cached pages will not be purged"
}

# Setup cache mode
echo "Setting up cache mode: ${CACHE_MODE:-fastcgi-cache}"

case "${CACHE_MODE:-fastcgi-cache}" in
    fastcgi-cache|redis-cache)
        setup_nginx_helper
        ;;
    wp-rocket)
        $WP_CLI plugin install wp-rocket "${ACTIVATE}" 2>/dev/null || true
        ;;
    cache-enabler)
        $WP_CLI plugin install cache-enabler "${ACTIVATE}" 2>/dev/null || true
        ;;
    wp-super-cache)
        $WP_CLI plugin install wp-super-cache "${ACTIVATE}" 2>/dev/null || true
        ;;
esac

# Install and enable Redis object cache
$WP_CLI plugin install redis-cache "${ACTIVATE}" 2>/dev/null || true
if [ -S "/var/run/redis/redis.sock" ] || [ -n "${REDIS_HOST:-}" ]; then
    max_tries=15
    counter=0
    until $WP_CLI redis status 2>/dev/null | grep -q "Connected" || [ $counter -ge $max_tries ]; do
        counter=$((counter + 1))
        $WP_CLI redis enable 2>/dev/null || true
        sleep 2
    done
fi

# Set file permissions
echo "Setting file permissions..."
    find "${WORDPRESS_DIR}" -type d -exec chmod 755 {} +
    find "${WORDPRESS_DIR}" -type f -exec chmod 644 {} +
chown -R 100:101 "${WORDPRESS_DIR}"

echo "WordPress setup complete."

# Function to cleanup PHP-FPM on exit
cleanup() {
    echo "Shutting down PHP-FPM..."
    pkill -x "php-fpm" 2>/dev/null || true
}
trap cleanup EXIT TERM INT

# Start PHP-FPM only AFTER WordPress is fully configured
echo "Starting PHP-FPM..."
php-fpm &
PHP_FPM_PID=$!

# Wait for socket to be ready with timeout
echo "Waiting for PHP-FPM socket..."
max_socket_wait=30
counter=0
while [ ! -S "${PHP_FPM_SOCKET}" ]; do
    counter=$((counter + 1))
    if [ $counter -ge $max_socket_wait ]; then
        echo "ERROR: PHP-FPM socket not created after ${max_socket_wait} seconds"
        exit 1
    fi
    if ! kill -0 $PHP_FPM_PID 2>/dev/null; then
        echo "ERROR: PHP-FPM process died"
        exit 1
    fi
    sleep 1
done
echo "PHP-FPM socket is ready."

# Wait for socket to be accepting connections by checking if it's writable
echo "Verifying PHP-FPM is accepting connections..."
max_conn_wait=10
counter=0
while true; do
    if [ -w "${PHP_FPM_SOCKET}" ]; then
        break
    fi
    counter=$((counter + 1))
    if [ $counter -ge $max_conn_wait ]; then
        echo "WARNING: PHP-FPM socket may not be ready for connections"
        break
    fi
    sleep 1
done

echo "PHP-FPM is running and ready."

# Keep the container running by waiting on PHP-FPM process
wait $PHP_FPM_PID

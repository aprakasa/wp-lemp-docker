#!/bin/sh
# Runs due WordPress cron events every minute, as the same user as PHP-FPM.
# A plain loop instead of crond: crond needs root and extra capabilities.

cd /var/www/html || exit 1

# WP-CLI on PHP 8.5 prints deprecation notices on every run; keep them out of the logs
wp_cli() {
    php -d error_reporting=24575 /usr/local/bin/wp "$@" < /dev/null
}

# The container starts after WordPress is installed, so checking once is enough
if wp_cli core is-installed --network; then
    multisite="yes"
else
    multisite="no"
fi

while :; do
    if [ "${multisite}" = "no" ]; then
        wp_cli cron event run --due-now --quiet
    else
        for url in $(wp_cli site list --field=url --archived=0 --deleted=0 --spam=0); do
            wp_cli cron event run --due-now --quiet --url="${url}"
        done
    fi
    sleep 60
done

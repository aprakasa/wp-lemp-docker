# wp-lemp-docker

[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg?style=flat)](LICENSE)
[![Docker Compose](https://img.shields.io/badge/docker-compose-blue.svg?style=flat&logo=docker&logoColor=white)](https://docs.docker.com/compose/)
[![PHP 8.3](https://img.shields.io/badge/PHP-8.3-777BB4.svg?style=flat&logo=php&logoColor=white)](https://www.php.net/)
[![PHP 8.4](https://img.shields.io/badge/PHP-8.4-777BB4.svg?style=flat&logo=php&logoColor=white)](https://www.php.net/)
[![PHP 8.5](https://img.shields.io/badge/PHP-8.5-777BB4.svg?style=flat&logo=php&logoColor=white)](https://www.php.net/)
[![nginx](https://img.shields.io/badge/nginx-latest-009639.svg?style=flat&logo=nginx&logoColor=white)](https://nginx.org/)
[![MariaDB](https://img.shields.io/badge/MariaDB-12-003545.svg?style=flat&logo=mariadb&logoColor=white)](https://mariadb.org/)

High-performance WordPress Docker stack using nginx, PHP-FPM, MariaDB, and Redis. All images are pre-built — zero server-side builds required.

## Features

- **Zero builds** — All images pre-built and pulled from GHCR (multi-arch amd64 + arm64)
- **FastCGI Cache** — Nginx page caching with nginx-helper (default) or WP-Rocket, Cache Enabler, WP Super Cache
- **Redis object cache** — Via Unix socket for minimal latency
- **OPcache + JIT** — Pre-tuned for production WordPress
- **WP-Cron sidecar** — Cron disabled in WordPress, due events run every minute in a dedicated container
- **SSL** — Automatic certificates and renewal with acme.sh + Let's Encrypt (HTTP-01, or DNS-01 for wildcards)
- **Multisite** — Subdirectory and subdomain modes
- **PHP 8.3 / 8.4 / 8.5** — Switchable via `.env`

## Architecture

```mermaid
flowchart TB
    Client(["🌐 Client"])

    subgraph Frontend
        Nginx["nginx\nFastCGI Cache · SSL · :80/:443"]
    end

    subgraph Application
        PHP["php-fpm\nWordPress · OPcache · Imagick · GD"]
        Cron["wp-cron\nWP-CLI loop"]
    end

    subgraph Data
        MariaDB["MariaDB 12\nDatabase"]
        Redis["Redis 8\nObject Cache"]
    end

    Client -->|"HTTP/HTTPS"| Nginx
    Nginx <-->|"Unix socket"| PHP
    PHP -->|"Docker network"| MariaDB
    PHP <-->|"Unix socket"| Redis
    Cron -->|"Docker network"| MariaDB
    Cron <-->|"Unix socket"| Redis
```

nginx, PHP-FPM and Redis communicate over Unix sockets in shared Docker volumes. MariaDB is reached over an internal Docker network. No server-side builds — all images are pulled pre-built from GHCR.

## Quick Start

1. Copy environment template:
   ```bash
   cp .env.example .env
   ```

2. Edit `.env` and set your domain and secure passwords

3. Start the stack:
   ```bash
   docker compose up -d
   ```

4. Access WordPress at `http://your-domain.com`

## SSL Setup

1. Start the stack without SSL and check that the site works. The domain must point to this server and port 80 must be reachable.

2. Enable SSL in `.env`:
   ```
   SSL=1
   SSL_EMAIL=you@your-domain.com
   ```

3. Apply the change (`docker compose restart` does not re-read `.env`):
   ```bash
   docker compose up -d
   ```

The certificate is requested automatically, and nginx switches to HTTPS as soon as it is available. The WordPress URLs are changed to `https://`. Renewals are automatic too. Follow the progress with `docker logs -f acme-sh`.

By default the certificate covers only `DOMAIN`:

- **www** — create a DNS record for `www`, then set `SSL_WWW=1`.
- **Subdomain multisite** — needs a wildcard certificate, which requires DNS validation. Set `SSL_DNS_API` to the name of your provider in the [acme.sh DNS API list](https://github.com/acmesh-official/acme.sh/wiki/dnsapi) and put its credentials in `acme-sh/dns.env`. For Cloudflare, use `SSL_DNS_API=dns_cf` and:
   ```
   CF_Token=your-api-token
   ```

## Cache Modes

Set `CACHE_MODE` in `.env`:
- `fastcgi-cache` (default) — Nginx FastCGI page caching with nginx-helper
- `wp-rocket` — WP-Rocket plugin
- `cache-enabler` — Cache Enabler plugin
- `wp-super-cache` — WP Super Cache plugin
- `redis-cache` — FastCGI page cache + Redis object cache

WP-Rocket is a paid plugin and must be installed manually.

Redis object cache is always active (via redis-cache plugin) regardless of cache mode.

## Multisite

Set `WP_MULTISITE` in `.env`:
- `no` (default) — Single site
- `subdirectory` — Multisite with subdirectories
- `subdomain` — Multisite with subdomains (needs a wildcard DNS record, and a wildcard certificate for SSL)

Choose the mode before the first start. It is only applied when WordPress is installed.

## PHP Versions

Set `PHP_VERSION` in `.env`:
- `8.3`
- `8.4`
- `8.5` (default)

## Requirements

- Docker Engine 20.10+
- Docker Compose 2.24+
- 2GB RAM minimum (4GB recommended)

## License

[MIT](LICENSE)

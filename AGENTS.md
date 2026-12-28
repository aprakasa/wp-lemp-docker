# AGENTS.md

Guidance for coding agents working in this repository.

## What this is

A Docker Compose stack that runs WordPress in production: nginx, PHP-FPM, MariaDB, Redis, a WP-Cron sidecar and acme.sh. There is no application code and no build step here, only configuration and shell scripts that are bind-mounted into the containers.

The `ghcr.io/aprakasa/nginx` and `ghcr.io/aprakasa/php-fpm` images are **not built in this repo**. If a change needs a new package or nginx module, it belongs in the image, not here.

## Layout

| Path | Purpose |
|---|---|
| `docker-compose.yml` | All services, volumes, networks, capabilities and memory limits |
| `.env.example` | Every user-facing setting. `.env` is private: never commit it or print its contents |
| `nginx/entrypoint.sh` | Generates the server blocks from env vars into `/tmp/nginx-conf`, watches certificates |
| `nginx/nginx.conf` | Global nginx settings, cache zone, rate limit zones, maps |
| `nginx/snippets/<cache-mode>.conf` | One per `CACHE_MODE` value; the file name is the mode name |
| `nginx/snippets/security.conf`, `static-assets.conf` | Deny rules, rate limits, static file caching |
| `nginx/snippets/multisite-subdirectory.conf` | Rewrites for `WP_MULTISITE=subdirectory` |
| `nginx/snippets/wordpress-common.conf` | Not included anywhere |
| `php/entrypoint.sh` | Installs and configures WordPress, then starts PHP-FPM |
| `php/cron.sh` | Runs due WP-Cron events every minute |
| `acme-sh/entrypoint.sh` | Obtains the certificate, then runs the renewal daemon |
| `wordpress/` | The live site, created at runtime and ignored by git. Never edit or delete it |

## Rules that are easy to break

**nginx**
- The first matching regex `location` wins. `security.conf` and `static-assets.conf` must be included before the cache snippet, or its `\.php$` location makes PHP in `uploads/` executable.
- The multisite rewrites must be included last. `rewrite ... last` stops the server-level rewrite phase, so any `set $skip_cache` after it would not run and admin pages could be cached.
- `add_header` in a `location` discards every header inherited from the server block. Each location that adds a header must repeat the security headers.
- `fastcgi_cache_key` must stay `$scheme$request_method$host$request_uri` with `levels=1:2`. nginx-helper computes cache file paths from it when purging.
- `fastcgi-cache.conf` and `redis-cache.conf` are near copies. Change both.
- The config is generated at container start. Edit `entrypoint.sh`, not the generated file.

**Users and permissions**
- nginx, the PHP-FPM workers and wp-cron all run as `100:101`. This shared uid is what lets PHP purge nginx cache files.
- Containers drop all capabilities. Before adding a process that switches user or needs root, check its `cap_add`. `crond` failed silently for this reason.

**PHP and WordPress**
- `clear_env = yes` keeps container secrets away from PHP code. Pass single variables with `env[NAME]` in `zz-docker.conf`; never turn it off.
- `php/entrypoint.sh` runs on **every** start. It must be safe to repeat and must not overwrite settings changed in wp-admin. Put first-install steps inside the `core is-installed` block.
- `wp-config.php` is only created once. A new constant does not reach existing sites unless it is set outside that block.
- Multisite constants are written by `wp core multisite-install`. Do not set them before it.
- `WP_MULTISITE` only matters at install time. Afterwards, detect multisite with `wp core is-installed --network`.
- WP-CLI output is often hidden with `2>/dev/null || true`. Run the command by hand before trusting it.

**SSL**
- `acme-sh` only writes files to the `ssl_certs` volume. nginx detects the change and reloads itself. Do not mount the Docker socket.
- `/acme.sh` holds the renewal state and must stay in the `acme_data` volume. Without it, certificates are not renewed.
- `www` is opt-in (`SSL_WWW`) because issuing fails when the DNS record is missing.
- Use Pebble or `SSL_STAGING=1` for tests. Let's Encrypt production has strict rate limits.

## Checking a change

There is no test suite and no CI. Run at least:

```bash
sh -n nginx/entrypoint.sh && sh -n acme-sh/entrypoint.sh && sh -n php/cron.sh && bash -n php/entrypoint.sh
docker compose --env-file .env.example config -q
```

For nginx changes, check the generated config for each affected `CACHE_MODE`, `WP_MULTISITE` and `SSL` combination:

```bash
docker run --rm --network none \
  -v ./nginx/nginx.conf:/etc/nginx/nginx.conf:ro \
  -v ./nginx/conf.d:/etc/nginx/conf.d:ro \
  -v ./nginx/snippets:/etc/nginx/snippets:ro \
  -v ./nginx/entrypoint.sh:/ep.sh:ro \
  -e DOMAIN=example.test -e CACHE_MODE=fastcgi-cache -e WP_MULTISITE=subdirectory \
  --entrypoint sh ghcr.io/aprakasa/nginx:latest \
  -c "sed 's/^exec .*/exit 0/' /ep.sh > /tmp/ep.sh && sh /tmp/ep.sh"
```

For anything else, start the stack from a **copy** of the repo with its own `.env` and project name. `container_name` and ports 80/443 are fixed, so change them in a `docker-compose.override.yml`. Keep `SSL=0` with fake domains so nothing contacts Let's Encrypt.

Then check: the home page returns 200, `X-FastCGI-Cache` goes from `MISS` to `HIT` and back to `MISS` after publishing a post, a `.php` file in `wp-content/uploads/` returns 403, and a due cron event disappears within about a minute.

## Conventions

- Commits follow Conventional Commits with the service as scope: `fix(nginx): ...`, `feat(php): ...`.
- Commits are SSH-signed. Do not disable signing.
- `nginx/entrypoint.sh`, `acme-sh/entrypoint.sh` and `php/cron.sh` run under BusyBox `sh`: no bash syntax. `php/entrypoint.sh` uses bash.
- New settings go in `.env.example` with a comment, in the `environment` of the service in `docker-compose.yml`, and in `README.md`.
- `.env` changes need `docker compose up -d`; `restart` does not re-read them. Edited scripts and mounted config need `docker compose restart <service>`.

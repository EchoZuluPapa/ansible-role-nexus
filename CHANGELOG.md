# Changelog

## 1.2.0

- `nexus_tasks`: manage scheduled tasks by name (type, cron schedule, properties, enabled, state) through the tasks
  API, e.g. `repository.purge-unused` plus `blobstore.compact` to keep proxy caches from growing without limit
  (cleanup policies have no REST API in Community Edition).

## 1.1.1

- Restart (not reload) Caddy when the ACME issuer settings change, so switching CA (e.g. Let's Encrypt staging
  to production) replaces the certificate immediately instead of at renewal.

## 1.1.0

- Optional Caddy reverse proxy (`nexus_caddy_enabled`) with automatic HTTPS from any ACME CA: Let's Encrypt
  (HTTP-01/TLS-ALPN-01, or DNS-01 via caddy-dns plugins in a custom build), step-ca, ZeroSSL, EAB.
  Nexus moves to `127.0.0.1`; configs are validated before install and applied with zero-downtime reloads.
- Optional private root CAs (`nexus_ca_trust_files`) in the system trust store, used by the Nexus JVM too.
- firewalld: opens 80/443 and closes the Nexus port when Caddy is enabled.
- Renovate tracks `nexus_caddy_version`.

## 1.0.0

- Initial release: install, upgrade and configure Sonatype Nexus Repository 3 (3.98.1-01) on EL9.
- REST API management of the admin password, Community Edition EULA, anonymous access, security realms,
  blob stores and repositories.

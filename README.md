# ansible-role-nexus

[![Lint](https://github.com/EchoZuluPapa/ansible-role-nexus/actions/workflows/lint.yml/badge.svg)](https://github.com/EchoZuluPapa/ansible-role-nexus/actions/workflows/lint.yml)

Installs, upgrades and configures [Sonatype Nexus Repository 3](https://help.sonatype.com/en/sonatype-nexus-repository.html)
on EL9 (Rocky/Alma/RHEL), using the official Linux tarball (which bundles its own JDK) and a systemd unit.
The REST API is used to set the admin password and declaratively manage the EULA, anonymous access,
security realms, blob stores and repositories.

Optionally, the role puts [Caddy](https://caddyserver.com/) in front of Nexus for automatic HTTPS from any ACME CA
(Let's Encrypt, step-ca, ZeroSSL, …), and installs private root CAs into the system and JVM trust stores.

## Installation

The role is called `nexus`, so it must be installed under that name:

```yaml
# roles/requirements.yml
roles:
  - name: nexus
    src: https://github.com/EchoZuluPapa/ansible-role-nexus.git
    scm: git
    version: v1.2.0
```

```sh
ansible-galaxy role install -r roles/requirements.yml -p roles
```

For local development, symlink a checkout into your project instead:
`ln -s ~/Code/ansible-role-nexus roles/nexus`.

Requires ansible-core 2.18+ and the `ansible.posix` collection (only for `nexus_configure_firewalld`).

## What it does

| Step | Details |
|------|---------|
| Install | Creates the `nexus` system user, downloads `nexus-<version>-linux-<arch>.tar.gz` (checksum verified), unpacks it to `/opt/sonatype/nexus-<version>` (root-owned) and points `/opt/sonatype/nexus` at it. |
| Configure | Edits `bin/nexus.vmoptions` in place (heap, direct memory, absolute data/log/tmp paths, extra flags). Templates `$data/etc/nexus.properties` and `/etc/systemd/system/nexus.service`. Can open firewalld. |
| Service | Enables and starts `nexus` (`bin/nexus run` as `nexus`, `LimitNOFILE=65536`), restarts on change, then waits for `/service/rest/v1/status/writable`. |
| Upgrade | Bump `nexus_version` (Renovate opens a PR for each new release). The new release is unpacked next to the old one, the symlink switched and the service restarted. Old releases are removed (`nexus_purge_old_versions`). Data in `sonatype-work` is untouched. |
| TLS (optional) | `nexus_ca_trust_files` → system trust store (+ JVM). `nexus_caddy_enabled` → Caddy on 80/443 with ACME certificates, Nexus moved to `127.0.0.1`. See [Reverse proxy & TLS](#reverse-proxy--tls). |
| API | First run: reads `admin.password`, changes it to `nexus_admin_password` and deletes the file. After that: EULA, anonymous access, realms, blob stores, repositories. Each setting is read first and only written when it differs, so reruns report `changed=0`. |

## Layout

```
/opt/sonatype/nexus-3.98.1-01/        program files (root:root)
/opt/sonatype/nexus -> nexus-3.98.1-01
/opt/sonatype/sonatype-work/nexus3/   data dir (nexus:nexus), nexus_data_dir
```

## Key variables

See [`defaults/main.yml`](defaults/main.yml) for the full list.

| Variable | Default | Notes |
|----------|---------|-------|
| `nexus_version` | `3.98.1-01` | |
| `nexus_work_dir` / `nexus_data_dir` | `/opt/sonatype/sonatype-work` / `…/nexus3` | |
| `nexus_jvm_min_heap` / `nexus_jvm_max_heap` | `2703m` | |
| `nexus_jvm_max_direct_memory` | `null` | |
| `nexus_application_host` / `_port` / `nexus_context_path` | `0.0.0.0` (`127.0.0.1` with Caddy) / `8081` / `/` | |
| `nexus_properties` | `{}` | Extra `nexus.properties` entries, e.g. external PostgreSQL |
| `nexus_manage_config` | `true` | Set to `false` to skip all API tasks |
| `nexus_admin_password` | (required) | At least 8 characters. Use a vault or file lookup. |
| `nexus_eula_accepted` | `false` | Must be set to `true` (by you) for Community Edition |
| `nexus_anonymous_access` | `false` | |
| `nexus_security_realms` | `[NexusAuthenticatingRealm]` | Ordered list (`DockerToken`, `NpmToken`, `LdapRealm`, …) |
| `nexus_blobstores` | `[]` | API body plus `type` (`file`/`s3`) and `state` |
| `nexus_repositories` | `[]` | API body plus `format`, `type` (`hosted`/`proxy`/`group`) and `state` |
| `nexus_tasks` | `[]` | Scheduled tasks by name: `type`, `cron`, `properties`, `enabled`, `state` (see below) |

### Blob stores and repositories

Each item is the JSON body the Nexus REST API expects
(`/service/rest/v1/blobstores/{type}` and `/service/rest/v1/repositories/{format}/{type}`; the Swagger UI is under
*Settings → System → API*). Only the keys you set are compared with the server, so server-side defaults don't
show up as drift.

```yaml
nexus_blobstores:
  - name: docker
    path: docker                     # relative to $data/blobs
    softQuota: {type: spaceRemainingQuota, limit: 1073741824}

nexus_security_realms: [NexusAuthenticatingRealm, DockerToken]

nexus_repositories:
  - name: docker-hub
    format: docker
    type: proxy
    storage: {blobStoreName: docker, strictContentTypeValidation: true}
    proxy: {remoteUrl: "https://registry-1.docker.io", contentMaxAge: 1440, metadataMaxAge: 1440}
    negativeCache: {enabled: true, timeToLive: 1440}
    httpClient: {blocked: false, autoBlock: true}
    docker: {v1Enabled: false, forceBasicAuth: true, httpPort: 8082}
    dockerProxy: {indexType: HUB}

  - name: raw-hosted
    format: raw
    type: hosted
    storage: {blobStoreName: default, strictContentTypeValidation: false, writePolicy: allow_once}

  - name: nuget-group           # remove a default repository
    state: absent
```

Limitations:

* Write-only fields (proxy `httpClient.authentication.password`, S3 secret keys) are never returned by the API,
  so items that set them are updated on every run.
* Changing a repository's `format` or `type` means deleting it and creating it again; the API can't do it in place.
* When you delete a blob store, delete the repositories using it first (in a separate run, or list them earlier).

### Scheduled tasks

`nexus_tasks` manages tasks (Admin → System → Tasks) through `/service/rest/v1/tasks`. Each task is identified by
its **name**; `type` is the task type id (`GET /service/rest/v1/tasks/templates` lists them), `cron` a Quartz
expression (seconds first), and `properties` the task's settings as in its template. Only `enabled`, `cron` and the
listed properties are compared, so reruns are `changed=0`. A task's type can't change in place: set `state: absent`,
then add it again.

Cleanup policies have no REST API in Community Edition, so caches are kept in check with tasks instead. Example,
dropping Docker images nobody pulled for 30 days and then freeing the disk space:

```yaml
nexus_tasks:
  - name: "Docker cache: delete images unused for 30 days (docker-hub)"
    type: repository.purge-unused
    cron: "0 0 3 * * ?"
    properties: {repositoryName: docker-hub, lastUsed: 30}
  - name: "Docker cache: compact the docker blob store"
    type: blobstore.compact
    cron: "0 0 4 * * ?"
    properties: {blobstoreName: docker}
```

## Reverse proxy & TLS

Nexus has no ACME client, and its built-in HTTPS needs a Java keystore and a restart for every renewal. With
`nexus_caddy_enabled: true` the role instead runs Caddy on 80/443, which obtains and renews certificates itself
with no downtime, redirects HTTP to HTTPS and proxies to Nexus on `127.0.0.1:8081`. Caddy sends
`X-Forwarded-Proto`/`Host`, so Nexus generates `https://` links without setting a Base URL.

There is one ACME code path; everything specific to your CA is a variable:

| Variable | Default | Notes |
|----------|---------|-------|
| `nexus_caddy_enabled` | `false` | Turning it off again stops Caddy but keeps its certificates |
| `nexus_caddy_version` | `2.11.9` | Tracked by Renovate |
| `nexus_caddy_plugins` | `[]` | Non-empty → custom build from caddyserver.com (e.g. DNS providers); empty → official GitHub release, SHA-512 verified |
| `nexus_caddy_hostnames` | `[ansible_facts.fqdn]` | All names go on the certificate |
| `nexus_caddy_acme_directory` | Let's Encrypt production | Any ACME directory URL |
| `nexus_caddy_acme_email` | `null` | |
| `nexus_caddy_acme_dns` | `null` | Arguments of Caddy's `dns` directive → DNS-01. `null` → HTTP-01/TLS-ALPN-01 |
| `nexus_caddy_acme_resolvers` | `[]` | Resolvers for DNS-01 propagation checks (set public ones behind split DNS) |
| `nexus_caddy_acme_eab` | `null` | `{key_id, mac_key}` for CAs that require External Account Binding |
| `nexus_caddy_acme_trusted_roots` | `[]` | Roots trusted only for the ACME API (host paths); usually unneeded, see below |
| `nexus_caddy_environment` | `{}` | Secrets for the Caddyfile, e.g. DNS API tokens (root-only file, never logged) |
| `nexus_caddy_admin_address` | `unix//run/caddy/admin.sock\|0600` | Caddy admin API; `localhost:2019` for TCP (any local user can reach it) |
| `nexus_caddy_extra_sites` | `[]` | `{hostname, upstream}`, e.g. a Docker connector port |
| `nexus_caddy_site_extra_config` | `""` | Raw Caddyfile lines in the Nexus site |
| `nexus_caddy_verify` / `_verify_tls` | `true` / `true` | Wait for HTTPS after changes; disable TLS verification for staging CAs |
| `nexus_ca_trust_files` | `[]` | PEM roots (controller paths) added to the system trust store |
| `nexus_ca_trust_jvm` | `true` if roots are given | Nexus JVM uses the system trust store (for upstreams signed by a private CA) |

Every Caddyfile change is checked with `caddy validate` (using the real environment) before it is installed, and
applied with a zero-downtime reload through Caddy's admin API. The admin API has no authentication and can change
the running config (and so expose `nexus_caddy_environment`), so by default it is a Unix socket only root and the
Caddy user can use.

### Let's Encrypt with DNS-01

Internal hosts can't be reached by Let's Encrypt, so use DNS-01 through your DNS provider's
[caddy-dns plugin](https://github.com/caddy-dns). Cloudflare example (API token with *Zone → DNS → Edit* on
the zone):

```yaml
nexus_caddy_enabled: true
nexus_caddy_acme_email: admin@example.com
nexus_caddy_plugins: [github.com/caddy-dns/cloudflare]
nexus_caddy_acme_dns: "cloudflare {env.CLOUDFLARE_API_TOKEN}"
nexus_caddy_acme_resolvers: [1.1.1.1, 1.0.0.1] # if internal DNS answers for the zone
nexus_caddy_environment:
  CLOUDFLARE_API_TOKEN: "{{ lookup('ansible.builtin.file', '~/.config/ansible/cloudflare-dns-token') }}"
```

Try `nexus_caddy_acme_directory: https://acme-staging-v02.api.letsencrypt.org/directory` with
`nexus_caddy_verify_tls: false` first to avoid production rate limits. A publicly reachable host needs only
`nexus_caddy_enabled: true`.

### Private ACME CA (e.g. step-ca)

```yaml
nexus_caddy_enabled: true
nexus_caddy_acme_directory: https://ca.example.com/acme/acme/directory
nexus_ca_trust_files: ["{{ inventory_dir }}/files/root_ca.crt"]
```

The root goes into the system trust store, so Caddy trusts the CA's API and the Nexus JVM trusts upstreams it
signed. The CA must reach the host on port 80 or 443 (or use DNS-01 as above). Short-lived certificates
(step-ca's default is 24 hours) are renewed in the background.

## Tags

`nexus`, `nexus_install`, `nexus_ca_trust`, `nexus_configure`, `nexus_caddy`, `nexus_service`, `nexus_api`. For example, to apply only
repository/realm changes: `ansible-playbook site.yml --tags nexus_api`.

## Example

```yaml
- hosts: nexus_repo_servers
  become: true
  roles:
    - role: nexus
      vars:
        nexus_admin_password: "{{ lookup('ansible.builtin.file', '~/.config/ansible/nexus-admin-password') }}"
        nexus_eula_accepted: true
```

## Testing

CI runs `ansible-lint` (production profile) and the container tests (`tests/run.sh`, scenarios `nexus` and
`caddy`) on every push and pull request; all are required checks.

`tests/run.sh [nexus|caddy]` runs the role in a local Rocky 9 systemd container (allow ~1.5 GB RAM and a 450 MB
download), with [Pebble](https://github.com/letsencrypt/pebble) as the ACME CA for the Caddy scenario, and checks
that second runs change nothing. Needs podman, `pip install -r tests/requirements.txt` and
`ansible-galaxy collection install -r tests/requirements.yml`. `KEEP=1` leaves the containers running.

The steps it runs, by hand:

```sh
podman network create nxnet
podman run -d --name nexus-test --network nxnet --network-alias nexus.example.test \
  --systemd=always docker.io/rockylinux/rockylinux:9-ubi-init
podman exec nexus-test dnf -y install sudo
ansible-galaxy collection install -r tests/requirements.yml
ansible-playbook -i tests/inventory tests/test.yml
```

Caddy scenarios use [Pebble](https://github.com/letsencrypt/pebble), Let's Encrypt's ACME test server:

```sh
podman run -d --name pebble --network nxnet -e PEBBLE_VA_ALWAYS_VALID=1 ghcr.io/letsencrypt/pebble
podman cp pebble:/test/certs/pebble.minica.pem tests/pebble.minica.pem

# ACME + private root CA trust; then strict checks (cert chain, redirect, loopback-only Nexus, https links)
ansible-playbook -i tests/inventory tests/test.yml -e @tests/vars/caddy-pebble.yml
ansible-playbook -i tests/inventory tests/verify-caddy.yml

# Switching CA must replace the certificate at once (restart, not reload)
tests/start-pebble2.sh
ansible-playbook -i tests/inventory tests/test.yml -e @tests/vars/caddy-pebble.yml \
  -e nexus_caddy_acme_directory=https://pebble2:14000/dir
ansible-playbook -i tests/inventory tests/verify-caddy.yml -e pebble_host=pebble2

# Custom build with a DNS plugin (fake token: checks build, secrets handling and config only)
ansible-playbook -i tests/inventory tests/test.yml -e @tests/vars/caddy-dns.yml

# Caddy off again: stopped, Nexus back on 0.0.0.0
ansible-playbook -i tests/inventory tests/test.yml

podman rm -f nexus-test pebble pebble2 && podman network rm nxnet
```

## Releases

Releases are tagged `vX.Y.Z` and published under [Releases](../../releases). A pull request that changes the role
(`defaults/`, `files/`, `handlers/`, `meta/`, `tasks/`, `templates/`, `vars/`) needs exactly one of the labels `major`,
`minor` or `patch` and a description; when it merges, the version is bumped accordingly, the merge commit is tagged
and a GitHub Release is published with the description as notes. Pull requests that only touch docs, tests or CI need
no label. Renovate labels its Nexus upgrades `minor` and Caddy updates `patch`.

## License

MIT

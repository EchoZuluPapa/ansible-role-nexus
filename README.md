# ansible-role-nexus

[![Lint](https://github.com/EchoZuluPapa/ansible-role-nexus/actions/workflows/lint.yml/badge.svg)](https://github.com/EchoZuluPapa/ansible-role-nexus/actions/workflows/lint.yml)

Installs, upgrades and configures [Sonatype Nexus Repository 3](https://help.sonatype.com/en/sonatype-nexus-repository.html)
on EL9 (Rocky/Alma/RHEL), using the official Linux tarball (which bundles its own JDK) and a systemd unit.
The REST API is used to set the admin password and declaratively manage the EULA, anonymous access,
security realms, blob stores and repositories.

## Installation

The role is called `nexus`, so it must be installed under that name:

```yaml
# roles/requirements.yml
roles:
  - name: nexus
    src: https://github.com/EchoZuluPapa/ansible-role-nexus.git
    scm: git
    version: v1.0.0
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
| `nexus_application_host` / `_port` / `nexus_context_path` | `0.0.0.0` / `8081` / `/` | |
| `nexus_properties` | `{}` | Extra `nexus.properties` entries, e.g. external PostgreSQL |
| `nexus_manage_config` | `true` | Set to `false` to skip all API tasks |
| `nexus_admin_password` | (required) | At least 8 characters. Use a vault or file lookup. |
| `nexus_eula_accepted` | `false` | Must be set to `true` (by you) for Community Edition |
| `nexus_anonymous_access` | `false` | |
| `nexus_security_realms` | `[NexusAuthenticatingRealm]` | Ordered list (`DockerToken`, `NpmToken`, `LdapRealm`, …) |
| `nexus_blobstores` | `[]` | API body plus `type` (`file`/`s3`) and `state` |
| `nexus_repositories` | `[]` | API body plus `format`, `type` (`hosted`/`proxy`/`group`) and `state` |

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

## Tags

`nexus`, `nexus_install`, `nexus_configure`, `nexus_service`, `nexus_api`. For example, to apply only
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

CI runs `ansible-lint` (production profile) on every push and pull request.

`tests/` runs the role in a local Rocky 9 systemd container (allow ~1.5 GB RAM and a 450 MB download).
Run it twice; the second run should report `changed=0`.

```sh
podman run -d --name nexus-test --systemd=always docker.io/rockylinux/rockylinux:9-ubi-init
podman exec nexus-test dnf -y install sudo
ansible-galaxy collection install -r tests/requirements.yml
ansible-playbook -i tests/inventory tests/test.yml
podman rm -f nexus-test
```

## License

MIT

#!/usr/bin/env bash
# Run the role's tests in podman containers (Rocky 9 with systemd; Pebble as
# the ACME CA for the Caddy scenario). Needs ~1.5 GB RAM and downloads Nexus.
#
#   tests/run.sh               all scenarios
#   tests/run.sh nexus         Nexus install, no-change rerun, scheduled tasks
#   tests/run.sh caddy         Caddy + ACME (Pebble), CA switch, DNS plugin build,
#                              Caddy off again
#   KEEP=1 tests/run.sh caddy  leave the containers and network afterwards
set -euo pipefail
cd "$(dirname "$0")/.."

if [ $# -gt 0 ]; then scenarios=("$@"); else scenarios=(nexus caddy); fi

cleanup() {
  [ "${KEEP:-0}" = 1 ] && return 0
  podman rm -f -t 0 nexus-test pebble pebble2 >/dev/null 2>&1 || true
  podman network rm nxnet >/dev/null 2>&1 || true
}
trap cleanup EXIT

start() {
  cleanup
  podman network create nxnet >/dev/null
  podman run -d --name nexus-test --network nxnet --network-alias nexus.example.test \
    --systemd=always docker.io/rockylinux/rockylinux:9-ubi-init >/dev/null
  for _ in $(seq 1 30); do
    state=$(podman exec nexus-test systemctl is-system-running 2>/dev/null || true)
    case "$state" in running | degraded) break ;; esac
    sleep 1
  done
  podman exec nexus-test dnf -q -y install sudo >/dev/null
}

play() { ansible-playbook -i tests/inventory "$@"; }

# Run again and require no changes.
unchanged() {
  local out changed
  out=$(play "$@" 2>&1) || { echo "$out"; return 1; }
  changed=$(awk '/^TASK \[|^RUNNING HANDLER \[/{task=$0} /^changed:/{print task}' <<<"$out")
  if [ -n "$changed" ]; then
    echo "$out"
    echo "Not idempotent, changed on the second run:" >&2
    echo "$changed" >&2
    return 1
  fi
  echo "ok: no changes"
}

scenario_nexus() {
  echo "=== nexus: install"
  start
  play tests/test.yml
  echo "=== nexus: second run must not change anything"
  unchanged tests/test.yml
  echo "=== nexus: scheduled tasks"
  play tests/test.yml -e @tests/vars/tasks.yml
  unchanged tests/test.yml -e @tests/vars/tasks.yml
  echo "=== nexus: scheduled tasks changed and removed"
  play tests/test.yml -e @tests/vars/tasks-changed.yml
  unchanged tests/test.yml -e @tests/vars/tasks-changed.yml
}

scenario_caddy() {
  echo "=== caddy: Nexus first"
  start
  play tests/test.yml
  podman run -d --name pebble --network nxnet -e PEBBLE_VA_ALWAYS_VALID=1 ghcr.io/letsencrypt/pebble >/dev/null
  sleep 2
  podman cp pebble:/test/certs/pebble.minica.pem tests/pebble.minica.pem
  echo "=== caddy: ACME from Pebble, private root trusted"
  play tests/test.yml -e @tests/vars/caddy-pebble.yml
  unchanged tests/test.yml -e @tests/vars/caddy-pebble.yml
  play tests/verify-caddy.yml
  echo "=== caddy: switching CA replaces the certificate at once"
  tests/start-pebble2.sh >/dev/null
  sleep 2
  play tests/test.yml -e @tests/vars/caddy-pebble.yml -e nexus_caddy_acme_directory=https://pebble2:14000/dir
  play tests/verify-caddy.yml -e pebble_host=pebble2
  echo "=== caddy: custom build with a DNS plugin (fake token)"
  play tests/test.yml -e @tests/vars/caddy-dns.yml
  echo "=== caddy: off again"
  play tests/test.yml
  unchanged tests/test.yml
}

for s in "${scenarios[@]}"; do
  case "$s" in
    nexus | caddy) "scenario_$s" ;;
    *)
      echo "unknown scenario: $s (nexus, caddy)" >&2
      exit 2
      ;;
  esac
done
echo "All tests passed: ${scenarios[*]}"

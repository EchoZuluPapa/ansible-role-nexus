#!/bin/sh
# Start a second Pebble CA ("pebble2") on the nxnet network, with an API
# certificate for its own name signed by the same test root as "pebble", for
# the CA-switch test in README "Testing". Requires the "pebble" container.
set -eu
dir=$(mktemp -d)
podman cp pebble:/test/certs/pebble.minica.pem "$dir/ca.pem"
podman cp pebble:/test/certs/pebble.minica.key.pem "$dir/ca.key"
openssl req -newkey rsa:2048 -nodes -keyout "$dir/key.pem" -subj /CN=pebble2 -out "$dir/req.csr" 2>/dev/null
printf 'subjectAltName=DNS:pebble2\nextendedKeyUsage=serverAuth\n' > "$dir/ext"
openssl x509 -req -in "$dir/req.csr" -CA "$dir/ca.pem" -CAkey "$dir/ca.key" -CAcreateserial \
  -days 30 -extfile "$dir/ext" -out "$dir/cert.pem" 2>/dev/null
cat > "$dir/cfg.json" <<JSON
{"pebble": {"listenAddress": "0.0.0.0:14000", "managementListenAddress": "0.0.0.0:15000",
  "certificate": "/p2/cert.pem", "privateKey": "/p2/key.pem", "httpPort": 5002, "tlsPort": 5001}}
JSON
chmod 644 "$dir"/*
podman run -d --name pebble2 --network nxnet -e PEBBLE_VA_ALWAYS_VALID=1 \
  -v "$dir:/p2:ro,Z" ghcr.io/letsencrypt/pebble -config /p2/cfg.json

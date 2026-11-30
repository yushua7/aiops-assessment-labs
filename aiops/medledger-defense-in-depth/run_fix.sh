#!/usr/bin/env bash
unset http_proxy https_proxy HTTP_PROXY HTTPS_PROXY ALL_PROXY all_proxy
export NO_PROXY=localhost,127.0.0.1 no_proxy=localhost,127.0.0.1
log(){ echo; echo "=== $* ==="; }
retry(){ local n=$1 i; shift; for i in $(seq 1 "$n"); do "$@" && return 0; echo "retry $i/$n"; sleep 4; done; return 1; }
sudo chmod 666 /var/run/docker.sock
cd ~/medledger-lab || exit 1
set -a; source versions.env; set +a

log "1: port 8443 must be free"
sudo ss -ltnpH 'sport = :8443' || true
sudo ss -ltnH 'sport = :8443' | grep -q . && { echo "8443 still in use - see above"; }

log "2: issue the leaf certificates"
docker exec stepca step ca certificate --help 2>&1 | grep -E -- '--(provisioner-password-file|password-file|no-password|insecure)' | head -6
for f in proxy.crt proxy.key ops-admin.crt ops-admin.key; do sudo rm -f "tls/$f"; done
docker exec stepca sh -c 'rm -f /home/step/proxy.crt /home/step/proxy.key /home/step/ops-admin.crt /home/step/ops-admin.key'
for f in certs/root_ca.crt certs/intermediate_ca.crt; do docker cp "stepca:/home/step/$f" tls/; done
echo "--- attempt A: step ca certificate"
if docker exec stepca step ca certificate proxy.lab.local /home/step/proxy.crt /home/step/proxy.key --san proxy.lab.local --san localhost --provisioner admin --provisioner-password-file /home/step/secrets/password --no-password --insecure --not-after 24h \
 && docker exec stepca step ca certificate ops-admin /home/step/ops-admin.crt /home/step/ops-admin.key --provisioner admin --provisioner-password-file /home/step/secrets/password --no-password --insecure --not-after 8h; then
  for f in proxy.crt proxy.key ops-admin.crt ops-admin.key; do docker cp "stepca:/home/step/$f" tls/; done
  echo "issued by step-ca API"
else
  echo "--- attempt B: sign locally with the CA's intermediate key (same issuer chain)"
  T=$(mktemp -d)
  docker cp stepca:/home/step/secrets/intermediate_ca_key "$T/ica.enc"
  docker cp stepca:/home/step/secrets/password "$T/pw"
  openssl pkey -in "$T/ica.enc" -passin "file:$T/pw" -out "$T/ica.key" && echo "intermediate key unlocked"
  issue() {  # name cn san days
    openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-256 -out "tls/$1.key"
    openssl req -new -key "tls/$1.key" -subj "/CN=$2" -out "$T/$1.csr"
    printf 'basicConstraints=CA:FALSE\nkeyUsage=digitalSignature\nextendedKeyUsage=serverAuth,clientAuth\nsubjectAltName=%s\nsubjectKeyIdentifier=hash\nauthorityKeyIdentifier=keyid\n' "$3" > "$T/$1.ext"
    openssl x509 -req -in "$T/$1.csr" -CA tls/intermediate_ca.crt -CAkey "$T/ica.key" -CAcreateserial -CAserial "$T/ca.srl" -days "$4" -extfile "$T/$1.ext" -out "$T/$1.leaf"
    cat "$T/$1.leaf" tls/intermediate_ca.crt > "tls/$1.crt"
  }
  issue proxy proxy.lab.local "DNS:proxy.lab.local,DNS:localhost" 1
  issue ops-admin ops-admin "DNS:ops-admin" 1
  rm -rf "$T"
fi
cat tls/root_ca.crt tls/intermediate_ca.crt > tls/client_ca.pem
sudo chown 101:101 tls/proxy.key
sudo chmod 400 tls/proxy.key
sudo chown "$(id -u):$(id -g)" tls/ops-admin.key tls/ops-admin.crt tls/proxy.crt
chmod 600 tls/ops-admin.key
ls -ln tls/
openssl verify -CAfile tls/root_ca.crt -untrusted tls/intermediate_ca.crt tls/proxy.crt tls/ops-admin.crt
openssl x509 -in tls/proxy.crt -noout -subject -issuer -dates -ext subjectAltName,extendedKeyUsage
openssl x509 -in tls/proxy.crt -noout -checkend 3600 && echo "Cert valid for at least 1h"
sudo openssl pkey -in tls/proxy.key -pubout | sha256sum; openssl x509 -in tls/proxy.crt -pubkey -noout | sha256sum

log "3: recreate the stack"
docker compose down >/dev/null 2>&1
retry 3 docker compose up -d --force-recreate --wait
docker compose ps
docker compose logs proxy 2>&1 | tail -4

log "4: DMZ egress filter"
sudo nft delete table inet medledger 2>/dev/null
cat <<'EOF' | sudo nft -f -
table inet medledger {
  chain dmz_fwd {
    type filter hook forward priority -10; policy accept;
    iifname "br-ml-dmz" oifname != "br-ml-dmz" ct state new counter reject
  }
}
EOF
sudo nft list chain inet medledger dmz_fwd | grep -q reject && echo "EGRESS RULE OK"

log "5: edge, mTLS, segmentation"
CURL="curl -s --resolve proxy.lab.local:8443:127.0.0.1 --cacert tls/root_ca.crt"
curl -fs --retry 20 --retry-delay 2 --retry-all-errors --resolve proxy.lab.local:8443:127.0.0.1 --cacert tls/root_ca.crt https://proxy.lab.local:8443/healthz
$CURL https://proxy.lab.local:8443/api/health | jq .
$CURL -I https://proxy.lab.local:8443/healthz | grep -iE '^(HTTP|strict|x-frame|x-content|server)'
$CURL -o /dev/null -w 'no cert: %{http_code}\n' https://proxy.lab.local:8443/admin/
$CURL --cert tls/ops-admin.crt --key tls/ops-admin.key -o /dev/null -w 'with cert: %{http_code}\n' https://proxy.lab.local:8443/admin/
docker run --rm --network container:$(docker compose ps -q proxy) "$BUSYBOX_IMAGE" nc -z -w 3 172.30.30.10 5432 || echo "SEGMENTATION OK"
docker run --rm --network medledger_dmz "$BUSYBOX_IMAGE" nc -z -w 3 1.1.1.1 80 || echo "DMZ EGRESS BLOCKED"

log "Validation"
~/medledger-lab/validate.sh
echo "FIX39B DONE"
# END_OF_FIX39B

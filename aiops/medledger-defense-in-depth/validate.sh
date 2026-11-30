#!/usr/bin/env bash
cd ~/medledger-lab || exit 1
set -a; source versions.env; set +a
export CURL='curl -s --resolve proxy.lab.local:8443:127.0.0.1 --cacert tls/root_ca.crt'
export CONFTEST="docker run --rm -v $PWD:/project -w /project $CONFTEST_IMAGE"
P=0; F=0
chk() { if bash -c "$2" >/dev/null 2>&1; then echo "[PASS] $1"; P=$((P+1)); else echo "[FAIL] $1"; F=$((F+1)); fi; }

chk 'DFD rendered'                  'test -s reports/dfd.svg'
chk 'Threat CSV generated'          'test $(wc -l < reports/threats.csv) -gt 20'
chk 'IAM zone in model'             "grep -q 'Keycloak IdP' reports/threats.csv"
chk 'Control matrix complete'       '! grep -q TODO docs/control-matrix.md'
chk 'step-ca running'               '[ "$(docker inspect -f {{.State.Running}} stepca)" = true ]'
chk 'Server cert chains to root'    'openssl verify -CAfile tls/root_ca.crt -untrusted tls/intermediate_ca.crt tls/proxy.crt'
chk 'Client cert chains to root'    'openssl verify -CAfile tls/root_ca.crt -untrusted tls/intermediate_ca.crt tls/ops-admin.crt'
chk '3 services running'            'test $(docker compose ps --status running -q | wc -l) -eq 3'
chk 'TLS edge -> app -> db'         '$CURL https://proxy.lab.local:8443/api/health | grep -q reachable'
chk 'HSTS header present'           '$CURL -I https://proxy.lab.local:8443/healthz | grep -qi strict-transport-security'
chk 'mTLS denies without cert'      'test "$($CURL -o /dev/null -w %{http_code} https://proxy.lab.local:8443/admin/)" = 403'
chk 'mTLS allows ops-admin (200)'   'test "$($CURL --cert tls/ops-admin.crt --key tls/ops-admin.key -o /dev/null -w %{http_code} https://proxy.lab.local:8443/admin/)" = 200'
chk 'Proxy cannot reach DB'         '! docker run --rm --network container:$(docker compose ps -q proxy) $BUSYBOX_IMAGE nc -z -w 3 172.30.30.10 5432'
chk 'DMZ egress blocked'            '! docker run --rm --network medledger_dmz $BUSYBOX_IMAGE nc -z -w 3 1.1.1.1 80'
chk 'Keycloak loopback only'        'ss -ltn | grep -q 127.0.0.1:8081'
chk 'Alice has clinician role'      './jwt_claims.sh "$(./get_token.sh alice)" | grep -q clinician'
chk 'Token audience restricted'     './jwt_claims.sh "$(./get_token.sh bob)" | grep -q medledger-api'
chk 'Authorization matrix passes'   './authz_matrix.sh'
chk 'OPA loopback only'             'ss -ltn | grep -q 127.0.0.1:8181'
chk 'Compose passes guardrails'     '$CONFTEST test --namespace compose -p policy docker-compose.yml'
chk 'Dockerfile passes guardrails'  '$CONFTEST test --namespace dockerfile -p policy app/Dockerfile'
chk 'Bad fixture rejected'          '! $CONFTEST test --namespace compose -p policy policy/bad-compose.yml'
chk 'Zone-skip rule implemented'    '$CONFTEST test --namespace compose -p policy policy/bad-compose.yml | grep -q "zone skipping"'
chk 'DB runs as uid 70, RO fs'      'docker inspect $(docker compose ps -q db) -f "{{.Config.User}} {{.HostConfig.ReadonlyRootfs}}" | grep -q "70:70 true"'
chk 'Trivy reports present'         'test $(ls reports/trivy-*.json | wc -l) -ge 3'
chk 'docker-bench report present'   'test -s reports/docker-bench.txt'
chk 'Lynis index recorded'          'sudo grep -q ^hardening_index= /var/log/lynis-report.dat'

echo "PASSED: $P   FAILED: $F"
[ "$F" -eq 0 ]

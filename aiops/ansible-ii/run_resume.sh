#!/usr/bin/env bash
unset HTTP_PROXY HTTPS_PROXY http_proxy https_proxy ALL_PROXY all_proxy
export NO_PROXY=localhost,127.0.0.1 no_proxy=localhost,127.0.0.1
export ANSIBLE_NOCOLOR=1
section() { echo; echo "=== $* ==="; }
fatal() { echo "FATAL: $*"; exit 1; }
CPASS=0; CFAIL=0
chk() { if eval "$2" >/dev/null 2>&1; then echo "PASS  $1"; CPASS=$((CPASS+1)); else echo "FAIL  $1"; CFAIL=$((CFAIL+1)); fi; }
export JAVA_HOME=/usr/lib/jvm/java-17-openjdk-amd64; export PATH=$JAVA_HOME/bin:$PATH
source ~/venvs/ansible2/bin/activate
cd ~/aiops-ansible2 || exit 1
export ANSIBLE_CONFIG=$HOME/aiops-ansible2/ansible.cfg
pkill -f ansible-rulebook 2>/dev/null
section "Task 7 (resumed): rulebook, probe, incident, validator"
PATH="$HOME/venvs/eda311/bin:$PATH" setsid nohup ansible-rulebook --rulebook rulebooks/webapp-remediation.yml \
  -i "$HOME/aiops-ansible2/inventory" --verbose > eda.log 2>&1 < /dev/null &
echo $! > eda.pid
for i in $(seq 1 60); do ss -ltn | grep -q ':5000 ' && break; sleep 2; done
ss -ltnp | grep ':5000' || { tail -40 eda.log; fatal "ansible-rulebook is not listening on 5000"; }
sleep 8
tail -3 eda.log
cat <<'EOF' > eda/probe.sh
#!/usr/bin/env bash
# Minimal synthetic monitor: checks each web node and raises WebappDown in Alertmanager.
set -u
AM="http://127.0.0.1:9093/api/v2/alerts"
declare -A TARGETS=( [web1]=8081 [web2]=8082 )

for host in "${!TARGETS[@]}"; do
  port=${TARGETS[$host]}
  if curl -fsS -m 3 "http://127.0.0.1:${port}/health" >/dev/null 2>&1; then
    echo "$(date -u +%FT%TZ) ${host} OK"
  else
    echo "$(date -u +%FT%TZ) ${host} DOWN - raising WebappDown"
    curl -fsS -X POST "$AM" -H 'Content-Type: application/json' -d "[{
      \"labels\": {\"alertname\": \"WebappDown\", \"instance\": \"${host}\", \"severity\": \"critical\", \"service\": \"webapp\"},
      \"annotations\": {\"summary\": \"Health check failed on ${host}:${port}\"},
      \"generatorURL\": \"http://probe.local/${host}\"
    }]"
  fi
done
EOF
chmod +x eda/probe.sh
./eda/probe.sh
echo "--- causing an incident on web1 ---"
docker exec web1 service nginx stop
curl -s -o /dev/null -w 'web1 health HTTP %{http_code}\n' http://127.0.0.1:8081/health
./eda/probe.sh
echo
curl -s http://127.0.0.1:9093/api/v2/alerts | jq -r '.[] | "\(.labels.alertname) \(.labels.instance) \(.status.state)"'
echo "waiting for the remediation to run..."
for i in $(seq 1 75); do grep -q "PLAY RECAP" eda.log && break; sleep 2; done
sleep 3
grep -E "Remediating|PLAY RECAP|web1 *:" eda.log | tail -4
curl -s http://127.0.0.1:8081/health; echo
echo "--- resolving the alert ---"
NOW=$(date -u +%Y-%m-%dT%H:%M:%SZ)
curl -fsS -X POST http://127.0.0.1:9093/api/v2/alerts -H 'Content-Type: application/json' -d "[{
  \"labels\": {\"alertname\": \"WebappDown\", \"instance\": \"web1\", \"severity\": \"critical\", \"service\": \"webapp\"},
  \"endsAt\": \"${NOW}\"
}]"
echo
for i in $(seq 1 45); do grep -q RESOLVED eda.log && break; sleep 2; done
grep RESOLVED eda.log | tail -1
docker exec web1 cat /var/log/aiops-remediation.log
chk "Task 7: web1 healthy again" '[ "$(curl -s http://127.0.0.1:8081/health | jq -r .status)" = "ok" ]'
chk "Task 7: remediation ran from the alert" 'grep -q "PLAY RECAP" eda.log'
chk "Task 7: resolved notification logged" 'grep -q RESOLVED eda.log'
echo "PLAY RECAP count in eda.log: $(grep -c 'PLAY RECAP' eda.log)"
git add -A && git commit -qm "EDA rulebook, remediation, probe"

# ---------------------------------------------------------------- Validator
section "Validation checklist (validate.sh)"
cat <<'EOF' > ~/aiops-ansible2/validate.sh
#!/usr/bin/env bash
cd ~/aiops-ansible2 || exit 1
export ANSIBLE_CONFIG=$PWD/ansible.cfg
pass=0; fail=0
check() { if eval "$2" >/dev/null 2>&1; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }

check "T1 fleet containers running"        "[ \$(docker ps --filter label=com.aiops.lab=ansible2 -q | wc -l) -eq 3 ]"
check "T1 ssh to web1 works"               "ssh -i ~/.ssh/aiops_lab -p 2221 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR ansible@127.0.0.1 true"
check "T2 dynamic inventory role_web=2"    "[ \$(ansible-inventory --graph role_web | grep -c -- '--web') -eq 2 ]"
check "T2 dynamic inventory role_db"       "ansible-inventory --graph role_db | grep -q db1"
check "T2 ansible ping all"                "ansible all -m ping -o"
check "T3 role structure present"          "test -f roles/webapp/tasks/main.yml -a -f roles/webapp/templates/webapp.conf.j2 -a -f roles/webapp/handlers/main.yml"
check "T4 vault file encrypted"            "head -1 inventory/group_vars/role_web/vault.yml | grep -q '^\\\$ANSIBLE_VAULT'"
check "T4 inline vault string present"     "grep -q '!vault' inventory/group_vars/role_db/vars.yml"
check "T4 health endpoint web1"            "curl -fs http://127.0.0.1:8081/health | grep -q '\"status\":\"ok\"'"
check "T4 api rejects missing token"       "[ \$(curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:8082/api/info) = 401 ]"
check "T4 api accepts vault token"         "curl -fs -H \"X-Api-Token: \$(ansible-vault view inventory/group_vars/role_web/vault.yml | awk -F'\"' '/vault_webapp/{print \$2}')\" http://127.0.0.1:8082/api/info | grep -q prod"
check "T4 site.yml idempotent"             "ansible-playbook playbooks/site.yml | grep -E '^(web|db)' | grep -qv 'changed=[1-9]'"
check "T5 ansible-lint production passes"  "ansible-lint playbooks/ roles/"
check "T6 molecule scenario files"         "test -f roles/webapp/molecule/default/molecule.yml -a -f roles/webapp/molecule/default/verify.yml"
check "T6 molecule test passed earlier"    "grep -q 'Verifier completed successfully' /tmp/molecule.out"
check "T7 alertmanager ready"              "curl -fs http://127.0.0.1:9093/api/v2/status | grep -q ready"
check "T7 rulebook listening on 5000"      "ss -ltn | grep -q ':5000 '"
check "T7 remediation recorded on web1"    "docker exec web1 grep -q 'remediated by EDA' /var/log/aiops-remediation.log"
check "T7 git history has no plaintext"    "! git log -p | grep -q 'vault_webapp_api_token: \"[0-9a-f]\\{32\\}\"'"

echo "-----"; echo "Passed: $pass  Failed: $fail"
EOF
chmod +x ~/aiops-ansible2/validate.sh
~/aiops-ansible2/validate.sh
echo
echo "Step checks: $CPASS passed, $CFAIL failed"
echo "Left running: fleet (web1 web2 db1), alertmanager :9093, ansible-rulebook :5000 (pid in ~/aiops-ansible2/eda.pid). Project: ~/aiops-ansible2"

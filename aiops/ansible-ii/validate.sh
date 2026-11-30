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

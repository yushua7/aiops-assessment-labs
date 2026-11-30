#!/usr/bin/env bash
# validate.sh - final checks for the Vagrant II lab
cd "$HOME/vagrant2-lab/platform" || { echo "FAIL  platform directory missing"; exit 1; }
source "$HOME/vagrant2-lab/env.sh"
pass=0; fail=0
check() {
  local desc="$1"; shift
  if "$@" >/dev/null 2>&1; then echo "PASS  $desc"; pass=$((pass+1))
  else echo "FAIL  $desc"; fail=$((fail+1)); fi
}
vagrant_24()      { vagrant --version | grep -q 'Vagrant 2\.4\.'; }
ansible_215()     { ansible --version | head -1 | grep -q 'core 2\.15'; }
running()         { vagrant status "$1" --machine-readable | grep -q ",$1,state,running"; }
private_net()     { docker network ls --format '{{.Name}}' | grep -q '^vagrant_network'; }
health_ok()       { ssh -F .ssh_config "$1" 'curl -s http://127.0.0.1/health' | grep -q '"status":"ok"'; }
bootstrap_done()  { ssh -F .ssh_config "$1" 'test -s /etc/aiops/node.env'; }
lb_balances()     { for i in 1 2 3 4; do curl -s http://127.0.0.1:8080/; done | grep -o 'node=web[0-9]*' | sort -u | wc -l | grep -qx 2; }
idempotent_web1() { vagrant provision web1 --provision-with ansible 2>&1 | grep -E 'web1 +: ok=' | grep -q 'changed=0'; }
no_fault_web2()   { ! ssh -F .ssh_config web2 'grep -q split_clients /etc/nginx/sites-available/default'; }
lb_config_valid() { ssh -F .ssh_config lb 'sudo nginx -t'; }
detector_tests()  { python3 scripts/detect.py tests; [ $? -eq 1 ]; }
detector_live()   { ./scripts/collect.sh --reset && ./scripts/traffic.sh 100 && ./scripts/collect.sh && python3 scripts/detect.py data; }
archive_exists()  { ls archive/web*-access-*.jsonl; }

check "docker usable without sudo"            docker info
check "vagrant 2.4.x installed"               vagrant_24
check "ansible-core 2.15 in venv"             ansible_215
check "base image aiops/vagrant-base:22.04"   docker image inspect aiops/vagrant-base:22.04
check "Vagrantfile validates"                 vagrant validate
for m in web1 web2 lb; do check "$m is running" running "$m"; done
check "Vagrant private docker network exists" private_net
vagrant ssh-config > .ssh_config 2>/dev/null
for m in web1 web2; do
  check "$m /health returns ok"               health_ok "$m"
  check "$m bootstrap marker present"         bootstrap_done "$m"
done
check "lb configuration passes nginx -t"      lb_config_valid
check "lb balances across web1 and web2"      lb_balances
check "smoke test passes"                     ./scripts/smoke.sh
check "ansible run on web1 is idempotent"     idempotent_web1
check "fault injection removed from web2"     no_fault_web2
check "detector flags fixture anomalies"      detector_tests
check "detector reports live env healthy"     detector_live
check "destroy trigger archived logs"         archive_exists
echo
echo "Result: ${pass} passed, ${fail} failed"
[ "$fail" -eq 0 ]

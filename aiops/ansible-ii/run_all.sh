#!/usr/bin/env bash
# Lab: Ansible II (roles, vault, dynamic inventory, molecule, EDA) on containerized hosts
export DEBIAN_FRONTEND=noninteractive
unset HTTP_PROXY HTTPS_PROXY http_proxy https_proxy ALL_PROXY all_proxy
export NO_PROXY=localhost,127.0.0.1 no_proxy=localhost,127.0.0.1
export PIP_DISABLE_PIP_VERSION_CHECK=1
export ANSIBLE_NOCOLOR=1
section() { echo; echo "=== $* ==="; }
fatal() { echo "FATAL: $*"; exit 1; }
CPASS=0; CFAIL=0
chk() { # chk "name" "command"
  if eval "$2" >/dev/null 2>&1; then echo "PASS  $1"; CPASS=$((CPASS+1)); else echo "FAIL  $1"; CFAIL=$((CFAIL+1)); fi
}
SSHO="-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o BatchMode=yes -o ConnectTimeout=5"

section "System packages"
sudo apt-get -o DPkg::Lock::Timeout=300 update -qq >/dev/null 2>&1 || true
sudo apt-get -o DPkg::Lock::Timeout=300 install -y -qq ca-certificates curl gnupg git jq openssl \
  python3-venv python3-pip python3-dev build-essential openjdk-17-jdk-headless iproute2 >/dev/null 2>&1 || fatal "apt install failed"
if ! command -v docker >/dev/null 2>&1; then
  sudo apt-get -o DPkg::Lock::Timeout=300 install -y -qq docker.io >/dev/null 2>&1 || fatal "docker install failed"
fi
sudo systemctl enable --now docker >/dev/null 2>&1 || true
sudo chmod 666 /var/run/docker.sock
docker info >/dev/null 2>&1 || fatal "docker daemon not reachable"
if ! docker compose version >/dev/null 2>&1; then
  sudo apt-get -o DPkg::Lock::Timeout=300 install -y -qq docker-compose-plugin >/dev/null 2>&1
fi
docker compose version >/dev/null 2>&1 || fatal "docker compose plugin missing"
docker --version; docker compose version
JH=$(ls -d /usr/lib/jvm/java-17-openjdk-* 2>/dev/null | head -1)
[ -x "$JH/bin/java" ] || JH=$(dirname "$(dirname "$(readlink -f "$(command -v javac)")")")
[ -x "$JH/bin/java" ] || fatal "Java 17 not found"
export JAVA_HOME="$JH"; export PATH="$JAVA_HOME/bin:$PATH"
echo "JAVA_HOME=$JAVA_HOME"; java -version 2>&1 | head -1
MEM=$(free -m | awk '/Mem:/{print $2}')
if [ "$MEM" -lt 6000 ] && ! swapon --show | grep -q .; then
  sudo fallocate -l 3G /swapfile && sudo chmod 600 /swapfile && sudo mkswap /swapfile >/dev/null && sudo swapon /swapfile && echo "swap added"
fi

section "Clean slate"
pkill -f ansible-rulebook 2>/dev/null
for c in web1 web2 db1 alertmanager instance intruder; do docker rm -f "$c" >/dev/null 2>&1; done
ids=$(docker ps -aq --filter label=com.aiops.lab=ansible2); [ -n "$ids" ] && docker rm -f $ids >/dev/null 2>&1
docker network rm aiops-fleet_default aiops-eda_default >/dev/null 2>&1
rm -rf ~/aiops-ansible2 ~/.ansible/vault_pass_aiops ~/.ssh/aiops_lab ~/.ssh/aiops_lab.pub
sleep 2
for p in 2221 2222 2223 8081 8082 9093 5000; do
  if ss -ltn | grep -q ":$p "; then ss -ltnp | grep ":$p "; fatal "host port $p is busy (not a lab container)"; fi
done
for i in 1 2 3; do docker pull -q ubuntu:22.04 >/dev/null 2>&1 && break; echo "pull ubuntu retry $i"; sleep 10; done
for i in 1 2 3; do docker pull -q prom/alertmanager:v0.27.0 >/dev/null 2>&1 && break; echo "pull alertmanager retry $i"; sleep 10; done

section "Python venv and pinned tooling"
mkdir -p ~/venvs ~/.ansible && chmod 700 ~/.ansible
V=~/venvs/ansible2
if [ -x $V/bin/ansible-rulebook ] && [ -x $V/bin/molecule ] && [ -x $V/bin/ansible-lint ] && $V/bin/ansible-rulebook --version >/dev/null 2>&1; then
  echo "reusing existing venv"
else
  rm -rf $V
  python3 -m venv $V || fatal "venv failed"
  source $V/bin/activate
  pip install -q --upgrade pip wheel
  for i in 1 2 3; do
    pip install -q "ansible-core>=2.16,<2.17" "ansible-lint>=24.2,<25" "molecule>=24.2,<25" \
      "molecule-plugins[docker]>=23.5,<24" "docker>=7.0,<8" "requests>=2.31" "aiohttp>=3.9" && break
    echo "pip tools retry $i"; sleep 5
  done
  pip install -q "ansible-rulebook>=1.1,<1.2" || { echo "rulebook 1.1.x failed, trying <1.3"; pip install -q "ansible-rulebook>=1.1,<1.3"; } || fatal "ansible-rulebook install failed"
fi
source $V/bin/activate
grep -q "AIOps Ansible II lab" ~/.bashrc || cat <<EOF >> ~/.bashrc

# --- AIOps Ansible II lab ---
export JAVA_HOME=$JAVA_HOME
source ~/venvs/ansible2/bin/activate
EOF
ansible --version | head -1
ansible-lint --version | head -1
molecule --version | head -2
ansible-rulebook --version | head -3 || fatal "ansible-rulebook does not run"

# ---------------------------------------------------------------- Task 1
section "Task 1: managed-node containers"
mkdir -p ~/.ssh && chmod 700 ~/.ssh
ssh-keygen -t ed25519 -N "" -C "aiops-lab" -f ~/.ssh/aiops_lab >/dev/null
mkdir -p ~/aiops-ansible2/hosts
cp ~/.ssh/aiops_lab.pub ~/aiops-ansible2/hosts/authorized_keys
cd ~/aiops-ansible2 || fatal "cd failed"
cat <<'EOF' > hosts/Dockerfile
FROM ubuntu:22.04
ENV DEBIAN_FRONTEND=noninteractive

RUN apt-get update \
 && apt-get install -y --no-install-recommends openssh-server python3 sudo ca-certificates curl \
 && rm -rf /var/lib/apt/lists/* \
 && mkdir -p /run/sshd \
 && ssh-keygen -A

RUN useradd -m -s /bin/bash ansible \
 && echo 'ansible ALL=(ALL) NOPASSWD:ALL' > /etc/sudoers.d/ansible \
 && chmod 0440 /etc/sudoers.d/ansible \
 && mkdir -p /home/ansible/.ssh

COPY authorized_keys /home/ansible/.ssh/authorized_keys

RUN chown -R ansible:ansible /home/ansible/.ssh \
 && chmod 700 /home/ansible/.ssh \
 && chmod 600 /home/ansible/.ssh/authorized_keys \
 && sed -i 's/^#\?PasswordAuthentication.*/PasswordAuthentication no/' /etc/ssh/sshd_config \
 && sed -i 's/^#\?PermitRootLogin.*/PermitRootLogin no/' /etc/ssh/sshd_config

EXPOSE 22 8080
CMD ["/usr/sbin/sshd", "-D", "-e"]
EOF
cat <<'EOF' > hosts/compose.yml
name: aiops-fleet

x-node: &node
  build: .
  image: aiops/managed-node:22.04
  restart: unless-stopped

services:
  web1:
    <<: *node
    container_name: web1
    hostname: web1
    ports:
      - "127.0.0.1:2221:22"
      - "127.0.0.1:8081:8080"
    labels:
      com.aiops.lab: "ansible2"
      com.aiops.role: "web"
      com.aiops.env: "prod"

  web2:
    <<: *node
    container_name: web2
    hostname: web2
    ports:
      - "127.0.0.1:2222:22"
      - "127.0.0.1:8082:8080"
    labels:
      com.aiops.lab: "ansible2"
      com.aiops.role: "web"
      com.aiops.env: "prod"

  db1:
    <<: *node
    container_name: db1
    hostname: db1
    ports:
      - "127.0.0.1:2223:22"
    labels:
      com.aiops.lab: "ansible2"
      com.aiops.role: "db"
      com.aiops.env: "prod"
EOF
cd hosts
UP=0
for i in 1 2 3; do docker compose up -d --build && { UP=1; break; }; echo "compose up retry $i"; sleep 10; done
[ "$UP" = 1 ] || fatal "fleet build/start failed"
docker compose ps --format 'table {{.Name}}\t{{.Status}}\t{{.Ports}}'
cd ~/aiops-ansible2
for p in 2221 2222 2223; do
  ok=0
  for i in $(seq 1 30); do
    ssh -i ~/.ssh/aiops_lab -p $p $SSHO ansible@127.0.0.1 'echo "$(hostname) reachable"' 2>/dev/null && { ok=1; break; }
    sleep 2
  done
  [ "$ok" = 1 ] || fatal "ssh to port $p never became reachable"
done
ssh -i ~/.ssh/aiops_lab -p 2221 $SSHO ansible@127.0.0.1 'sudo -n true && echo sudo-ok; python3 --version'
docker inspect web1 --format '{{json .Config.Labels}}' | jq 'with_entries(select(.key|startswith("com.aiops")))'
chk "Task 1: three labelled containers" '[ "$(docker ps --filter label=com.aiops.lab=ansible2 -q | wc -l)" -eq 3 ]'

# ---------------------------------------------------------------- Task 2
section "Task 2: project skeleton, collections, dynamic inventory"
git init -q
git config user.email "student@aiops.lab"
git config user.name "AIOps Student"
mkdir -p inventory/group_vars/all playbooks roles rulebooks eda
cat <<'EOF' > .gitignore
*.retry
.cache/
eda.log
__pycache__/
EOF
cat <<'EOF' > requirements.yml
---
collections:
  - name: community.docker
    version: ">=3.10.0,<4.0.0"
  - name: ansible.eda
    version: ">=1.4.7,<2.0.0"
EOF
GOT=0
for i in 1 2 3; do ansible-galaxy collection install -r requirements.yml && { GOT=1; break; }; echo "galaxy retry $i"; sleep 5; done
gal_git() { # gal_git org/repo ref...
  local repo="$1"; shift
  local ref spec
  for ref in "$@"; do
    spec="git+https://github.com/$repo.git"; [ -n "$ref" ] && spec="$spec,$ref"
    ansible-galaxy collection install "$spec" --force && return 0
  done
  return 1
}
if ! ansible-galaxy collection list 2>/dev/null | grep -q 'community.docker'; then
  echo "Galaxy unavailable for community.docker, trying GitHub"
  gal_git ansible-collections/community.docker 3.13.1 3.13.0 3.12.2 ""
fi
if ! ansible-galaxy collection list 2>/dev/null | grep -q 'ansible.eda'; then
  echo "Galaxy unavailable for ansible.eda, trying GitHub"
  gal_git ansible/event-driven-ansible 1.4.9 1.4.8 1.4.7 ""
fi
ansible-galaxy collection list 2>/dev/null | grep -E 'community.docker|ansible.eda'
ansible-galaxy collection list 2>/dev/null | grep -q 'community.docker' || fatal "community.docker collection missing"
ansible-galaxy collection list 2>/dev/null | grep -q 'ansible.eda' || fatal "ansible.eda collection missing"

cat <<'EOF' > ansible.cfg
[defaults]
inventory = inventory
roles_path = roles
vault_password_file = ~/.ansible/vault_pass_aiops
forks = 10
retry_files_enabled = False

[inventory]
enable_plugins = community.docker.docker_containers, auto, yaml, ini

[ssh_connection]
pipelining = True
EOF
export ANSIBLE_CONFIG=$HOME/aiops-ansible2/ansible.cfg
cat <<'EOF' > inventory/aiops.docker.yml
---
plugin: community.docker.docker_containers
docker_host: unix:///var/run/docker.sock
connection_type: ssh
verbose_output: true
strict: false
keyed_groups:
  - prefix: role
    key: docker_config.Labels['com.aiops.role']
  - prefix: env
    key: docker_config.Labels['com.aiops.env']
filters:
  - include: >-
      docker_config.Labels['com.aiops.lab'] | default('') == 'ansible2'
  - exclude: true
EOF
cat <<'EOF' > inventory/group_vars/all/connection.yml
---
ansible_user: ansible
ansible_ssh_private_key_file: ~/.ssh/aiops_lab
ansible_ssh_common_args: "-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR"
ansible_python_interpreter: /usr/bin/python3
EOF
# vault password must exist before anything reads group_vars with vault files; create now
openssl rand -base64 32 > ~/.ansible/vault_pass_aiops
chmod 600 ~/.ansible/vault_pass_aiops
ansible-inventory --graph
ansible-inventory --host web1 | jq '{ansible_ssh_host, ansible_ssh_port, ansible_user, docker_name}'
# Step 2.7: the label filter keeps an unrelated container out of the fleet
docker run -d --name intruder ubuntu:22.04 sleep 120 >/dev/null
INTR=$(ansible-inventory --graph | grep -c intruder)
docker rm -f intruder >/dev/null 2>&1
echo "intruder appearances in inventory: $INTR"
chk "Task 2: intruder container filtered out" '[ "'"$INTR"'" = "0" ]'
ansible all -m ping -o || { sleep 5; ansible all -m ping -o; }
ansible role_web -b -m command -a 'id -un' -o
chk "Task 2: role_web has 2 hosts" '[ "$(ansible-inventory --graph role_web | grep -c -- "--web")" -eq 2 ]'
chk "Task 2: role_db has db1" 'ansible-inventory --graph role_db | grep -q db1'
chk "Task 2: ping all" 'ansible all -m ping -o'
git add -A && git commit -qm "Fleet, dynamic inventory" && git log --oneline | head -1

# ---------------------------------------------------------------- Task 3
section "Task 3: webapp role"
ansible-galaxy role init webapp --init-path roles
rm -rf roles/webapp/tests roles/webapp/vars roles/webapp/files
find roles/webapp -type f | sort
cat <<'EOF' > roles/webapp/meta/main.yml
---
galaxy_info:
  namespace: aiops
  role_name: webapp
  author: AIOps Platform Team
  description: Deploys the nginx-based AIOps demo web application with a token-protected API.
  license: MIT
  min_ansible_version: "2.16"
  platforms:
    - name: Ubuntu
      versions:
        - jammy
  galaxy_tags:
    - nginx
    - aiops
dependencies: []
EOF
cat <<'EOF' > roles/webapp/defaults/main.yml
---
webapp_packages:
  - nginx
webapp_port: 8080
webapp_version: "1.0.0"
webapp_conf_path: /etc/nginx/sites-available/webapp.conf
# Placeholder only. Real value must come from Vault (see group_vars).
webapp_api_token: "change-me-in-vault"
# Molecule sets this to true; production runs must supply a real token.
webapp_allow_placeholder_token: false
EOF
cat <<'EOF' > roles/webapp/handlers/main.yml
---
- name: Reload nginx
  ansible.builtin.service:
    name: nginx
    state: reloaded
EOF
cat <<'EOF' > roles/webapp/tasks/main.yml
---
- name: Refuse to deploy with the placeholder API token
  ansible.builtin.assert:
    that:
      - webapp_allow_placeholder_token or webapp_api_token != 'change-me-in-vault'
      - webapp_api_token | length >= 16
    fail_msg: "webapp_api_token is missing or too short. Provide it via Ansible Vault."
    quiet: true
  no_log: true

- name: Install web packages
  ansible.builtin.apt:
    name: "{{ webapp_packages }}"
    state: present
    update_cache: true
    cache_valid_time: 3600

- name: Deploy nginx site configuration
  ansible.builtin.template:
    src: webapp.conf.j2
    dest: "{{ webapp_conf_path }}"
    owner: root
    group: root
    mode: "0640"
  no_log: true
  notify: Reload nginx

- name: Enable webapp site
  ansible.builtin.file:
    src: "{{ webapp_conf_path }}"
    dest: /etc/nginx/sites-enabled/webapp.conf
    state: link
  notify: Reload nginx

- name: Disable default nginx site
  ansible.builtin.file:
    path: /etc/nginx/sites-enabled/default
    state: absent
  notify: Reload nginx

- name: Validate nginx configuration
  ansible.builtin.command: nginx -t
  changed_when: false

- name: Ensure nginx is running
  ansible.builtin.service:
    name: nginx
    state: started
EOF
mkdir -p roles/webapp/templates
cat <<'EOF' > roles/webapp/templates/webapp.conf.j2
# {{ ansible_managed }}
server {
    listen {{ webapp_port }} default_server;
    server_name _;

    location = /health {
        default_type application/json;
        return 200 '{"status":"ok","host":"{{ inventory_hostname }}","version":"{{ webapp_version }}"}';
    }

    location = /api/info {
        default_type application/json;
        if ($http_x_api_token != "{{ webapp_api_token }}") {
            return 401 '{"error":"unauthorized"}';
        }
        return 200 '{"host":"{{ inventory_hostname }}","version":"{{ webapp_version }}","env":"{{ webapp_env | default("lab") }}"}';
    }
}
EOF
cat <<'EOF' > roles/webapp/README.md
# aiops.webapp

Deploys nginx serving `/health` (public) and `/api/info` (requires `X-Api-Token`) on `webapp_port`.

| Variable | Default | Notes |
|---|---|---|
| webapp_port | 8080 | Listen port |
| webapp_version | 1.0.0 | Reported in JSON |
| webapp_api_token | placeholder | MUST come from Vault |
| webapp_allow_placeholder_token | false | true only in tests |
EOF
chk "Task 3: role structure present" 'test -f roles/webapp/tasks/main.yml -a -f roles/webapp/templates/webapp.conf.j2 -a -f roles/webapp/handlers/main.yml'
chk "Task 3: template checks the token header" '[ "$(grep -c http_x_api_token roles/webapp/templates/webapp.conf.j2)" -eq 1 ]'

# ---------------------------------------------------------------- Task 4
section "Task 4: Vault and site playbook"
mkdir -p inventory/group_vars/role_web inventory/group_vars/role_db
cat <<'EOF' > inventory/group_vars/role_web/vars.yml
---
webapp_version: "1.4.2"
webapp_env: "prod"
webapp_api_token: "{{ vault_webapp_api_token }}"
EOF
TOKEN=$(openssl rand -hex 16)
cat <<EOF > inventory/group_vars/role_web/vault.yml
---
vault_webapp_api_token: "${TOKEN}"
EOF
unset TOKEN
ansible-vault encrypt inventory/group_vars/role_web/vault.yml
head -1 inventory/group_vars/role_web/vault.yml
echo "---" > inventory/group_vars/role_db/vars.yml
echo "db_admin_user: dbadmin" >> inventory/group_vars/role_db/vars.yml
ansible-vault encrypt_string 'S3cr3t-Db-Pass-2024' --name 'db_admin_password' >> inventory/group_vars/role_db/vars.yml
head -5 inventory/group_vars/role_db/vars.yml
cat <<'EOF' > playbooks/site.yml
---
- name: Baseline for all managed hosts
  hosts: all
  become: true
  tasks:
    - name: Deploy message of the day
      ansible.builtin.copy:
        content: "Managed by Ansible - AIOps platform team. Manual changes will be overwritten.\n"
        dest: /etc/motd
        owner: root
        group: root
        mode: "0644"

- name: Deploy the web application
  hosts: role_web
  become: true
  roles:
    - role: webapp
EOF
ansible-playbook --syntax-check playbooks/site.yml || fatal "site.yml syntax check failed"
ansible-playbook playbooks/site.yml 2>&1 | tee /tmp/site1.out | tail -8
grep -q 'failed=0' /tmp/site1.out && ! grep -qE 'failed=[1-9]|unreachable=[1-9]' /tmp/site1.out || { tail -40 /tmp/site1.out; fatal "first site.yml run failed"; }
echo "--- second run (idempotence) ---"
ansible-playbook playbooks/site.yml 2>&1 | tee /tmp/site2.out | tail -5
chk "Task 4: second run changed=0" '! grep -E "^(web|db)" /tmp/site2.out | grep -q "changed=[1-9]"'
VTOKEN=$(ansible-vault view inventory/group_vars/role_web/vault.yml | awk -F'"' '/vault_webapp_api_token/{print $2}')
curl -s http://127.0.0.1:8081/health; echo
curl -s -o /dev/null -w '%{http_code}\n' http://127.0.0.1:8082/api/info
curl -s -H "X-Api-Token: ${VTOKEN}" http://127.0.0.1:8082/api/info; echo
ansible db1 -m debug -a 'var=db_admin_password'
ansible web1 -b -m stat -a 'path=/etc/nginx/sites-available/webapp.conf' | grep -E '"mode"'
chk "Task 4: health endpoint web1" 'curl -fs http://127.0.0.1:8081/health | grep -q "\"status\":\"ok\""'
chk "Task 4: api rejects missing token" '[ "$(curl -s -o /dev/null -w "%{http_code}" http://127.0.0.1:8082/api/info)" = 401 ]'
chk "Task 4: api accepts vault token" 'curl -fs -H "X-Api-Token: '"$VTOKEN"'" http://127.0.0.1:8082/api/info | grep -q prod'
chk "Task 4: db secret decrypts" 'ansible db1 -m debug -a var=db_admin_password | grep -q S3cr3t'
unset VTOKEN
git add -A && git commit -qm "webapp role, vault, site playbook"
git show HEAD:inventory/group_vars/role_web/vault.yml | head -1

# ---------------------------------------------------------------- Task 5
section "Task 5: ansible-lint"
cat <<'EOF' > .ansible-lint
---
profile: production
exclude_paths:
  - .cache/
  - inventory/group_vars/role_web/vault.yml
  - rulebooks/
  - eda/
EOF
cat <<'EOF' > playbooks/legacy.yml
---
- name: Maintenance window preparation for web nodes
  hosts: role_web
  become: true
  tasks:
    - name: Write maintenance marker
      ansible.builtin.copy:
        content: "maintenance window\n"
        dest: /tmp/maint.txt
        owner: root
        group: root
        mode: "0644"

    - name: Set SSH pre-login banner
      ansible.builtin.copy:
        content: "AIOps managed\n"
        dest: /etc/issue.net
        owner: root
        group: root
        mode: "0644"

    - name: Ensure curl is installed
      ansible.builtin.apt:
        name: curl
        state: present

    - name: Reload nginx
      ansible.builtin.service:
        name: nginx
        state: reloaded
EOF
ansible-lint playbooks/ roles/ 2>&1 | tail -25
chk "Task 5: ansible-lint production passes" 'ansible-lint playbooks/ roles/'
ansible-playbook playbooks/legacy.yml | tail -4
git add -A && git commit -qm "Lint config, fixed legacy playbook"

# ---------------------------------------------------------------- Task 6
section "Task 6: Molecule scenario"
mkdir -p roles/webapp/molecule/default
cat <<'EOF' > roles/webapp/molecule/default/molecule.yml
---
driver:
  name: docker
platforms:
  - name: instance
    image: ubuntu:22.04
    pre_build_image: false
    command: sleep infinity
provisioner:
  name: ansible
  inventory:
    host_vars:
      instance:
        ansible_python_interpreter: /usr/bin/python3
verifier:
  name: ansible
scenario:
  test_sequence:
    - destroy
    - syntax
    - create
    - converge
    - idempotence
    - verify
    - destroy
EOF
cat <<'EOF' > roles/webapp/molecule/default/converge.yml
---
- name: Converge
  hosts: all
  become: true
  vars:
    webapp_allow_placeholder_token: true
    webapp_version: "9.9.9-test"
  tasks:
    - name: Apply the role under test
      ansible.builtin.include_role:
        name: "{{ lookup('ansible.builtin.env', 'MOLECULE_PROJECT_DIRECTORY') | basename }}"
EOF
cat <<'EOF' > roles/webapp/molecule/default/verify.yml
---
- name: Verify
  hosts: all
  become: true
  gather_facts: false
  tasks:
    - name: Query health endpoint
      ansible.builtin.uri:
        url: http://127.0.0.1:8080/health
        return_content: true
      register: health

    - name: Assert health payload
      ansible.builtin.assert:
        that:
          - health.json.status == "ok"
          - health.json.version == "9.9.9-test"

    - name: API rejects missing token
      ansible.builtin.uri:
        url: http://127.0.0.1:8080/api/info
        status_code: 401

    - name: API accepts valid token
      ansible.builtin.uri:
        url: http://127.0.0.1:8080/api/info
        headers:
          X-Api-Token: change-me-in-vault
        return_content: true
      register: info

    - name: Assert API payload
      ansible.builtin.assert:
        that:
          - info.json.host == "instance"

    - name: Stat site configuration
      ansible.builtin.stat:
        path: /etc/nginx/sites-available/webapp.conf
      register: conf

    - name: Assert restrictive permissions on secret-bearing config
      ansible.builtin.assert:
        that:
          - conf.stat.mode == "0640"
EOF
cd roles/webapp || fatal "cd roles/webapp failed"
for attempt in 1 2; do
  env -u ANSIBLE_CONFIG molecule test > /tmp/molecule.out 2>&1
  grep -q "Verifier completed successfully" /tmp/molecule.out && break
  echo "molecule attempt $attempt did not finish cleanly; last lines:"; tail -25 /tmp/molecule.out
  env -u ANSIBLE_CONFIG molecule destroy >/dev/null 2>&1; sleep 5
done
grep -E "INFO.*(Running|Idempotence|Verifier)|PLAY RECAP|instance *:" /tmp/molecule.out | tail -20
cd ~/aiops-ansible2
chk "Task 6: idempotence completed" 'grep -q "Idempotence completed successfully" /tmp/molecule.out'
chk "Task 6: verifier completed" 'grep -q "Verifier completed successfully" /tmp/molecule.out'
chk "Task 6: instance container destroyed" '[ "$(docker ps -a --filter name=instance --format "{{.Names}}" | wc -l)" -eq 0 ]'
chk "Task 6: lint still passes with molecule files" 'ansible-lint playbooks/ roles/'
git add -A && git commit -qm "Molecule scenario for webapp"

# ---------------------------------------------------------------- Task 7
section "Task 7: Alertmanager + ansible-rulebook"
cat <<'EOF' > eda/alertmanager.yml
route:
  receiver: eda
  group_by: ["alertname", "instance"]
  group_wait: 5s
  group_interval: 10s
  repeat_interval: 1h
receivers:
  - name: eda
    webhook_configs:
      - url: http://host.docker.internal:5000/endpoint
        send_resolved: true
EOF
cat <<'EOF' > eda/compose.yml
name: aiops-eda
services:
  alertmanager:
    image: prom/alertmanager:v0.27.0
    container_name: alertmanager
    command:
      - --config.file=/etc/alertmanager/alertmanager.yml
      - --storage.path=/alertmanager
    ports:
      - "127.0.0.1:9093:9093"
    extra_hosts:
      - "host.docker.internal:host-gateway"
    volumes:
      - ./alertmanager.yml:/etc/alertmanager/alertmanager.yml:ro
EOF
UP=0
for i in 1 2 3; do docker compose -f eda/compose.yml up -d && { UP=1; break; }; echo "alertmanager retry $i"; sleep 10; done
[ "$UP" = 1 ] || fatal "alertmanager failed to start"
for i in $(seq 1 30); do curl -fs http://127.0.0.1:9093/api/v2/status | grep -q ready && break; sleep 2; done
curl -s http://127.0.0.1:9093/api/v2/status | jq -r '.cluster.status, .versionInfo.version'
cat <<'EOF' > playbooks/remediate.yml
---
- name: Remediate webapp outage
  hosts: "{{ ansible_eda.event.alert.labels.instance | default('role_web') }}"
  become: true
  gather_facts: false
  tasks:
    - name: Show triggering alert
      ansible.builtin.debug:
        msg: >-
          Remediating {{ inventory_hostname }} for alert
          {{ ansible_eda.event.alert.labels.alertname | default('manual-run') }}

    - name: Validate nginx configuration before restart
      ansible.builtin.command: nginx -t
      changed_when: false

    - name: Ensure nginx is started
      ansible.builtin.service:
        name: nginx
        state: started

    - name: Wait until health endpoint answers
      ansible.builtin.uri:
        url: http://127.0.0.1:8080/health
        status_code: 200
      register: health
      retries: 5
      delay: 2
      until: health.status == 200

    - name: Record remediation in local audit file
      ansible.builtin.lineinfile:
        path: /var/log/aiops-remediation.log
        line: "{{ now(utc=true).isoformat() }} nginx remediated by EDA"
        create: true
        owner: root
        group: root
        mode: "0644"
EOF
ansible-lint playbooks/remediate.yml 2>&1 | tail -3
ansible-playbook playbooks/remediate.yml --limit web2 | tail -3
cat <<'EOF' > rulebooks/webapp-remediation.yml
---
- name: Webapp self-healing from Alertmanager
  hosts: all
  sources:
    - ansible.eda.alertmanager:
        host: 0.0.0.0
        port: 5000
        data_alerts_path: alerts
        data_host_path: labels.instance
  rules:
    - name: Restart webapp when WebappDown fires
      condition: event.alert.labels.alertname == "WebappDown" and event.alert.status == "firing"
      action:
        run_playbook:
          name: playbooks/remediate.yml

    - name: Log resolved alerts
      condition: event.alert.status == "resolved"
      action:
        debug:
          msg: "RESOLVED {{ event.alert.labels.alertname }} on {{ event.alert.labels.instance }}"
EOF
export ANSIBLE_CONFIG=$HOME/aiops-ansible2/ansible.cfg
setsid nohup ansible-rulebook --rulebook rulebooks/webapp-remediation.yml \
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

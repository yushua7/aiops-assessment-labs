#!/usr/bin/env bash
unset http_proxy https_proxy HTTP_PROXY HTTPS_PROXY ALL_PROXY all_proxy
export NO_PROXY=localhost,127.0.0.1 no_proxy=localhost,127.0.0.1
export DEBIAN_FRONTEND=noninteractive
export ANSIBLE_NOCOLOR=1 NO_COLOR=1 VAGRANT_CHECKPOINT_DISABLE=1
log(){ echo; echo "=== $* ==="; }
retry(){ local n=$1 i; shift; for i in $(seq 1 "$n"); do "$@" && return 0; echo "retry $i/$n: $*"; sleep 5; done; return 1; }

log "Setup: host resources"
lsb_release -ds
nproc
free -h | awk 'NR<=2'
df -h / | tail -1
if [ "$(swapon --show --noheadings | wc -l)" -eq 0 ]; then
  sudo fallocate -l 4G /swapfile && sudo chmod 600 /swapfile && sudo mkswap /swapfile >/dev/null && sudo swapon /swapfile
fi

log "Setup: base packages and Docker (Docker is preinstalled - do NOT install docker.io)"
retry 5 sudo apt-get -o DPkg::Lock::Timeout=300 update -qq
retry 3 sudo apt-get -o DPkg::Lock::Timeout=300 install -y -qq ca-certificates curl gnupg lsb-release jq python3-venv python3-pip
if ! command -v docker >/dev/null 2>&1; then
  retry 3 sudo apt-get -o DPkg::Lock::Timeout=300 install -y -qq docker.io
fi
sudo systemctl enable --now docker 2>&1 | tail -1
sudo chmod 666 /var/run/docker.sock
docker --version
docker run --rm hello-world | grep "Hello from Docker"

log "Setup: clean up any earlier attempt"
docker rm -f web1 web2 web3 lb sandbox probe >/dev/null 2>&1
for n in $(docker network ls --format '{{.Name}}' | grep '^vagrant_network'); do docker network rm "$n" >/dev/null 2>&1; done
rm -rf ~/vagrant2-lab
vagrant global-status --prune >/dev/null 2>&1

log "Setup: pinned Vagrant release"
if ! vagrant --version 2>/dev/null | grep -q 'Vagrant 2\.4\.'; then
  curl -fsSL https://apt.releases.hashicorp.com/gpg | sudo gpg --dearmor --yes -o /usr/share/keyrings/hashicorp-archive-keyring.gpg
  echo "deb [arch=$(dpkg --print-architecture) signed-by=/usr/share/keyrings/hashicorp-archive-keyring.gpg] https://apt.releases.hashicorp.com $(lsb_release -cs) main" \
    | sudo tee /etc/apt/sources.list.d/hashicorp.list
  retry 5 sudo apt-get -o DPkg::Lock::Timeout=300 update -qq
  apt-cache madison vagrant | head -5
  VV=$(apt-cache madison vagrant | awk '{print $3}' | grep -m1 '^2\.4\.3')
  [ -z "$VV" ] && VV=$(apt-cache madison vagrant | awk '{print $3}' | grep -m1 '^2\.4\.')
  echo "installing vagrant=$VV"
  retry 3 sudo apt-get -o DPkg::Lock::Timeout=300 install -y -qq "vagrant=$VV"
  sudo apt-mark hold vagrant
fi
vagrant --version

log "Setup: lab workspace and Ansible virtual environment"
mkdir -p ~/vagrant2-lab
python3 -m venv ~/vagrant2-lab/.venv
source ~/vagrant2-lab/.venv/bin/activate
python -m pip install -q --upgrade pip
retry 3 pip install -q "ansible-core==2.15.12"
ansible --version | head -1
# ansible-core 2.15 officially supports controller Python 3.9-3.11; prove it works on this host
if ! ansible localhost -c local -m ansible.builtin.ping 2>&1 | grep -q SUCCESS; then
  echo "ansible 2.15 does not run on the system python - building the venv with Python 3.11 via uv"
  deactivate
  python3 -m venv ~/vagrant2-lab/uvtool && ~/vagrant2-lab/uvtool/bin/pip install -q uv
  rm -rf ~/vagrant2-lab/.venv
  ~/vagrant2-lab/uvtool/bin/uv venv --python 3.11 ~/vagrant2-lab/.venv
  source ~/vagrant2-lab/.venv/bin/activate
  ~/vagrant2-lab/uvtool/bin/uv pip install -q --python ~/vagrant2-lab/.venv/bin/python "ansible-core==2.15.12"
  ansible --version | head -1
  ansible localhost -c local -m ansible.builtin.ping 2>&1 | tail -3
fi
cat <<'EOF' > ~/vagrant2-lab/env.sh
# Source this in every new shell:  source ~/vagrant2-lab/env.sh
source "$HOME/vagrant2-lab/.venv/bin/activate"
# The Docker provider is never auto-selected by Vagrant; make it the default.
export VAGRANT_DEFAULT_PROVIDER=docker
EOF
source ~/vagrant2-lab/env.sh
echo "provider=$VAGRANT_DEFAULT_PROVIDER ansible=$(command -v ansible-playbook)"

log "Task 1: base image that honours the Vagrant box contract"
mkdir -p ~/vagrant2-lab/{keys,base}
ssh-keygen -q -t ed25519 -N '' -C 'vagrant2-lab' -f ~/vagrant2-lab/keys/vagrant_lab_key
cp ~/vagrant2-lab/keys/vagrant_lab_key.pub ~/vagrant2-lab/base/
ls -l ~/vagrant2-lab/keys
cat <<'EOF' > ~/vagrant2-lab/base/Dockerfile
# Base "box" for the Vagrant Docker provider.
# Contract: vagrant user, passwordless sudo, sshd, authorised key, python3.
FROM ubuntu:22.04

ARG UID=1000
ARG GID=1000
ENV DEBIAN_FRONTEND=noninteractive

RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      openssh-server sudo python3 python3-apt ca-certificates \
      iproute2 iputils-ping curl procps less \
 && rm -rf /var/lib/apt/lists/*

# vagrant user with the SAME uid/gid as the host user (sane /vagrant ownership)
RUN groupadd -g "${GID}" vagrant \
 && useradd -m -u "${UID}" -g "${GID}" -s /bin/bash vagrant \
 && echo 'vagrant ALL=(ALL) NOPASSWD:ALL' > /etc/sudoers.d/vagrant \
 && chmod 0440 /etc/sudoers.d/vagrant

COPY vagrant_lab_key.pub /home/vagrant/.ssh/authorized_keys
RUN chmod 700 /home/vagrant/.ssh \
 && chmod 600 /home/vagrant/.ssh/authorized_keys \
 && chown -R vagrant:vagrant /home/vagrant/.ssh \
 && sed -i 's/^#\?PasswordAuthentication.*/PasswordAuthentication no/' /etc/ssh/sshd_config \
 && mkdir -p /run/sshd \
 && rm -f /etc/ssh/ssh_host_*

EXPOSE 22
# Generate unique host keys per container at first start, then run sshd as PID 1
CMD ["/bin/sh", "-c", "ssh-keygen -A && exec /usr/sbin/sshd -D -e"]
EOF
cd ~/vagrant2-lab
retry 3 docker build -q -t aiops/vagrant-base:22.04 --build-arg UID="$(id -u)" --build-arg GID="$(id -g)" base/
docker image ls aiops/vagrant-base
docker run -d --name probe -p 127.0.0.1:2299:22 aiops/vagrant-base:22.04
sleep 4
ssh -i ~/vagrant2-lab/keys/vagrant_lab_key -p 2299 \
    -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR \
    vagrant@127.0.0.1 'id; sudo -n true && echo SUDO_OK; python3 --version' < /dev/null
docker rm -f probe
vagrant plugin list
vagrant up --help | grep -A1 -- '--provider'
docker image inspect aiops/vagrant-base:22.04 --format '{{.Config.Cmd}}'
docker run --rm aiops/vagrant-base:22.04 id vagrant

log "Task 2: single-machine lifecycle"
mkdir -p ~/vagrant2-lab/sandbox && cd ~/vagrant2-lab/sandbox
cat <<'EOF' > Vagrantfile
# -*- mode: ruby -*-
# Sandbox: one machine, Docker provider, custom key.
ENV["VAGRANT_DEFAULT_PROVIDER"] ||= "docker"
lab_root = File.dirname(File.expand_path(__FILE__))

Vagrant.configure("2") do |config|
  config.ssh.username         = "vagrant"
  config.ssh.private_key_path = File.expand_path(File.join(lab_root, "..", "keys", "vagrant_lab_key"))
  config.ssh.insert_key       = false   # keep our key; do not replace it on first boot

  config.vm.define "sandbox" do |sb|
    sb.vm.hostname = "sandbox"
    sb.vm.provider "docker" do |d|
      d.image           = "aiops/vagrant-base:22.04"
      d.name            = "sandbox"
      d.has_ssh         = true   # Vagrant waits for SSH and enables ssh/provisioners
      d.remains_running = true   # fail 'up' if the container exits
    end
  end
end
EOF
vagrant validate
vagrant up
vagrant status
docker ps --filter name=sandbox --format '{{.Names}}  {{.Image}}  {{.Ports}}'
vagrant ssh-config
vagrant ssh -c 'hostname; whoami; touch /vagrant/hello-from-guest.txt'
ls -ln ~/vagrant2-lab/sandbox/hello-from-guest.txt
vagrant halt
vagrant status | grep sandbox
vagrant up
vagrant status | grep sandbox
vagrant destroy -f
docker ps -a --filter name=sandbox --format '{{.Names}}' | wc -l
vagrant snapshot list 2>&1 | head -3
vagrant status --machine-readable | grep ',state,'
test -f hello-from-guest.txt && echo "synced folder OK"

log "Task 3: data-driven multi-machine Vagrantfile"
mkdir -p ~/vagrant2-lab/platform && cd ~/vagrant2-lab/platform
cat <<'EOF' > nodes.yml
# Single source of truth for the lab topology.
defaults:
  image: aiops/vagrant-base:22.04
  network_prefix: "172.30.50"
  memory: 256m
nodes:
  - name: web1
    role: web
    ip_suffix: 11
    ssh_port: 2211
  - name: web2
    role: web
    ip_suffix: 12
    ssh_port: 2212
  - name: lb
    role: lb
    ip_suffix: 10
    ssh_port: 2210
    memory: 192m
    forwarded_ports:
      - guest: 80
        host: 8080
EOF
cat <<'EOF' > Vagrantfile
# -*- mode: ruby -*-
# vi: set ft=ruby :
require "yaml"
ENV["VAGRANT_DEFAULT_PROVIDER"] ||= "docker"

lab_root = File.dirname(File.expand_path(__FILE__))
settings = YAML.load_file(File.join(lab_root, "nodes.yml"))
defaults = settings.fetch("defaults")
nodes    = settings.fetch("nodes")
prefix   = defaults.fetch("network_prefix")
key_path = File.expand_path(File.join(lab_root, "..", "keys", "vagrant_lab_key"))

node_ip = ->(n) { "#{prefix}.#{n.fetch('ip_suffix')}" }

Vagrant.configure("2") do |config|
  config.ssh.username         = "vagrant"
  config.ssh.private_key_path = key_path
  config.ssh.insert_key       = false

  nodes.each do |n|
    config.vm.define n.fetch("name") do |node|
      node.vm.hostname = n["name"]
      node.vm.network "private_network", ip: node_ip.call(n), netmask: 24
      node.vm.network "forwarded_port", id: "ssh", guest: 22, host: n.fetch("ssh_port"),
                      host_ip: "127.0.0.1", auto_correct: true
      (n["forwarded_ports"] || []).each do |fp|
        node.vm.network "forwarded_port", guest: fp["guest"], host: fp["host"], host_ip: "127.0.0.1"
      end
      node.vm.provider "docker" do |d|
        d.image           = defaults.fetch("image")
        d.name            = n["name"]
        d.has_ssh         = true
        d.remains_running = true
        d.create_args     = ["--memory", n.fetch("memory", defaults.fetch("memory"))]
      end
    end
  end
end
EOF
vagrant validate
vagrant status
vagrant up
docker network ls --format '{{.Name}}' | grep vagrant_network
docker inspect -f '{{.Name}} {{range $k,$v := .NetworkSettings.Networks}}{{$k}}={{$v.IPAddress}} {{end}} mem={{.HostConfig.Memory}}' web1 web2 lb
vagrant ssh-config web2 | grep -E 'HostName|Port'
vagrant status --machine-readable | grep ',state,'
vagrant ssh web1 -c 'ping -c1 -W2 172.30.50.10 | grep "1 received"; ping -c1 -W2 172.30.50.12 | grep "1 received"'

log "Task 4: shell provisioners"
cd ~/vagrant2-lab/platform
mkdir -p scripts
cat <<'EOF' > scripts/bootstrap.sh
#!/usr/bin/env bash
# bootstrap.sh <role>   (env: LAB_ENV)  - runs as root inside the guest
set -euo pipefail
ROLE="${1:?usage: bootstrap.sh <role>}"
export DEBIAN_FRONTEND=noninteractive
echo "[bootstrap] $(hostname) role=${ROLE} env=${LAB_ENV:-unset}"
apt-get update -qq
apt-get install -y -qq jq tzdata >/dev/null
mkdir -p /etc/aiops
cat > /etc/aiops/node.env <<NODEENV
NODE_NAME=$(hostname)
NODE_ROLE=${ROLE}
LAB_ENV=${LAB_ENV:-unset}
PROVISIONED_AT=$(date -u +%Y-%m-%dT%H:%M:%SZ)
NODEENV
echo "[bootstrap] wrote /etc/aiops/node.env"
EOF

cat <<'EOF' > scripts/diag.sh
#!/usr/bin/env bash
# diag.sh <peer-ip>...  - on-demand diagnostics, run with --provision-with diag
echo "== $(hostname) interfaces =="
ip -brief address | grep -v '^lo'
echo "== listening TCP sockets =="
ss -ltn | awk 'NR>1 {print $4}'
echo "== peer reachability =="
for ip in "$@"; do
  if ping -c1 -W2 "$ip" >/dev/null 2>&1; then echo "$ip reachable"; else echo "$ip UNREACHABLE"; fi
done
EOF
chmod +x scripts/*.sh
cat <<'EOF' > Vagrantfile
# -*- mode: ruby -*-
# vi: set ft=ruby :
require "yaml"
ENV["VAGRANT_DEFAULT_PROVIDER"] ||= "docker"

lab_root = File.dirname(File.expand_path(__FILE__))
settings = YAML.load_file(File.join(lab_root, "nodes.yml"))
defaults = settings.fetch("defaults")
nodes    = settings.fetch("nodes")
prefix   = defaults.fetch("network_prefix")
key_path = File.expand_path(File.join(lab_root, "..", "keys", "vagrant_lab_key"))
lab_env  = ENV.fetch("LAB_ENV", "dev")

node_ip = ->(n) { "#{prefix}.#{n.fetch('ip_suffix')}" }
all_ips = nodes.map { |m| node_ip.call(m) }

Vagrant.configure("2") do |config|
  config.ssh.username         = "vagrant"
  config.ssh.private_key_path = key_path
  config.ssh.insert_key       = false

  nodes.each do |n|
    config.vm.define n.fetch("name") do |node|
      node.vm.hostname = n["name"]
      node.vm.network "private_network", ip: node_ip.call(n), netmask: 24
      node.vm.network "forwarded_port", id: "ssh", guest: 22, host: n.fetch("ssh_port"),
                      host_ip: "127.0.0.1", auto_correct: true
      (n["forwarded_ports"] || []).each do |fp|
        node.vm.network "forwarded_port", guest: fp["guest"], host: fp["host"], host_ip: "127.0.0.1"
      end
      node.vm.provider "docker" do |d|
        d.image           = defaults.fetch("image")
        d.name            = n["name"]
        d.has_ssh         = true
        d.remains_running = true
        d.create_args     = ["--memory", n.fetch("memory", defaults.fetch("memory"))]
      end

      # --- Provisioners (executed in the order defined) ---
      node.vm.provision "bootstrap", type: "shell",
        path: "scripts/bootstrap.sh", args: [n["role"]], env: { "LAB_ENV" => lab_env }

      node.vm.provision "facts", type: "shell", run: "always",
        inline: 'echo "[facts] $(hostname) $(grep -h -E "^(NODE_ROLE|LAB_ENV)=" /etc/aiops/node.env 2>/dev/null | tr "\n" " ")uptime=$(cut -d. -f1 /proc/uptime)s"'

      node.vm.provision "diag", type: "shell", run: "never",
        path: "scripts/diag.sh", args: all_ips
    end
  end
end
EOF
vagrant validate
vagrant provision
vagrant provision web1 --provision-with diag
LAB_ENV=staging vagrant provision web2 --provision-with bootstrap,facts
vagrant ssh web2 -c 'cat /etc/aiops/node.env'
vagrant provision web2 --provision-with bootstrap
for m in web1 web2 lb; do vagrant ssh $m -c 'grep -E "NODE_ROLE|LAB_ENV" /etc/aiops/node.env | tr "\n" " "; echo'; done

log "Task 5: Ansible provisioner"
cd ~/vagrant2-lab/platform
mkdir -p ansible/{templates,group_vars,host_vars}
cat <<'EOF' > ansible/group_vars/all.yml
---
app_version: "1.0.0"
# Percentage of requests to "/" that a web node answers with HTTP 503 (fault injection).
fault_rate: 0
EOF

cat <<'EOF' > ansible/site.yml
---
- name: Configure web tier
  hosts: web
  become: true
  tasks:
    - name: Install nginx
      ansible.builtin.apt:
        name: nginx
        state: present
        update_cache: true
        cache_valid_time: 3600

    - name: Deploy web site configuration
      ansible.builtin.template:
        src: templates/web-site.conf.j2
        dest: /etc/nginx/sites-available/default
        mode: "0644"
      notify: Validate and reload nginx

    - name: Deploy application page
      ansible.builtin.template:
        src: templates/index.html.j2
        dest: /var/www/html/index.html
        mode: "0644"

    - name: Check whether nginx is running
      ansible.builtin.command: pgrep -x nginx
      register: nginx_running
      changed_when: false
      failed_when: false

    - name: Start nginx if it is not running
      ansible.builtin.command: nginx
      when: nginx_running.rc != 0

  handlers:
    - name: Validate and reload nginx
      ansible.builtin.shell: nginx -t && nginx -s reload

- name: Configure load balancer
  hosts: lb
  become: true
  tasks:
    - name: Install nginx
      ansible.builtin.apt:
        name: nginx
        state: present
        update_cache: true
        cache_valid_time: 3600

    - name: Deploy load balancer configuration
      ansible.builtin.template:
        src: templates/lb-site.conf.j2
        dest: /etc/nginx/sites-available/default
        mode: "0644"
      notify: Validate and reload nginx

    - name: Check whether nginx is running
      ansible.builtin.command: pgrep -x nginx
      register: nginx_running
      changed_when: false
      failed_when: false

    - name: Start nginx if it is not running
      ansible.builtin.command: nginx
      when: nginx_running.rc != 0

  handlers:
    - name: Validate and reload nginx
      ansible.builtin.shell: nginx -t && nginx -s reload
EOF

cat <<'EOF' > ansible/templates/index.html.j2
<!doctype html>
<html><body>
<h1>AIOps demo app {{ app_version }} ({{ lab_env }})</h1>
<p id="node">node={{ inventory_hostname }}</p>
</body></html>
EOF

cat <<'EOF' > ansible/templates/web-site.conf.j2
# Managed by Ansible on {{ inventory_hostname }} - do not edit by hand
log_format aiops_json escape=json '{"time":"$time_iso8601","host":"$hostname","remote":"$remote_addr","method":"$request_method","uri":"$request_uri","status":$status,"rt":$request_time,"rid":"$request_id"}';

{% if fault_rate | int > 0 %}
# FAULT INJECTION ACTIVE: {{ fault_rate }}% of requests to / return 503
split_clients "${request_id}" $aiops_fault {
    {{ fault_rate }}%    1;
    *                    0;
}
{% endif %}

server {
    listen 80 default_server;
    server_name _;
    root /var/www/html;
    index index.html;
    access_log /var/log/nginx/access.json aiops_json;

    location = /health {
        access_log off;
        default_type application/json;
        return 200 '{"status":"ok","node":"{{ inventory_hostname }}","version":"{{ app_version }}"}';
    }

    location / {
{% if fault_rate | int > 0 %}
        if ($aiops_fault) {
            return 503;
        }
{% endif %}
        try_files $uri $uri/ =404;
    }
}
EOF

cat <<'EOF' > ansible/templates/lb-site.conf.j2
# Managed by Ansible on {{ inventory_hostname }} - do not edit by hand
log_format aiops_lb escape=json '{"time":"$time_iso8601","host":"$hostname","status":$status,"upstream":"$upstream_addr","ust":"$upstream_status","rt":$request_time,"rid":"$request_id"}';

upstream web_pool {
{% for backend in web_backends %}
    server {{ backend.ip }}:80 max_fails=3 fail_timeout=10s;  # {{ backend.name }}
{% endfor %}
}

server {
    listen 80 default_server;
    server_name _;
    access_log /var/log/nginx/lb.json aiops_lb;

    location = /lb-health {
        default_type text/plain;
        return 200 "lb ok\n";
    }

    location / {
        proxy_pass http://web_pool;
        proxy_connect_timeout 2s;
        proxy_set_header Host $host;
        proxy_set_header X-Request-ID $request_id;
    }
}
EOF
cat <<'EOF' > Vagrantfile
# -*- mode: ruby -*-
# vi: set ft=ruby :
require "yaml"
ENV["VAGRANT_DEFAULT_PROVIDER"] ||= "docker"

lab_root = File.dirname(File.expand_path(__FILE__))
settings = YAML.load_file(File.join(lab_root, "nodes.yml"))
defaults = settings.fetch("defaults")
nodes    = settings.fetch("nodes")
prefix   = defaults.fetch("network_prefix")
key_path = File.expand_path(File.join(lab_root, "..", "keys", "vagrant_lab_key"))
lab_env  = ENV.fetch("LAB_ENV", "dev")

node_ip      = ->(n) { "#{prefix}.#{n.fetch('ip_suffix')}" }
all_ips      = nodes.map { |m| node_ip.call(m) }
web_nodes    = nodes.select { |m| m["role"] == "web" }
lb_nodes     = nodes.select { |m| m["role"] == "lb" }
web_backends = web_nodes.map { |m| { "name" => m["name"], "ip" => node_ip.call(m) } }

Vagrant.configure("2") do |config|
  config.ssh.username         = "vagrant"
  config.ssh.private_key_path = key_path
  config.ssh.insert_key       = false

  nodes.each do |n|
    config.vm.define n.fetch("name") do |node|
      node.vm.hostname = n["name"]
      node.vm.network "private_network", ip: node_ip.call(n), netmask: 24
      node.vm.network "forwarded_port", id: "ssh", guest: 22, host: n.fetch("ssh_port"),
                      host_ip: "127.0.0.1", auto_correct: true
      (n["forwarded_ports"] || []).each do |fp|
        node.vm.network "forwarded_port", guest: fp["guest"], host: fp["host"], host_ip: "127.0.0.1"
      end
      node.vm.provider "docker" do |d|
        d.image           = defaults.fetch("image")
        d.name            = n["name"]
        d.has_ssh         = true
        d.remains_running = true
        d.create_args     = ["--memory", n.fetch("memory", defaults.fetch("memory"))]
      end

      node.vm.provision "bootstrap", type: "shell",
        path: "scripts/bootstrap.sh", args: [n["role"]], env: { "LAB_ENV" => lab_env }

      node.vm.provision "ansible", type: "ansible" do |a|
        a.playbook           = "ansible/site.yml"
        a.compatibility_mode = "2.0"
        a.groups = {
          "web"      => web_nodes.map { |m| m["name"] },
          "lb"       => lb_nodes.map { |m| m["name"] },
          "all:vars" => { "ansible_python_interpreter" => "/usr/bin/python3" }
        }
        a.extra_vars = { "web_backends" => web_backends, "lab_env" => lab_env }
      end

      # No init system in the container: restart nginx after every up/reload.
      node.vm.provision "ensure-services", type: "shell", run: "always",
        inline: 'if command -v nginx >/dev/null 2>&1; then pgrep -x nginx >/dev/null || nginx; echo "[ensure-services] nginx running on $(hostname)"; fi'

      node.vm.provision "facts", type: "shell", run: "always",
        inline: 'echo "[facts] $(hostname) $(grep -h -E "^(NODE_ROLE|LAB_ENV)=" /etc/aiops/node.env 2>/dev/null | tr "\n" " ")uptime=$(cut -d. -f1 /proc/uptime)s"'

      node.vm.provision "diag", type: "shell", run: "never",
        path: "scripts/diag.sh", args: all_ips
    end
  end
end
EOF
vagrant validate
vagrant provision --provision-with ansible,ensure-services
cat .vagrant/provisioners/ansible/inventory/vagrant_ansible_inventory
vagrant provision web1 --provision-with ansible 2>&1 | grep -E 'web1 +: ok='
vagrant provision lb   --provision-with ansible 2>&1 | grep -E 'lb +: ok='
vagrant ssh lb -c 'grep -A3 "upstream web_pool" /etc/nginx/sites-available/default'
for i in 1 2 3 4; do curl -s http://127.0.0.1:8080/ | grep -o 'node=web[0-9]*'; done
curl -s http://127.0.0.1:8080/lb-health
vagrant ssh web1 -c 'curl -s http://127.0.0.1/health; echo'

log "Task 6: triggers and lifecycle"
cd ~/vagrant2-lab/platform
cat <<'EOF' > scripts/smoke.sh
#!/usr/bin/env bash
# smoke.sh [url] - runs on the HOST; passes when the lb serves >= 2 distinct backends.
set -uo pipefail
URL="${1:-http://127.0.0.1:8080/}"
for attempt in $(seq 1 60); do
  seen=$(for i in 1 2 3 4 5 6; do curl -s --max-time 3 "$URL"; done \
         | grep -o 'node=web[0-9]\+' | sort -u | tr '\n' ' ')
  count=$(echo "$seen" | wc -w)
  if [ "$count" -ge 2 ]; then
    echo "SMOKE PASS: backends seen: ${seen}(attempt ${attempt})"
    exit 0
  fi
  sleep 3
done
echo "SMOKE FAIL: fewer than 2 backends answered via ${URL} (seen: ${seen:-none})"
exit 1
EOF
chmod +x scripts/smoke.sh
./scripts/smoke.sh
cat <<'EOF' > Vagrantfile
# -*- mode: ruby -*-
# vi: set ft=ruby :
require "yaml"
ENV["VAGRANT_DEFAULT_PROVIDER"] ||= "docker"

lab_root = File.dirname(File.expand_path(__FILE__))
settings = YAML.load_file(File.join(lab_root, "nodes.yml"))
defaults = settings.fetch("defaults")
nodes    = settings.fetch("nodes")
prefix   = defaults.fetch("network_prefix")
key_path = File.expand_path(File.join(lab_root, "..", "keys", "vagrant_lab_key"))
lab_env  = ENV.fetch("LAB_ENV", "dev")

node_ip      = ->(n) { "#{prefix}.#{n.fetch('ip_suffix')}" }
all_ips      = nodes.map { |m| node_ip.call(m) }
web_nodes    = nodes.select { |m| m["role"] == "web" }
lb_nodes     = nodes.select { |m| m["role"] == "lb" }
web_backends = web_nodes.map { |m| { "name" => m["name"], "ip" => node_ip.call(m) } }

Vagrant.configure("2") do |config|
  config.ssh.username         = "vagrant"
  config.ssh.private_key_path = key_path
  config.ssh.insert_key       = false

  # Config-level trigger: applies to every machine.
  config.trigger.before :up do |t|
    t.info = "AIOps lab: starting machine (LAB_ENV=#{lab_env})"
  end

  nodes.each do |n|
    config.vm.define n.fetch("name") do |node|
      node.vm.hostname = n["name"]
      node.vm.network "private_network", ip: node_ip.call(n), netmask: 24
      node.vm.network "forwarded_port", id: "ssh", guest: 22, host: n.fetch("ssh_port"),
                      host_ip: "127.0.0.1", auto_correct: true
      (n["forwarded_ports"] || []).each do |fp|
        node.vm.network "forwarded_port", guest: fp["guest"], host: fp["host"], host_ip: "127.0.0.1"
      end
      node.vm.provider "docker" do |d|
        d.image           = defaults.fetch("image")
        d.name            = n["name"]
        d.has_ssh         = true
        d.remains_running = true
        d.create_args     = ["--memory", n.fetch("memory", defaults.fetch("memory"))]
      end

      node.vm.provision "bootstrap", type: "shell",
        path: "scripts/bootstrap.sh", args: [n["role"]], env: { "LAB_ENV" => lab_env }

      node.vm.provision "ansible", type: "ansible" do |a|
        a.playbook           = "ansible/site.yml"
        a.compatibility_mode = "2.0"
        a.groups = {
          "web"      => web_nodes.map { |m| m["name"] },
          "lb"       => lb_nodes.map { |m| m["name"] },
          "all:vars" => { "ansible_python_interpreter" => "/usr/bin/python3" }
        }
        a.extra_vars = { "web_backends" => web_backends, "lab_env" => lab_env }
      end

      node.vm.provision "ensure-services", type: "shell", run: "always",
        inline: 'if command -v nginx >/dev/null 2>&1; then pgrep -x nginx >/dev/null || nginx; echo "[ensure-services] nginx running on $(hostname)"; fi'

      node.vm.provision "facts", type: "shell", run: "always",
        inline: 'echo "[facts] $(hostname) $(grep -h -E "^(NODE_ROLE|LAB_ENV)=" /etc/aiops/node.env 2>/dev/null | tr "\n" " ")uptime=$(cut -d. -f1 /proc/uptime)s"'

      node.vm.provision "diag", type: "shell", run: "never",
        path: "scripts/diag.sh", args: all_ips

      # --- Machine-scoped triggers ---
      if n["role"] == "lb"
        node.trigger.after [:up, :provision] do |t|
          t.name     = "lb-smoke-test"
          t.info     = "Running host-side smoke test against http://127.0.0.1:8080/"
          t.run      = { path: File.join(lab_root, "scripts", "smoke.sh") }
          t.on_error = :continue
        end
      end

      if n["role"] == "web"
        node.trigger.before :destroy do |t|
          t.name       = "archive-logs"
          t.info       = "Archiving nginx access log from #{n['name']} to ./archive/"
          t.run_remote = {
            inline: "mkdir -p /vagrant/archive && sudo cat /var/log/nginx/access.json > /vagrant/archive/#{n['name']}-access-$(date +%Y%m%d%H%M%S).jsonl",
            privileged: false
          }
          t.on_error   = :continue
        end
      end
    end
  end
end
EOF
vagrant validate
vagrant provision lb --provision-with facts
vagrant halt web1
vagrant status web1 | grep web1
for i in 1 2 3 4 5 6; do curl -s --max-time 10 http://127.0.0.1:8080/ | grep -o 'node=web[0-9]*'; done
vagrant up web1
for i in $(seq 1 20); do curl -s -o /dev/null http://127.0.0.1:8080/; done
vagrant destroy -f web2
ls -l archive/
wc -l archive/web2-access-*.jsonl
head -1 archive/web2-access-*.jsonl | jq .
vagrant up web2
vagrant global-status --prune | grep -E 'web1|web2|lb'
ls archive/web2-access-*.jsonl >/dev/null && echo "archive trigger OK"
./scripts/smoke.sh
vagrant status --machine-readable | grep ',state,' | cut -d, -f2,4

log "Task 7: break and fix"
cd ~/vagrant2-lab/platform
echo "--- Fault 1: broken YAML"
cp nodes.yml nodes.yml.bak
sed -i 's/^    ssh_port: 2212/   ssh_port: 2212/' nodes.yml
vagrant status 2>&1 | grep -E 'Psych|Message|error loading' | head -3
diff nodes.yml.bak nodes.yml
cp nodes.yml.bak nodes.yml
vagrant validate
echo "--- Fault 2: missing SSH key"
mv ../keys/vagrant_lab_key ../keys/vagrant_lab_key.moved
vagrant validate 2>&1 | grep -E 'SSH|private_key_path'
mv ../keys/vagrant_lab_key.moved ../keys/vagrant_lab_key
vagrant validate && vagrant ssh web1 -c 'echo SSH_OK'
echo "--- Fault 3: host port collision"
vagrant destroy -f lb
python3 -m http.server 8080 --bind 127.0.0.1 >/tmp/squatter.log 2>&1 &
echo $! > /tmp/squatter.pid
sleep 2
vagrant up lb 2>&1 | grep -E 'collide|already in use|forward' | head -3
ss -ltnp | grep ':8080'
kill "$(cat /tmp/squatter.pid)"
sleep 2
vagrant up lb 2>&1 | grep -E 'Running provisioner|SMOKE'
echo "--- Fault 4: ansible undefined variable"
sed -i 's/^app_version:/app_verison:/' ansible/group_vars/all.yml
vagrant provision web1 --provision-with ansible 2>&1 | grep -E 'FAILED|undefined|failed to complete' | head -3
curl -s http://127.0.0.1:8080/ | grep -o 'app [0-9.]*'
sed -i 's/^app_verison:/app_version:/' ansible/group_vars/all.yml
vagrant provision web1 --provision-with ansible 2>&1 | grep -E 'web1 +: ok='
echo "--- Fault 5: latent fault"
cat <<'EOF' > scripts/mystery.sh
#!/usr/bin/env bash
sed -i 's|proxy_pass http://web_pool;|proxy_pass http://web_poll;|' ansible/templates/lb-site.conf.j2
echo "A change has been applied to the repository."
EOF
chmod +x scripts/mystery.sh
./scripts/mystery.sh
vagrant provision lb --provision-with ansible 2>&1 | grep -E 'RUNNING HANDLER|FAILED|emerg' | head -4
curl -s http://127.0.0.1:8080/ | grep -o 'node=web[0-9]*'
vagrant ssh lb -c 'sudo nginx -t' 2>&1 | head -2
sed -i 's|proxy_pass http://web_poll;|proxy_pass http://web_pool;|' ansible/templates/lb-site.conf.j2
vagrant provision lb --provision-with ansible 2>&1 | grep -E 'lb +: ok='
vagrant ssh lb -c 'sudo nginx -t 2>&1 | tail -1'
vagrant validate
grep -c 'web_pool' ansible/templates/lb-site.conf.j2
grep '^app_version' ansible/group_vars/all.yml
ss -ltn | grep -c '127.0.0.1:8080'
./scripts/smoke.sh

log "Task 8: AIOps loop"
cd ~/vagrant2-lab/platform
cat <<'EOF' > scripts/traffic.sh
#!/usr/bin/env bash
# traffic.sh [count] - send requests through the lb, print a status-code histogram
set -euo pipefail
COUNT="${1:-300}"
for i in $(seq 1 "$COUNT"); do
  curl -s -o /dev/null --max-time 5 -w '%{http_code}\n' http://127.0.0.1:8080/
done | sort | uniq -c
EOF

cat <<'EOF' > scripts/collect.sh
#!/usr/bin/env bash
# collect.sh [--reset] - fetch (or truncate) JSON access logs from all nodes into ./data
set -euo pipefail
cd "$(dirname "$0")/.."
vagrant ssh-config > .ssh_config 2>/dev/null
mkdir -p data
for n in web1 web2 lb; do
  if [ "$n" = "lb" ]; then log=/var/log/nginx/lb.json; else log=/var/log/nginx/access.json; fi
  if [ "${1:-}" = "--reset" ]; then
    ssh -F .ssh_config "$n" "sudo truncate -s 0 $log" < /dev/null
    rm -f "data/$n.jsonl"
  else
    ssh -F .ssh_config "$n" "sudo cat $log" < /dev/null > "data/$n.jsonl"
    echo "collected $(wc -l < "data/$n.jsonl") lines from $n"
  fi
done
EOF
chmod +x scripts/traffic.sh scripts/collect.sh
cat <<'EOF' > scripts/detect.py
#!/usr/bin/env python3
"""detect.py - per-node anomaly detection for nginx JSON access logs.

Usage: python3 scripts/detect.py [DATA_DIR]
Each DATA_DIR/<node>.jsonl holds one JSON object per line with at least
"status" (int) and "rt" (request time in seconds).
Exit code: 0 = all healthy, 1 = at least one anomaly, 2 = no data.
"""
import glob
import json
import os
import sys

ERROR_RATE_THRESHOLD = 0.05   # > 5 % of responses with status >= 500 is anomalous
P95_THRESHOLD_MS = 500.0      # 95th percentile latency above 500 ms is anomalous


def load(path):
    records = []
    with open(path, encoding="utf-8") as fh:
        for line in fh:
            line = line.strip()
            if not line:
                continue
            try:
                records.append(json.loads(line))
            except json.JSONDecodeError:
                continue
    return records


def p95(values):
    if not values:
        return 0.0
    ordered = sorted(values)
    return ordered[int(round(0.95 * (len(ordered) - 1)))]


def analyse(records):
    total = len(records)
    errors = sum(1 for r in records if int(r.get("status", 0)) >= 500)
    error_rate = errors / total if total else 0.0
    latencies_ms = [float(r.get("rt", 0)) * 1000.0 for r in records]
    return {"requests": total, "errors": errors,
            "error_rate": error_rate, "p95_ms": p95(latencies_ms)}


def classify(stats):
    if stats["error_rate"] > ERROR_RATE_THRESHOLD or stats["p95_ms"] > P95_THRESHOLD_MS:
        return "ANOMALY"
    return "OK"


def main():
    data_dir = sys.argv[1] if len(sys.argv) > 1 else "data"
    files = sorted(glob.glob(os.path.join(data_dir, "*.jsonl")))
    if not files:
        print(f"no *.jsonl files in {data_dir}")
        return 2
    anomalies = {}
    for path in files:
        node = os.path.basename(path)[: -len(".jsonl")]
        stats = analyse(load(path))
        status = classify(stats)
        print(f"{node:<5} requests={stats['requests']:<4} errors={stats['errors']:<4} "
              f"error_rate={stats['error_rate']:6.1%} p95_ms={stats['p95_ms']:7.1f} status={status}")
        if status == "ANOMALY":
            anomalies[node] = stats["error_rate"]
    if not anomalies:
        print("SUMMARY: all nodes healthy")
        return 0
    # Correlation: the edge (lb) shows symptoms; prefer a backend as probable source.
    backends = {k: v for k, v in anomalies.items() if k != "lb"}
    suspect = max(backends, key=backends.get) if backends else "lb"
    print(f"SUMMARY: {len(anomalies)} anomalous node(s); probable source: {suspect}")
    return 1


if __name__ == "__main__":
    sys.exit(main())
EOF
chmod +x scripts/detect.py
mkdir -p tests
for i in $(seq 1 18); do echo '{"status":200,"rt":0.002}'; done > tests/healthy.jsonl
for i in $(seq 1 16); do echo '{"status":200,"rt":0.002}'; done > tests/faulty.jsonl
for i in $(seq 1 4);  do echo '{"status":503,"rt":0.001}'; done >> tests/faulty.jsonl
for i in $(seq 1 18); do echo '{"status":200,"rt":0.010}'; done > tests/slow.jsonl
for i in $(seq 1 2);  do echo '{"status":200,"rt":0.900}'; done >> tests/slow.jsonl
python3 scripts/detect.py tests; echo "exit=$?"
echo "--- healthy baseline"
./scripts/collect.sh --reset
./scripts/traffic.sh 300
./scripts/collect.sh
python3 scripts/detect.py data; echo "exit=$?"
echo "--- inject fault into web2"
cat <<'EOF' > ansible/host_vars/web2.yml
---
# Incident simulation: web2 answers 30 % of requests with HTTP 503
fault_rate: 30
EOF
vagrant provision web2 --provision-with ansible 2>&1 | grep -E 'web2 +: ok='
vagrant ssh web2 -c 'grep -A3 split_clients /etc/nginx/sites-available/default'
./scripts/collect.sh --reset
./scripts/traffic.sh 300
./scripts/collect.sh
python3 scripts/detect.py data; echo "exit=$?"
jq -r 'select(.status==503) | .rid' data/web2.jsonl | head -1 > /tmp/rid
grep -F "$(cat /tmp/rid)" data/lb.jsonl | jq '{status, upstream, ust}'
jq -r 'select(.ust=="503") | .upstream' data/lb.jsonl | sort | uniq -c
echo "--- remediate"
cat <<'EOF' > ansible/host_vars/web2.yml
---
# Incident resolved: fault injection disabled
fault_rate: 0
EOF
vagrant provision web2 --provision-with ansible 2>&1 | grep -E 'web2 +: ok='
./scripts/collect.sh --reset
./scripts/traffic.sh 300
./scripts/collect.sh
python3 scripts/detect.py data; echo "exit=$?"
python3 scripts/detect.py tests >/dev/null; echo "fixtures exit=$? (expect 1)"
python3 scripts/detect.py data  >/dev/null; echo "live exit=$? (expect 0)"
vagrant ssh web2 -c 'grep -c split_clients /etc/nginx/sites-available/default || true'

log "Validation"
cat <<'EOF' > ~/vagrant2-lab/validate.sh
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
EOF
chmod +x ~/vagrant2-lab/validate.sh
~/vagrant2-lab/validate.sh
echo "VAGRANT2 LAB DONE"
# END_OF_LAB94

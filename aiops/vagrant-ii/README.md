# Vagrant II: Multi-Machine Provisioning, Triggers and Fault Diagnosis with the Docker Provider

Hands-on lab from the AIOps Additional Assessment Labs at Al Nafi.

## Scenario
Developers kept saying they could not reproduce production incidents locally. The job was to build a reproducible, version-controlled three-node environment (two nginx web nodes and a load balancer) with Vagrant, inject faults into it, and use it as a test bed for automated anomaly detection. Containers replaced VMs through the Docker provider, because the lab host has no nested virtualisation.

## What I did
1. **Base image:** built a container image that honours the Vagrant box contract (a `vagrant` user with the host UID, passwordless sudo, sshd, a dedicated SSH key) and probed it by hand before Vagrant touched it.
2. **Lifecycle:** ran one machine through up, halt, up and destroy, and mapped each command to what Docker does underneath.
3. **Multi-machine Vagrantfile:** a data-driven Vagrantfile reading `nodes.yml`, with a private network, per-node SSH ports, a forwarded port and memory limits.
4. **Shell provisioners:** named provisioners with arguments, environment variables, `run: always` and `run: never`.
5. **Ansible provisioner:** generated inventory and groups, backend IPs passed as `extra_vars`, and an idempotency check.
6. **Triggers:** a host-side smoke test after provision, and a guest-side log archive before destroy.
7. **Break and fix:** five faults diagnosed by layer.
8. **AIOps loop:** inject a fault through `host_vars`, collect logs, detect it with a Python detector, then remediate as code.

## Results

### Environment
| Node | Role | Private IP | Memory |
|------|------|-----------|--------|
| web1 | web | 172.30.50.11 | 256 MiB |
| web2 | web | 172.30.50.12 | 256 MiB |
| lb | load balancer | 172.30.50.10 | 192 MiB |

All nodes could ping each other on the private Docker network, and `lb` published `127.0.0.1:8080`. The synced folder files were owned by the host UID because of the UID mapping in the image.

### Provisioning
- The Ansible run configured nginx on both web nodes (ok=7, changed=5, failed=0) and on the load balancer (ok=6, changed=4).
- **Idempotency:** a second run reported `changed=0` on web1 and lb.
- Requests through the load balancer alternated between `web1` and `web2`. The smoke test passed on the first attempt.

### Triggers and lifecycle
- Halting `web1` made the balancer serve only from `web2`, and restarting it brought nginx back through the `run: always` provisioner.
- Destroying `web2` archived its access log first (34 JSON lines). Recreating it reran every once-only provisioner.

### Break and fix
| Fault | Layer | Symptom | Fix |
|-------|-------|---------|-----|
| Broken YAML indent | Vagrantfile load | `Psych::SyntaxError` | restore indentation |
| Missing SSH key | Config validation | `private_key_path` file must exist | restore key |
| Port 8080 taken | Provider | "forwarded port to 8080 is already in use" | stop the process (found with `ss`) |
| Mistyped variable | Ansible | `'app_version' is undefined` | fix the name |
| Typo in upstream name | Handler | `host not found in upstream "web_poll"` | fix the template |

Fault 5 was a latent outage. The reload handler's `nginx -t` guard refused to apply the broken config, so the running site kept serving. The broken file was already on disk, so a restart would have failed.

### AIOps loop
| Scenario | lb error rate | web2 error rate | Result |
|----------|---------------|-----------------|--------|
| Healthy | 0.0% | 0.0% | all healthy, exit 0 |
| Fault injected (30% of web2 requests return 503) | 14.7% | 29.3% | anomaly, probable source web2, exit 1 |
| After remediation | 0.0% | 0.0% | all healthy, exit 0 |

The edge showed about half the backend's error rate, because round-robin sent only half of the traffic to web2. Of the 300 requests, 44 returned 503, all from upstream `172.30.50.12`. Fixtures also behaved as expected: the faulty and slow samples were flagged, and the healthy one was not.

### Validation
The validation script passed **21 of 21** checks.

## Problems I ran into
This run completed without a failing step. Differences from the lab text were environmental: the host was Ubuntu 24.04 rather than 22.04, and Docker was already installed, so I skipped installing it. The apt repository offered Vagrant 2.4.3-1, which I installed and held. I also noted a harmless Ansible warning that a host and a group are both named `lb`. The correlation by request ID did not work as the guide hinted (the web tier logs its own ID), so I used the upstream address to link the errors instead.

## What I learned
- The box contract (user, sudo, sshd, key) matters more than the box format, and matching the UID keeps synced folders usable.
- The Docker provider has no snapshots and no init system, so reproducibility comes from destroy plus up with provisioning, and services need a `run: always` restart step.
- Keep data (`nodes.yml`) separate from logic, and pass derived values into Ansible with `extra_vars`.
- A second Ansible run with `changed=0` is the proof of idempotency.
- Triggers attach automation to lifecycle events, and `on_error` decides whether they block the workflow.
- Troubleshoot by layer: Vagrantfile load, config validation, provider, communicator, provisioner.
- A config-test guard stops a broken config going live, but can leave a latent fault on disk.
- A reproducible environment is a safe test bed for detection and remediation before production.

## Repo contents
- `Vagrantfile`, `nodes.yml`
- `ansible/`: playbook, templates, group and host vars
- `scripts/`: bootstrap, diag, smoke, traffic, collect and the detector
- `tests/`: detector fixtures
- `base/Dockerfile` and `validate.sh`

Course-provided starter files are not included. The private SSH key is not included.

## Tools
Vagrant (Docker provider), Docker, Ansible, nginx, Python, jq, Bash

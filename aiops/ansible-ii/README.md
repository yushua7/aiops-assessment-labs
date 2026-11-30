# Ansible II: Roles, Vault, Dynamic Inventory, Molecule and Event-Driven Remediation

Hands-on lab from the AIOps Additional Assessment Labs at Al Nafi.

## Scenario
An ops team ran a small fleet (two web nodes and one database node) by hand and with a legacy playbook nobody trusted. The job was to build a professional automation pipeline: discovered inventory, a tested reusable role, secrets in Vault, enforced code quality, and automatic remediation when monitoring raises an alert. There is no cloud account, so the managed hosts are Docker containers running OpenSSH. Ansible connects to them over SSH exactly as it would to VMs.

## What I did
1. **Managed nodes:** built an Ubuntu 22.04 image with sshd, an `ansible` user (key-only login, passwordless sudo) and Docker labels for role and environment. Started web1, web2 and db1 with compose.
2. **Dynamic inventory:** configured `community.docker.docker_containers` with label-based `keyed_groups` and a filter so only containers labelled `com.aiops.lab=ansible2` are included.
3. **Role:** scaffolded `webapp` with ansible-galaxy (defaults, handlers, meta, template, assertion that blocks a placeholder token). nginx serves a public `/health` and a token-protected `/api/info`.
4. **Vault:** whole-file encryption for the web token (vars/vault indirection) and `encrypt_string` for the database password.
5. **ansible-lint:** fixed a legacy playbook until it passed the `production` profile.
6. **Molecule:** Docker-driver scenario with converge, idempotence and verify stages.
7. **Event-driven remediation:** Alertmanager sends webhooks to ansible-rulebook, which runs a remediation playbook against only the affected host.

## Results

### Environment
| Node | Role | SSH port | HTTP port |
|------|------|----------|-----------|
| web1 | web | 127.0.0.1:2221 | 127.0.0.1:8081 |
| web2 | web | 127.0.0.1:2222 | 127.0.0.1:8082 |
| db1  | db  | 127.0.0.1:2223 | none |

### Inventory
`ansible-inventory --graph` produced the groups `role_web` (web1, web2), `role_db` (db1) and `env_prod` (all three). A test container named `intruder` appeared in the inventory 0 times, so the filter works. `ansible all -m ping` succeeded on all hosts.

### Role, Vault and idempotence
- First run: web1 and web2 ok=11 changed=7, db1 ok=2 changed=1, failed=0.
- **Second run: changed=0 on every host.**
- `/health` returned `{"status":"ok","host":"web1","version":"1.4.2"}`.
- `/api/info` returned 401 without the token and 200 with the Vault token.
- The Vault file header in git is `$ANSIBLE_VAULT;1.1;AES256`, so git only holds ciphertext.

### Quality and testing
- `ansible-lint` passed the `production` profile with 0 failures.
- `molecule test`: idempotence and verifier both completed successfully, and the test container was destroyed.

### Event-driven remediation
| Step | Result |
|------|--------|
| Stopped nginx on web1 | health check returned HTTP 000 |
| Probe raised `WebappDown` in Alertmanager | alert became active |
| ansible-rulebook ran `remediate.yml` | only web1 in the recap (ok=5, changed=2) |
| Health after remediation | `{"status":"ok","host":"web1","version":"1.4.2"}` |
| Audit file on web1 | "nginx remediated by EDA" recorded |

### Validation
The validation script passed **19 of 19** checks.

## Problems I ran into
- **Rulebook condition crashed the engine.** The lab's condition `event.alert.labels.alertname == "WebappDown" and event.alert.status == "firing"` made ansible-rulebook terminate with `java.lang.ClassCastException: ArrayList cannot be cast to Map`. I tested four condition variants. Single conditions worked and the compound `and` failed, so I used a single condition on `alertname`.
- **Consequence of that workaround.** The remediation rule no longer filters on `firing`, so it most likely also ran when the alert resolved. The audit log shows two remediations instead of one. This is harmless because the playbook is idempotent, but it is not the intended behaviour.
- **One step check failed.** The "resolved notification logged" check did not find the expected `RESOLVED` line in `eda.log`. The remediation itself and the 19 validation checks passed. I did not investigate the resolved-event path further.
- **Python 3.11 fallback was not needed.** I tried installing Python 3.11 with `uv` to work around the rulebook problem, but the download failed with a certificate error. The engine smoke test also passed on Python 3.12, so the final run used 3.12.
- **Molecule's first attempt printed a destroy retry and deprecation warnings.** The scenario still completed successfully.
- Host was Ubuntu 24.04 rather than 22.04, and Docker was already installed.

## What I learned
- Containers with sshd are a realistic stand-in for a fleet, including keys, `become` and pipelining.
- Dynamic inventory with `keyed_groups` and `filters` removes drift between reality and the host list, the same pattern as cloud tags.
- Vault plus the `vars.yml` / `vault.yml` indirection keeps secrets out of git without hiding the structure, and `no_log` stops leaks into output.
- The `production` lint profile catches non-idempotent shell usage, missing FQCNs and unsafe permissions.
- Molecule's idempotence stage catches tasks that change on every run.
- Alertmanager to rulebook to a targeted playbook closes the loop, but rule conditions need testing against the engine version actually installed.

## Repo contents
- `ansible.cfg`, `requirements.yml`, `.ansible-lint`
- `hosts/`: Dockerfile and compose file for the fleet
- `inventory/`: dynamic inventory config and group vars (Vault file is encrypted)
- `roles/webapp/`: role and Molecule scenario
- `playbooks/`: site, legacy (fixed) and remediate
- `rulebooks/`, `eda/`: rulebook, Alertmanager config, probe
- `validate.sh`, `run_all.sh`, `run_resume.sh`

The Vault password file, SSH keys and `authorized_keys` are not included, so the encrypted Vault file cannot be decrypted from the repo. Course-provided starter files are not included.

## Tools
Ansible, ansible-lint, Molecule, ansible-rulebook, Docker, Alertmanager, nginx, Bash

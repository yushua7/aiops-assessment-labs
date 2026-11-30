# MedLedger Control Traceability Matrix

| # | Threat (STRIDE) | Affected element | Control (defense layer) | Implemented in | Evidence command |
|---|-----------------|------------------|-------------------------|----------------|------------------|
| 1 | Information disclosure: sniffing on client flow (I) | HTTPS records request | TLS 1.2/1.3 with internal PKI | Task 2-3 | openssl s_client -connect 127.0.0.1:8443 -tls1_3 |
| 2 | Spoofing of admin identity (S) | mTLS admin request | Mutual TLS client certificates | Task 3 | curl --cert tls/ops-admin.crt --key tls/ops-admin.key https://proxy.lab.local:8443/admin/ |
| 3 | Lateral movement DMZ -> DB (E) | PostgreSQL | Network segmentation, internal networks | Task 3 | docker run --network container:<proxy> busybox nc -z 172.30.30.10 5432 (fails) |
| 4 | Data exfiltration from DMZ (I) | Reverse Proxy nginx | Egress filtering (nftables table medledger) | Task 3 | docker run --network medledger_dmz busybox nc -z 1.1.1.1 80 (fails) |
| 5 | Credential stuffing / brute force (S) | Keycloak IdP | Password policy, brute-force lockout | Task 4 | kcadm.sh get realms/medledger --fields bruteForceProtected,failureFactor,passwordPolicy |
| 6 | Elevation of privilege via role abuse (E) | Records API | OPA RBAC with verified JWT | Task 5 | ./authz_matrix.sh (failures=0) |
| 7 | Tampering with deployment config (T) | All containers | Conftest guardrails, cap_drop, no-new-privileges | Task 6 | conftest test --namespace compose -p policy docker-compose.yml |
| 8 | Known vulnerable components (E) | Container images | Trivy gate, docker-bench, Lynis | Task 7 | trivy image --exit-code 1 ...; reports/docker-bench.txt; /var/log/lynis-report.dat. Decision: Gate failed on python:3.12-slim; findings documented in .trivyignore as accepted residual risk (option B), gate re-run passes with --ignorefile |
| 9 | Residual: nftables egress rules not persistent (I) | Host firewall | Accepted risk; load from /etc/nftables.conf in production | Task 3 | sudo nft list table inet medledger. Justification: lab host; compensating control: internal networks have no route out |
| 10 | Residual: PostgreSQL not encrypted at rest and app-to-DB plaintext (I) | PostgreSQL | Accepted risk; data zone is internal-only with no external route | Task 3 | docker network inspect medledger_data (Internal=true). Compensating control: segmentation, secret-file credentials |

#!/usr/bin/env bash
cd ~/medledger-lab 2>/dev/null
docker compose down -v 2>/dev/null
docker rm -f stepca keycloak opa falco 2>/dev/null
docker volume rm stepca_data trivy-cache 2>/dev/null
sudo nft delete table inet medledger 2>/dev/null
docker image rm medledger/records-api:1.0 2>/dev/null
exit 0

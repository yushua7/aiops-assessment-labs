#!/usr/bin/env bash
# Validates the Flask Inventory API lab
cd ~/inventory-api || exit 1
source .venv/bin/activate
export FLASK_APP=wsgi:app
BASE=http://localhost:8080
PASS=0; FAIL=0
check() {  # check "description" command...
  local desc="$1"; shift
  if "$@" >/dev/null 2>&1; then echo "[PASS] $desc"; PASS=$((PASS+1));
  else echo "[FAIL] $desc"; FAIL=$((FAIL+1)); fi
}

# Task 1
check "T1 app factory and blueprints present" test -f app/__init__.py -a -f app/health.py -a -f wsgi.py
check "T1 requirements pinned (Flask==3.0.3)" grep -q '^Flask==3.0.3' requirements.txt
# Task 2
check "T2 at least 2 migration revisions"     bash -c '[ $(ls migrations/versions/*.py | wc -l) -ge 2 ]'
check "T2 local DB at head"                   bash -c 'flask db current 2>/dev/null | grep -q "(head)"'
# Task 3 and 4
check "T3 schemas define ItemSchema"          grep -q 'class ItemSchema' app/schemas.py
check "T4 delete restricted to admins"        grep -q '@admin_required' app/items/routes.py
check "T4 create-admin CLI registered"        bash -c 'flask --help | grep -q create-admin'
# Task 5
check "T5 pytest suite passes (>=16 tests)"   bash -c 'python -m pytest 2>&1 | tail -n1 | grep -Eq "^(1[6-9]|[2-9][0-9]) passed"'
check "T5 TODO test implemented"              bash -c '! grep -q "pytest.fail(\"TODO" tests/test_items.py'
# Task 6
check "T6 image exists"                       docker image inspect inventory-api:1.0
check "T6 container runs as non-root"         bash -c '[ "$(docker compose exec -T api id -u)" = "10001" ]'
# Task 7
check "T7 three services running"             bash -c '[ $(docker compose ps --status running -q | wc -l) -eq 3 ]'
check "T7 api reports healthy"                bash -c 'docker compose ps api | grep -q "(healthy)"'
check "T7 health via nginx is 200"            bash -c '[ "$(curl -s -o /dev/null -w "%{http_code}" $BASE/health)" = "200" ]'
check "T7 api port not published on host"     bash -c '! curl -s -m 2 localhost:8000/health'

docker compose exec -T api flask create-admin --username validator-admin --password 'ValidatorPass1!' >/dev/null 2>&1
curl -s -X POST $BASE/api/v1/auth/register -H 'Content-Type: application/json' \
  -d '{"username":"validator","password":"validatorpw1"}' >/dev/null
UT=$(curl -s -X POST $BASE/api/v1/auth/login -H 'Content-Type: application/json' \
  -d '{"username":"validator","password":"validatorpw1"}' | jq -r .access_token)
AT=$(curl -s -X POST $BASE/api/v1/auth/login -H 'Content-Type: application/json' \
  -d '{"username":"validator-admin","password":"ValidatorPass1!"}' | jq -r .access_token)
NAME="val-$(date +%s)"
ID=$(curl -s -X POST $BASE/api/v1/items -H "Authorization: Bearer $UT" -H 'Content-Type: application/json' \
  -d "{\"name\":\"$NAME\",\"quantity\":1,\"price\":1,\"location\":\"rack-Z9\"}" | jq -r .id)

check "T4 unauthenticated list is 401"        bash -c '[ "$(curl -s -o /dev/null -w "%{http_code}" '$BASE'/api/v1/items)" = "401" ]'
check "T8 item created with location"         bash -c '[ "'"$ID"'" != "null" ] && [ -n "'"$ID"'" ]'
check "T4 user delete forbidden (403)"        bash -c '[ "$(curl -s -o /dev/null -w "%{http_code}" -X DELETE -H "Authorization: Bearer '"$UT"'" '$BASE'/api/v1/items/'"$ID"')" = "403" ]'
check "T4 admin delete succeeds (204)"        bash -c '[ "$(curl -s -o /dev/null -w "%{http_code}" -X DELETE -H "Authorization: Bearer '"$AT"'" '$BASE'/api/v1/items/'"$ID"')" = "204" ]'
# Task 8
check "T8 location column in PostgreSQL"      bash -c 'docker compose exec -T db psql -U inventory -d inventory -c "\d items" | grep -q location'
check "T8 Postgres alembic version == head"   bash -c '[ "$(docker compose exec -T db psql -U inventory -d inventory -tAc "SELECT version_num FROM alembic_version")" = "$(flask db heads 2>/dev/null | awk "{print \$1}")" ]'
check "T8 git tag v1.1 exists"                git rev-parse -q --verify refs/tags/v1.1

echo "----------------------------------------"
echo "Passed: $PASS   Failed: $FAIL"
[ "$FAIL" -eq 0 ]

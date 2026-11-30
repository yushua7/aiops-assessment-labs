#!/usr/bin/env bash
cd ~/medledger-lab
ALICE=$(./get_token.sh alice)
BOB=$(./get_token.sh bob)
CAROL=$(./get_token.sh carol)
FORGED="${ALICE%?????}AAAAA"
fails=0
decide() { # name expected token method path_json
  local body got
  body=$(jq -n --arg t "$3" --arg m "$4" --argjson p "$5" '{input:{token:$t, method:$m, path:$p}}')
  got=$(curl -s -X POST http://127.0.0.1:8181/v1/data/medledger/authz/allow -d "$body" | jq -r .result)
  if [ "$got" = "$2" ]; then s=PASS; else s=FAIL; fails=$((fails+1)); fi
  printf '%-34s expected=%-5s got=%-5s %s\n' "$1" "$2" "$got" "$s"
}
decide 'alice GET /records'           true  "$ALICE"  GET    '["records"]'
decide 'alice GET /records/1'         true  "$ALICE"  GET    '["records","1"]'
decide 'alice DELETE /records/1'      false "$ALICE"  DELETE '["records","1"]'
decide 'alice GET /audit'             false "$ALICE"  GET    '["audit"]'
decide 'bob GET /audit'               true  "$BOB"    GET    '["audit"]'
decide 'bob GET /audit/export'        false "$BOB"    GET    '["audit","export"]'
decide 'bob GET /records'             false "$BOB"    GET    '["records"]'
decide 'carol (no role) GET /records' false "$CAROL"  GET    '["records"]'
decide 'forged signature'             false "$FORGED" GET    '["records"]'
decide 'no token'                     false ''        GET    '["records"]'
echo "failures=$fails"
exit $fails

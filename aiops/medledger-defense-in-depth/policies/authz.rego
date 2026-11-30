package medledger.authz

import rego.v1

default allow := false

issuer := "http://localhost:8081/realms/medledger"

jwks := http.send({
    "method": "GET",
    "url": "http://127.0.0.1:8081/realms/medledger/protocol/openid-connect/certs",
    "force_cache": true,
    "force_cache_duration_seconds": 300,
}).raw_body

verified := io.jwt.decode_verify(input.token, {
    "cert": jwks,
    "iss": issuer,
    "aud": "medledger-api",
})

token_valid if verified[0]

claims := verified[2]

roles contains r if {
    token_valid
    some r in claims.realm_access.roles
}

# Clinicians may read the record collection and single records
allow if {
    input.method == "GET"
    input.path[0] == "records"
    count(input.path) <= 2
    "clinician" in roles
}

# Auditors may GET exactly /audit and nothing else
allow if {
    input.method == "GET"
    input.path == ["audit"]
    "auditor" in roles
}

# Explainability helper for the PEP and for troubleshooting
reason := "invalid or missing token" if not token_valid
reason := sprintf("roles=%v", [roles]) if token_valid

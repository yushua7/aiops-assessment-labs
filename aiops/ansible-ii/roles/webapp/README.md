# aiops.webapp

Deploys nginx serving `/health` (public) and `/api/info` (requires `X-Api-Token`) on `webapp_port`.

| Variable | Default | Notes |
|---|---|---|
| webapp_port | 8080 | Listen port |
| webapp_version | 1.0.0 | Reported in JSON |
| webapp_api_token | placeholder | MUST come from Vault |
| webapp_allow_placeholder_token | false | true only in tests |

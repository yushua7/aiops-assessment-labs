# Python Flask II: A Modular Inventory REST API with JWT, Migrations, Docker and Nginx

Hands-on lab from the AIOps Additional Assessment Labs at Al Nafi.

## Scenario
The operations group tracks spare hardware (disks, NICs, PSUs) in a spreadsheet, and their automation needs a reliable API. The job was to build a production-style Inventory API in Flask and ship it as a container stack: a modular app with Blueprints, a relational model with versioned migrations, validated requests, JWT authentication with roles, an automated test suite, and a Gunicorn image behind Nginx with PostgreSQL. The last step was to roll out a schema change to the live stack and diagnose a proxy outage.

## What I did
1. **Scaffold:** an application factory, environment-specific config classes, pinned dependencies and a health Blueprint.
2. **Data model:** SQLAlchemy `User` and `Item` models with Flask-Migrate and Alembic revisions, rather than `create_all()`.
3. **Validation and CRUD:** Marshmallow schemas, an Items Blueprint (including a PATCH endpoint I wrote) and JSON error handlers.
4. **Authentication:** JWT login with a role claim, an admin-only delete and a `flask create-admin` CLI command.
5. **Tests:** a pytest suite using an in-memory database per test.
6. **Container:** Gunicorn and a non-root Docker image whose entrypoint applies migrations first.
7. **Stack:** docker compose with PostgreSQL, the API and Nginx, with health-check-gated start-up and secrets from a generated `.env`.
8. **Schema evolution:** added a `location` column, rehearsed the migration, rolled it out to PostgreSQL, then simulated and fixed a 502.

## Results

### API behaviour
- Creating an item returned 201, and invalid input returned 422 with a message per field. A duplicate name returned 409, a missing item returned a JSON 404, and a wrong method returned a JSON 405.
- Pagination returned the right page and total. PATCH updated a single field, returned 409 for a name clash and 422 for an invalid value.

### Authentication
| Case | Status |
|------|--------|
| List items with no token | 401 |
| Normal user deletes an item | 403 |
| Admin deletes an item | 204 |
| Malformed token | 422 |
| Wrong password | 401 |

The decoded token showed the custom `role` claim, so the admin check needs no database query.

### Tests
The suite ran **15 passed** before the schema change and **16 passed** after. I first ran it with my TODO test unimplemented and saw it fail, then implemented it. I then deliberately weakened the delete protection and the new test failed, and restoring the file brought it back to passing.

### Container and stack
- The image was 236 MB on disk (56.6 MB of content). The container ran as uid 10001, and Gunicorn started with 2 workers after migrations applied.
- Production config refused to start with a clear error when the secrets were missing.
- In compose, the database became healthy first, then the API, then Nginx. Only Nginx published a port (8080), and port 8000 was not reachable from the host.
- Three items created through Nginx were visible in PostgreSQL, and the API restarted without losing data.

### Schema change on the live stack
Posting a `location` field first failed with `Unknown field` (Marshmallow rejects unknown keys). After adding the column to the model and schema, I generated the migration and ran upgrade, downgrade and upgrade again locally. I took a `pg_dump` backup, rebuilt the image and restarted the API. PostgreSQL then showed the new column and the Alembic version at head. The new item had `location: rack-A3`, and the older item had `location: null`, so existing data was intact.

### Proxy outage drill
With the API stopped, Nginx returned **504** (an upstream connection timeout) and the log showed the upstream timed out, while `/nginx-health` still answered `ok`. That pattern puts the fault behind the proxy. After restarting the API, the health check returned 200.

### Validation
The final validation run passed **22 of 22** checks. The first run passed 21, with one failure that was not a bug in the app (see below).

## Problems I ran into
**1. One validation check failed on the first run ("health via nginx is 200").** The check hit `localhost:8080` and got a 502 body. Rerunning it with the proxy variables cleared (`unset http_proxy https_proxy ...` and `NO_PROXY=localhost,127.0.0.1`) passed, so the failure came from the shell's proxy settings, not from Nginx or the API. In an intermediate run, the "api port not published" check also failed for the same reason: a proxy answered a request to `localhost:8000` with its own 502 page. That is a false signal, because the port really was closed.

**2. Environment differed from the lab text.** The server had Python 3.12 and Docker Compose v5 rather than 3.10 and v2, while the image still used `python:3.10-slim`. The pinned requirements installed on both.

## What I learned
- The application factory and config classes let one codebase run in development, testing and production, and production should have no default secrets and fail fast when they are missing.
- Migrations manage real databases: read every autogenerated revision, rehearse upgrade and downgrade, back up first and let the entrypoint apply migrations on deploy.
- Marshmallow is the contract at the boundary, and it rejects unknown fields by default, which is why a new field needed a schema change as well as a column.
- JWT status codes differ: 401 for missing or expired, 422 for malformed, 403 for authenticated but not allowed.
- A test is only useful if it fails when the behaviour breaks, so I broke the admin check on purpose.
- Troubleshoot from the edge inward: if the proxy's own health endpoint answers but the app route fails, the fault is behind the proxy.
- Environment settings such as HTTP proxies can make a healthy service look broken, so check them before blaming the app.

## Repo contents
- `app/`: factory, config, models, schemas, auth and items Blueprints, CLI
- `migrations/`: the two Alembic revisions
- `tests/`: the pytest suite
- `Dockerfile`, `entrypoint.sh`, `docker-compose.yml`, `nginx/default.conf`
- `requirements.txt`, `requirements-dev.txt`, `validate_lab.sh`

Course-provided starter files are not included. The `.env` file and local databases are not included.

## Tools
Flask, SQLAlchemy, Flask-Migrate and Alembic, Marshmallow, Flask-JWT-Extended, pytest, Gunicorn, Docker Compose, PostgreSQL, Nginx

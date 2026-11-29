# Python Automation Deep Dive II: Building a Self-Healing AIOps Bot

Hands-on lab from the AIOps Additional Assessment Labs at Al Nafi.

## Scenario
At NimbusRetail, the orders microservice runs as three replicas scraped by Prometheus, and on-call engineers restart failing replicas by hand. The job was to replace that with a tested, guard-railed Python tool, `aiops-bot`, that validates its configuration, health-checks the fleet concurrently, reads Prometheus metrics, detects anomalies, remediates through the Docker SDK, reports on every run and runs unattended from a systemd timer.

## What I did
1. **Built a simulated fleet:** a Flask orders service with Prometheus metrics and a fault-injection endpoint (`ok`, `slow`, `fail`, `flaky`), three replicas, a load generator and Prometheus in Docker Compose.
2. **Packaged the bot:** a `src/` layout project with `pyproject.toml`, pinned dependencies, a Typer CLI, JSON logging to stderr and a strict pydantic v2 config model.
3. **Concurrent health checks:** asyncio and httpx with tenacity retries (transient failures only, exponential backoff).
4. **Prometheus client:** error-envelope handling, pandas time series and golden signals per replica.
5. **Anomaly detection:** a rolling median/MAD robust z-score with absolute floors and rules.
6. **Guard-railed remediation:** dry-run by default, a label allowlist, a cooldown, an hourly restart budget and an atomic state file.
7. **Tests:** pytest with respx HTTP mocking, Docker fakes and an injectable clock.
8. **Pipeline and scheduling:** observe, detect, act, verify and report in one cycle, run from a systemd oneshot service and timer.

## Results

### Configuration validation
Four broken configs were each rejected with exit code 2 and a precise location: a URL without a scheme, a duplicate service name, `retries: 25` (limit is 10), and a typo (`retires`) caught by `extra="forbid"`.

### Concurrency and retries
| Check | Result |
|-------|--------|
| 3 healthy replicas, concurrent | 0.09 s |
| 2 slow replicas, sequential | 2.52 s |
| 2 slow replicas, concurrent | 1.27 s |

A flaky replica returned 503 on about half of its health calls. The bot retried it, with backoff sleeps doubling from 0.2 s to 0.4 s, and succeeded after 1 to 3 attempts. In my run the sequence went healthy after 3, then 1, then 2 attempts. A timeout set to 0.5 s against a 1.2 s slow response marked a live service unhealthy after 3 attempts (a false positive from a timeout below normal latency).

### Metrics
A malformed PromQL query returned a clear `PromError` with exit code 2 instead of a stack trace. Golden signals per replica were about 3.3 to 3.9 requests per second, 0% errors and p95 latency of 0.085 to 0.096 s. The tidy latency history had about 0.05 s per replica.

### Anomaly detection
- Healthy fleet: no anomalies, exit 0.
- Putting `orders-2` in slow mode gave a latency anomaly (1.553 s average, robust z of about 1045), exit 1. The z-score table showed the 0.253 s ramp point already had a very high z-score but stayed under the 0.5 s floor, so no alert fired on the partial ramp.
- Putting `orders-3` in fail mode gave an error-rate anomaly (5xx ratio 0.504) alongside the latency anomaly on `orders-2`.
- The zero-variance check returned 10.0 (clipped scale), and the first point returned 0.0.

### Remediation guardrails
| Case | Outcome |
|------|---------|
| Dry-run | "would restart", nothing changed |
| `--execute` on failing `orders-2` | restarted, `StartedAt` changed, health back to ok |
| Second restart within 5 minutes | suppressed (cooldown, 295 s remaining) |
| Container without the `aiops.managed` label | refused, exit 1 |
| Container that does not exist | skipped |

### Tests
All **24 tests** passed. When I deliberately broke the retry classification (so refused connections were not retried), **2 tests failed** (`test_retry_classification` and `test_connection_refused_exhausts_retries`), and restoring the file brought it back to 24 passing.

### End-to-end run and scheduling
- A dry-run cycle found `orders-3` unhealthy (health 503, and a metrics anomaly). With `--execute` it restarted it and verified it healthy. Two signals for one service produced a single remediation.
- With Prometheus stopped, the bot logged that Prometheus was unavailable and kept going on health data alone.
- The systemd timer was active. After I stopped `orders-1`, a service run restarted it and verified healthy. The journal also showed `orders-3` suppressed by the cooldown on a scheduled run. The service ended with `Result=success`.

### Validation
The lab's validation script passed all **13 checks**.

## Problems I ran into
I did not hit a failing run on this one. The differences from the lab text were environmental: the server had Python 3.12, a newer Docker Compose (v5.6.0) and Ubuntu 24.04 package versions instead of the 3.10 and 22.04 in the guide. Everything passed with the pinned dependencies, including `click==8.1.7`, which the lab pins on purpose to keep Typer 0.12 `--help` working.

## What I learned
- Validate configuration before acting, and reject unknown keys so typos fail loudly.
- Keep stdout for data and stderr for structured logs, so results can be piped into `jq` and logs reach journald unchanged.
- Concurrent checks take about the time of the slowest single check. Retries should cover only transient failures, and timeouts must sit above normal latency.
- Robust statistics (median and MAD) resist baseline poisoning, but a floor is needed to avoid alerting on tiny changes, and a long incident eventually becomes the baseline.
- Safe auto-remediation needs dry-run by default, an allowlist, a cooldown, a budget, atomic state and a verification step.
- Injectable clients and clocks let every failure path be tested offline in about a second.
- A systemd oneshot service with a timer gives scheduling, a failure status and central logs without extra infrastructure.

## Repo contents
- `src/aiops_bot/`: config, logging, health, Prometheus client, anomaly, remediation, pipeline and CLI modules
- `tests/`: the pytest suite
- `fleet/`: demo service, Compose file, Prometheus config and fault-injection helper
- `config.yaml`, `pyproject.toml`, `requirements.txt`, `validate_lab.sh`

Course-provided starter files are not included. Generated state and reports are not included.

## Tools
Python, asyncio, httpx, tenacity, pydantic, Typer, pandas, Docker SDK, pytest, respx, Prometheus, Docker Compose, systemd

# Python Selenium II: Resilient UI Automation and Synthetic Monitoring for an Ops Dashboard

Hands-on lab from the AIOps Additional Assessment Labs at Al Nafi.

## Scenario
The AIOps team runs OpsBoard, an internal dashboard used by on-call engineers. It shows live metrics, an incident table, a cluster-status widget and a runbook. Releases often broke it in ways API checks did not catch, such as a filter that stopped working, a confirm dialog that no longer appeared, or a metrics panel that loaded too slowly. The job was to build a maintainable UI regression suite that runs in parallel on a Selenium Grid, and a browser-based synthetic monitor that measures a real user journey against SLOs and exports Prometheus metrics.

## What I did
1. **System under test and Grid:** a containerised Flask app (OpsBoard) with delayed AJAX content, JS dialogs, an iframe, a new-window link, hover tooltips, DOM re-rendering, file upload and fault injection, next to a Selenium Grid 4 (hub, Chrome node, Firefox node) in Docker Compose.
2. **Driver factory:** one `webdriver.Remote` factory with browser-specific options, `se:name` session names and a `LocalFileDetector`. I broke it on purpose with a wrong Grid URL and a wrong app URL to learn the two error signatures.
3. **Explicit waits:** custom expected conditions (`element_text_is_number`, `count_of_elements_at_least`) unit-tested with a fake driver, and a demo comparing naive, implicit and explicit waits.
4. **Page Objects and fixtures:** Page Objects, command-line options, a driver fixture that saves a screenshot and DOM dump on failure, and a UI login fixture.
5. **Advanced interactions:** confirm dialogs, iframe, new window, ActionChains hover and JavaScript execution. I reproduced a `StaleElementReferenceException` and fixed it with `staleness_of` and `data-id` comparison.
6. **Data-driven tests:** CSV-driven incident creation with cookie-injected login, remote file upload and an API cross-check.
7. **Parallel runs and reporting:** pytest-xdist on the Grid, a Chrome and Firefox matrix with JUnit XML and a summary script, and a deliberate failure to test the artefact pipeline.
8. **Synthetic monitor:** a journey with per-step timings, Navigation and Resource Timing, an SLO evaluator, JSON Lines history, a Prometheus textfile and exit codes 0 / 1 / 2, tested with injected latency and an outage.
9. **Challenge extension:** a z-score anomaly detector, and a monitor container that runs every 30 s, alternates browsers and serves `/metrics` on port 9105.

## Results

### Grid and app
| Item | Value |
|------|-------|
| Grid nodes | Chrome 125.0.6422.76 and Firefox 126.0, each 2 sessions, UP |
| Metrics API delay | about 0.80 s (`#cpu` appears about 1.1 s after load) |
| Name resolution | `opsboard` resolved from both browser nodes |

### Waiting strategies
| Strategy | Result |
|----------|--------|
| Naive | `NoSuchElementException` (`#cpu` not in the DOM yet) |
| Implicit (5 s) | found after 1.10 s |
| Explicit | found after 1.31 s |
| Explicit, 0.5 s timeout | `TimeoutException`, as expected |

### Test suite (25 tests)
| Group | Chrome | Firefox |
|-------|--------|---------|
| Login and dashboard (7) | 12.4 s | 35.3 s |
| Interactions (5) | 8.7 s | - |
| Refresh (2) | 4.9 s | included in 7-test run: 35.4 s |
| Data-driven incidents (5) | 11.0 s | 26.0 s |

The tests contain no raw locators (`By.` count 0 in the test files), so all locators live in the Page Objects. Cookie login setup took 0.79 s against 1.22 s for the UI login.

### Parallel and cross-browser
| Run | Result |
|-----|--------|
| Serial, Chrome | 25 passed in 34.9 s |
| `-n 4`, Chrome | 25 passed in 32.6 s |
| Matrix, Chrome (`-n 2`) | 25 passed in 30.2 s |
| Matrix, Firefox (`-n 2`) | 25 passed in 85.3 s |

While `-n 4` ran, the Grid GraphQL endpoint showed `sessionQueueSize: 2`, meaning the extra workers were waiting in the queue and not failing. The failure pipeline captured a PNG and an HTML dump for the deliberate failure and for the stale-element test.

### Synthetic monitor
| Scenario | Latency | Result | Exit code |
|----------|---------|--------|-----------|
| Healthy | 800 ms | login 0.5 s, metrics 1.2 s, runbook 0.2 s | 0 |
| Degradation | 3000 ms | metrics 3.44 s breaches the 2.0 s SLO | 2 |
| Outage | 12000 ms | explicit wait timed out, 2 steps missing, 2 breaches | 1 |
| Recovery | 800 ms | healthy again | 0 |

The history file showed 5 runs with a maximum metrics time of 3.439 s and a mean of 1.65 s. The browser's Resource Timing for `/api/metrics` (804 ms vs 3004 ms) confirmed that the slowness was in the API and not in Selenium or the Grid.

### Challenge extension
The 7 anomaly-detector unit tests passed, including the `std == 0` cases. The `monitor` container served fresh timestamps on `localhost:9105/metrics`. After about 12 minutes of baseline at 800 ms, I set the latency to 2500 ms and the `opsboard_synthetic_metrics_anomaly` gauge for Firefox flipped to 1 on the next Firefox run (metrics 2.885 s), within the two-cycle target.

### Validation
The final validation passed all **17 checks** on the first run.

## Problems I ran into
**Docker group not active.** The new `docker` group membership does not apply in the running shell, so the script fell back to `sudo docker`. No re-login was needed. The `docker compose` version was v5.6.0 instead of the lab's v2.x, and it worked the same.

**Test count.** The lab text says 26 tests, but the suite collects 25. The lab's own breakdown (6 + 4 + 3 + 5 + 2 + 5) adds up to 25, so nothing is missing. The extra "1 deselected" is the demo-failure test.

**Firefox cold start.** The first Firefox run in the monitor container took 2.2 s for the metrics step, which was an SLO breach at normal latency. Firefox is also slower in general (85 s against 30 s for the matrix run on a shared 2-slot node). The first reading alone did not set the anomaly gauge because the detector needs more than 10 points.

**Anomaly detector.** The lab does not say whether the standard deviation is population or sample, so I used the population standard deviation.

## What I learned
- Browsers inside Grid containers and Python on the host see different networks, so `localhost` means two different machines. Use the Compose service name for the browser and `localhost` only for host-side calls.
- Explicit waits on precise conditions replace sleeps and implicit waits. Custom conditions must return truthy values (the string `"0.0"`, not the float `0.0`).
- `StaleElementReferenceException` is a symptom of DOM re-rendering. Wait for staleness, re-locate, and compare stable data such as `data-id`.
- Page Objects keep locators in one place, and fixtures with failure screenshots and DOM dumps make CI failures debuggable.
- xdist workers beyond the available Grid slots only queue. The Grid status and GraphQL endpoints show the capacity and queue depth.
- The same automation can monitor production. Distinct exit codes let a scheduler tell a degradation from an outage without parsing text.

## Repo contents
- `app/`: OpsBoard Flask app and its Dockerfile
- `framework/`: driver factory, waits, Page Objects, SLO evaluator, anomaly detector
- `tests/`: UI tests, unit tests and the deliberate failure demo
- `scripts/`: smoke test, waits demo, JUnit summary, matrix runner, synthetic monitor and monitor service
- `data/incidents.csv`, `docker-compose.yml`, `Dockerfile.monitor`, `conftest.py`, `pytest.ini`, `requirements.txt`, `env.sh`, `validate.sh`, `run_all.sh`

Course-provided starter files are not included. Screenshots, DOM dumps, JUnit reports and monitor output are not included.

## Tools
Python, Selenium 4 (Grid, Remote WebDriver), pytest, pytest-xdist, Docker and Docker Compose, Flask, jq, curl

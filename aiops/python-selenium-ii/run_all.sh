#!/usr/bin/env bash
unset http_proxy https_proxy HTTP_PROXY HTTPS_PROXY ALL_PROXY all_proxy
export NO_PROXY=localhost,127.0.0.1 no_proxy=localhost,127.0.0.1
export DEBIAN_FRONTEND=noninteractive
log(){ echo; echo "=== $* ==="; }
retry(){ local n=$1 i; shift; for i in $(seq 1 "$n"); do "$@" && return 0; echo "retry $i/$n: $*"; sleep 5; done; return 1; }

log "Setup: system packages"
retry 5 sudo apt-get -o DPkg::Lock::Timeout=300 update -qq
retry 3 sudo apt-get -o DPkg::Lock::Timeout=300 install -y -qq ca-certificates curl gnupg jq file python3-venv python3-pip
if [ "$(swapon --show --noheadings | wc -l)" -eq 0 ]; then
  sudo fallocate -l 4G /swapfile && sudo chmod 600 /swapfile && sudo mkswap /swapfile >/dev/null && sudo swapon /swapfile
fi

log "Setup: Docker Engine and Compose plugin"
if ! sudo docker compose version >/dev/null 2>&1; then
  sudo install -m 0755 -d /etc/apt/keyrings
  retry 3 bash -c 'curl -fsSL https://download.docker.com/linux/ubuntu/gpg | sudo gpg --dearmor --yes -o /etc/apt/keyrings/docker.gpg'
  sudo chmod a+r /etc/apt/keyrings/docker.gpg
  echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.gpg] https://download.docker.com/linux/ubuntu $(. /etc/os-release && echo "$VERSION_CODENAME") stable" \
    | sudo tee /etc/apt/sources.list.d/docker.list > /dev/null
  retry 5 sudo apt-get -o DPkg::Lock::Timeout=300 update -qq
  retry 3 sudo apt-get -o DPkg::Lock::Timeout=300 install -y -qq docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
fi
sudo systemctl enable --now docker >/dev/null 2>&1
sudo usermod -aG docker "$USER"
# new group membership is not active in this shell -> fall back to sudo
if docker info >/dev/null 2>&1; then DK="docker"; else DK="sudo docker"; fi
DC="$DK compose"
echo "using: $DK"
$DK run --rm hello-world | grep "Hello from Docker"
$DC version

log "Setup: project layout and Python virtual environment"
mkdir -p ~/selenium2-lab/{app,framework/pages,tests/unit,scripts,data,artifacts}
cd ~/selenium2-lab
touch framework/__init__.py framework/pages/__init__.py
cat <<'EOF' > requirements.txt
selenium==4.21.0
pytest==8.2.2
pytest-xdist==3.6.1
requests==2.32.3
EOF
python3 -m venv .venv
source .venv/bin/activate
python -m pip install --upgrade pip
retry 3 pip install -r requirements.txt
cat <<'EOF' > ~/selenium2-lab/env.sh
export LAB_HOME="$HOME/selenium2-lab"
# Where Python (on the host) reaches the Selenium Grid
export GRID_URL="http://localhost:4444"
# Where the BROWSERS (inside the grid containers) reach the app
export BASE_URL="http://opsboard:5000"
# Where Python (on the host) reaches the app's REST API
export API_URL="http://localhost:5000"
export PYTHONPATH="$LAB_HOME"
EOF
source ~/selenium2-lab/env.sh
python -c "import selenium, pytest, xdist; print('selenium', selenium.__version__, '| pytest', pytest.__version__)"

log "Task 1: OpsBoard app and Selenium Grid"
cat <<'EOF' > ~/selenium2-lab/app/app.py
"""OpsBoard - a small ops dashboard used as the system under test."""
import os
import random
import threading
import time
from functools import wraps

from flask import (Flask, Response, jsonify, redirect, render_template_string,
                   request, session)
from werkzeug.utils import secure_filename

app = Flask(__name__)
app.secret_key = os.environ.get("OPSBOARD_SECRET", "lab-only-secret")
UPLOAD_DIR = "/tmp/uploads"
os.makedirs(UPLOAD_DIR, exist_ok=True)
LOCK = threading.Lock()

USERS = {"ops": "ops123", "viewer": "view123"}
SEED = [
    {"id": 1, "title": "Disk usage above 90% on db-01", "severity": "critical",
     "service": "postgres", "status": "open", "attachment": ""},
    {"id": 2, "title": "High p95 latency on checkout API", "severity": "major",
     "service": "checkout", "status": "open", "attachment": ""},
    {"id": 3, "title": "Certificate expires in 14 days", "severity": "minor",
     "service": "ingress", "status": "open", "attachment": ""},
]


def fresh_state():
    return {"latency_ms": 800, "incidents": [dict(i) for i in SEED],
            "next_id": len(SEED) + 1}


STATE = fresh_state()

LOGIN_HTML = """<!doctype html>
<html><head><title>OpsBoard - Login</title></head>
<body>
<h1>OpsBoard</h1>
<form method="post" action="/login" id="login-form">
  <label>Username <input id="username" name="username" type="text"></label>
  <label>Password <input id="password" name="password" type="password"></label>
  <button id="login-btn" type="submit">Sign in</button>
</form>
{% if error %}<div id="error" class="error">{{ error }}</div>{% endif %}
</body></html>"""

DASHBOARD_HTML = """<!doctype html>
<html><head><title>OpsBoard - Dashboard</title>
<style>
#tooltip { display: none; position: absolute; background: #ffc; border: 1px solid #999; padding: 4px; }
table { border-collapse: collapse; }
</style>
</head>
<body>
<div id="user-badge">Signed in as <span id="current-user">{{ user }}</span> |
  <a id="logout" href="/logout">Logout</a></div>
{% if flash %}<div id="flash">{{ flash }}</div>{% endif %}
<h2>Live metrics</h2>
<div id="loading">Loading metrics...</div>
<div id="metrics"></div>
<h2>Incidents</h2>
<label>Severity filter
  <select id="severity-filter">
    <option value="all">All</option>
    <option value="critical">Critical</option>
    <option value="major">Major</option>
    <option value="minor">Minor</option>
  </select>
</label>
<a id="new-incident" href="/incidents/new">New incident</a>
<button id="refresh" type="button">Refresh</button>
<button id="ack-all" type="button">Acknowledge all</button>
<span id="ack-result"></span>
<table id="incidents" border="1">
<thead><tr><th>ID</th><th>Title</th><th>Severity</th><th>Service</th><th>Status</th></tr></thead>
<tbody id="incident-body" data-state="ready">
{% for i in incidents %}
<tr class="incident-row" data-id="{{ i.id }}" data-severity="{{ i.severity }}" data-service="{{ i.service }}">
<td class="col-id">{{ i.id }}</td><td class="col-title">{{ i.title }}</td><td class="col-sev">{{ i.severity }}</td><td class="col-svc">{{ i.service }}</td><td class="col-status">{{ i.status }}</td></tr>
{% endfor %}
</tbody></table>
<div id="tooltip"></div>
<h2>Cluster status</h2>
<iframe id="status-frame" src="/status-widget" width="320" height="60"></iframe>
<p><a id="runbook-link" href="/runbook" target="_blank">Open runbook</a></p>
{% raw %}
<script>
function rowHtml(i) {
  return '<tr class="incident-row" data-id="' + i.id + '" data-severity="' + i.severity +
         '" data-service="' + i.service + '">' +
         '<td class="col-id">' + i.id + '</td><td class="col-title">' + i.title +
         '</td><td class="col-sev">' + i.severity + '</td><td class="col-svc">' + i.service +
         '</td><td class="col-status">' + i.status + '</td></tr>';
}
function applyFilter() {
  var v = document.getElementById('severity-filter').value;
  document.querySelectorAll('#incident-body tr').forEach(function (r) {
    r.style.display = (v === 'all' || r.dataset.severity === v) ? '' : 'none';
  });
}
function bindHover() {
  document.querySelectorAll('#incident-body tr').forEach(function (r) {
    r.addEventListener('mouseover', function () {
      var t = document.getElementById('tooltip');
      t.textContent = 'Service: ' + r.dataset.service;
      t.style.display = 'block';
    });
    r.addEventListener('mouseout', function () {
      document.getElementById('tooltip').style.display = 'none';
    });
  });
}
document.getElementById('severity-filter').addEventListener('change', applyFilter);
document.getElementById('refresh').addEventListener('click', function () {
  var body = document.getElementById('incident-body');
  body.setAttribute('data-state', 'loading');
  fetch('/api/incidents').then(function (r) { return r.json(); }).then(function (d) {
    setTimeout(function () {
      body.innerHTML = d.map(rowHtml).join('');
      body.setAttribute('data-state', 'ready');
      applyFilter();
      bindHover();
    }, 500);
  });
});
document.getElementById('ack-all').addEventListener('click', function () {
  if (confirm('Acknowledge all open incidents?')) {
    fetch('/api/ack', {method: 'POST'}).then(function (r) { return r.json(); }).then(function (d) {
      document.getElementById('ack-result').textContent = 'Acknowledged ' + d.acknowledged;
    });
  } else {
    document.getElementById('ack-result').textContent = 'Cancelled';
  }
});
setTimeout(function () {
  fetch('/api/metrics').then(function (r) { return r.json(); }).then(function (d) {
    document.getElementById('metrics').innerHTML =
      '<span id="cpu">' + d.cpu + '</span>% CPU, <span id="mem">' + d.mem +
      '</span>% MEM, <span id="error-rate">' + d.error_rate + '</span> err/s';
    document.getElementById('loading').remove();
  });
}, 300);
bindHover();
</script>
{% endraw %}
</body></html>"""

NEW_HTML = """<!doctype html>
<html><head><title>OpsBoard - New Incident</title></head>
<body>
<h1>New incident</h1>
<form method="post" action="/incidents/new" enctype="multipart/form-data" id="incident-form">
  <label>Title <input id="title" name="title" type="text"></label>
  <label>Severity
    <select id="severity" name="severity">
      <option value="critical">critical</option>
      <option value="major">major</option>
      <option value="minor" selected>minor</option>
    </select>
  </label>
  <label>Service <input id="service" name="service" type="text"></label>
  <label>Log attachment <input id="attachment" name="attachment" type="file"></label>
  <button id="submit-incident" type="submit">Create</button>
</form>
{% if error %}<div id="form-error">{{ error }}</div>{% endif %}
</body></html>"""

STATUS_HTML = """<!doctype html><html><body>
Cluster: <span id="cluster-status">HEALTHY</span> (<span id="node-count">3</span> nodes)
</body></html>"""

RUNBOOK_HTML = """<!doctype html><html><head><title>OpsBoard - Runbook</title></head>
<body><h1 id="runbook-title">Incident Runbook</h1>
<ol><li>Acknowledge the incident.</li><li>Check dashboards.</li><li>Escalate if SLO at risk.</li></ol>
</body></html>"""


def login_required(view):
    @wraps(view)
    def wrapper(*args, **kwargs):
        if "user" not in session:
            return redirect("/login")
        return view(*args, **kwargs)
    return wrapper


@app.route("/")
def index():
    return redirect("/dashboard" if "user" in session else "/login")


@app.route("/healthz")
def healthz():
    return Response("ok\n", mimetype="text/plain")


@app.route("/login", methods=["GET", "POST"])
def login():
    if request.method == "POST":
        username = request.form.get("username", "").strip()
        password = request.form.get("password", "")
        if not username or not password:
            return render_template_string(LOGIN_HTML, error="Username and password are required"), 400
        if USERS.get(username) != password:
            return render_template_string(LOGIN_HTML, error="Invalid username or password"), 401
        session["user"] = username
        return redirect("/dashboard")
    return render_template_string(LOGIN_HTML, error=None)


@app.route("/logout")
def logout():
    session.clear()
    return redirect("/login")


@app.route("/dashboard")
@login_required
def dashboard():
    flash = session.pop("flash", None)
    return render_template_string(DASHBOARD_HTML, user=session["user"],
                                  incidents=STATE["incidents"], flash=flash)


@app.route("/incidents/new", methods=["GET", "POST"])
@login_required
def new_incident():
    if request.method == "POST":
        title = request.form.get("title", "").strip()
        severity = request.form.get("severity", "minor")
        service = request.form.get("service", "").strip()
        error = None
        if not title:
            error = "Title is required"
        elif not service:
            error = "Service is required"
        elif severity not in ("critical", "major", "minor"):
            error = "Invalid severity"
        if error:
            return render_template_string(NEW_HTML, error=error), 400
        upload = request.files.get("attachment")
        attachment = secure_filename(upload.filename) if upload and upload.filename else ""
        with LOCK:
            iid = STATE["next_id"]
            STATE["next_id"] += 1
            STATE["incidents"].append({"id": iid, "title": title, "severity": severity,
                                       "service": service, "status": "open",
                                       "attachment": attachment})
        if attachment:
            upload.save(os.path.join(UPLOAD_DIR, f"{iid}_{attachment}"))
        msg = f"Incident #{iid} created"
        if attachment:
            msg += f" with attachment {attachment}"
        session["flash"] = msg
        return redirect("/dashboard")
    return render_template_string(NEW_HTML, error=None)


@app.route("/status-widget")
def status_widget():
    return STATUS_HTML


@app.route("/runbook")
def runbook():
    return RUNBOOK_HTML


@app.route("/api/incidents")
def api_incidents():
    return jsonify(STATE["incidents"])


@app.route("/api/metrics")
def api_metrics():
    time.sleep(STATE["latency_ms"] / 1000.0)
    return jsonify(cpu=round(random.uniform(20, 85), 1),
                   mem=round(random.uniform(40, 90), 1),
                   error_rate=round(random.uniform(0, 2), 2),
                   ts=int(time.time()))


@app.route("/api/ack", methods=["POST"])
@login_required
def api_ack():
    count = 0
    with LOCK:
        for inc in STATE["incidents"]:
            if inc["status"] == "open":
                inc["status"] = "acknowledged"
                count += 1
    return jsonify(acknowledged=count)


@app.route("/admin/latency", methods=["GET", "POST"])
def admin_latency():
    ms = int(request.args.get("ms", STATE["latency_ms"]))
    STATE["latency_ms"] = max(0, min(ms, 60000))
    return jsonify(latency_ms=STATE["latency_ms"])


@app.route("/admin/reset", methods=["POST"])
def admin_reset():
    global STATE
    with LOCK:
        STATE = fresh_state()
    return jsonify(reset=True)


if __name__ == "__main__":
    app.run(host="0.0.0.0", port=5000, threaded=True)
EOF
cat <<'EOF' > ~/selenium2-lab/app/Dockerfile
FROM python:3.11-slim
WORKDIR /app
RUN pip install --no-cache-dir flask==3.0.3
COPY app.py .
EXPOSE 5000
CMD ["python", "app.py"]
EOF
cat <<'EOF' > ~/selenium2-lab/docker-compose.yml
services:
  opsboard:
    build: ./app
    container_name: opsboard
    ports:
      - "5000:5000"
    healthcheck:
      test: ["CMD", "python", "-c", "import urllib.request; urllib.request.urlopen('http://localhost:5000/healthz')"]
      interval: 5s
      timeout: 3s
      retries: 10

  selenium-hub:
    image: selenium/hub:4.21.0
    container_name: selenium-hub
    ports:
      - "4442:4442"
      - "4443:4443"
      - "4444:4444"

  chrome:
    image: selenium/node-chrome:4.21.0
    shm_size: 1gb
    depends_on:
      - selenium-hub
    environment:
      - SE_EVENT_BUS_HOST=selenium-hub
      - SE_EVENT_BUS_PUBLISH_PORT=4442
      - SE_EVENT_BUS_SUBSCRIBE_PORT=4443
      - SE_NODE_MAX_SESSIONS=2
      - SE_NODE_OVERRIDE_MAX_SESSIONS=true

  firefox:
    image: selenium/node-firefox:4.21.0
    shm_size: 1gb
    depends_on:
      - selenium-hub
    environment:
      - SE_EVENT_BUS_HOST=selenium-hub
      - SE_EVENT_BUS_PUBLISH_PORT=4442
      - SE_EVENT_BUS_SUBSCRIBE_PORT=4443
      - SE_NODE_MAX_SESSIONS=2
      - SE_NODE_OVERRIDE_MAX_SESSIONS=true
EOF
cd ~/selenium2-lab
retry 3 $DC up -d --build
for i in $(seq 1 90); do
  curl -fsS http://localhost:4444/status 2>/dev/null | jq -e '.value.ready == true' >/dev/null && break
  sleep 2
done
sleep 10
$DC ps --format 'table {{.Service}}\t{{.Status}}'
curl -s http://localhost:5000/healthz
curl -s -o /dev/null -w '%{http_code} %{redirect_url}\n' -c /tmp/opsboard.cj \
     -d 'username=ops&password=ops123' http://localhost:5000/login
curl -s -o /dev/null -w '%{http_code}\n' -d 'username=ops&password=bad' http://localhost:5000/login
curl -s -b /tmp/opsboard.cj http://localhost:5000/dashboard | grep -c 'class="incident-row"'
curl -s -w '\ntotal=%{time_total}s\n' http://localhost:5000/api/metrics
$DC exec -T chrome getent hosts opsboard
$DC exec -T firefox getent hosts opsboard
curl -s http://localhost:4444/status | jq '{ready: .value.ready, nodes: [.value.nodes[] | {browser: .slots[0].stereotype.browserName, maxSessions, availability}]}'

log "Task 2: driver factory, smoke test, troubleshooting"
cat <<'EOF' > ~/selenium2-lab/framework/driver_factory.py
"""Single place where remote browsers are created."""
import os

from selenium import webdriver
from selenium.webdriver.remote.file_detector import LocalFileDetector

GRID_URL = os.environ.get("GRID_URL", "http://localhost:4444")


def build_options(browser: str, test_name: str = "adhoc"):
    browser = browser.lower()
    if browser == "chrome":
        opts = webdriver.ChromeOptions()
        opts.add_argument("--headless=new")
        opts.add_argument("--disable-dev-shm-usage")
        # Ask chromedriver to keep browser console logs (used in Task 8)
        opts.set_capability("goog:loggingPrefs", {"browser": "ALL"})
    elif browser == "firefox":
        opts = webdriver.FirefoxOptions()
        opts.add_argument("-headless")
    else:
        raise ValueError(f"Unsupported browser: {browser}")
    # Grid-specific capability: shows up as the session name in the Grid
    opts.set_capability("se:name", test_name)
    opts.page_load_strategy = "normal"
    return opts


def create_driver(browser: str = "chrome", test_name: str = "adhoc", grid_url: str = None):
    driver = webdriver.Remote(command_executor=grid_url or GRID_URL,
                              options=build_options(browser, test_name))
    # Upload local files to the remote node when send_keys() targets <input type=file>
    driver.file_detector = LocalFileDetector()
    driver.set_window_size(1366, 900)
    driver.set_page_load_timeout(30)
    return driver
EOF
cat <<'EOF' > ~/selenium2-lab/scripts/smoke_remote.py
#!/usr/bin/env python3
"""Open the login page on each browser in the Grid and capture screenshots."""
import os
import pathlib
import sys

from selenium.webdriver.common.by import By

from framework.driver_factory import create_driver

BASE_URL = os.environ.get("BASE_URL", "http://opsboard:5000")
ART = pathlib.Path(os.environ.get("LAB_HOME", ".")) / "artifacts"
ART.mkdir(exist_ok=True)


def smoke(browser: str) -> bool:
    driver = create_driver(browser, test_name=f"smoke-{browser}")
    try:
        caps = driver.capabilities
        print(f"[{browser}] session={driver.session_id} browserName={caps.get('browserName')} "
              f"version={caps.get('browserVersion')} platform={caps.get('platformName')}")
        driver.get(f"{BASE_URL}/login")
        print(f"[{browser}] title='{driver.title}' url={driver.current_url}")
        page_png = ART / f"smoke-{browser}.png"
        form_png = ART / f"login-form-{browser}.png"
        driver.save_screenshot(str(page_png))
        driver.find_element(By.ID, "login-form").screenshot(str(form_png))
        print(f"[{browser}] saved {page_png.name} and {form_png.name}")
        return driver.title == "OpsBoard - Login"
    finally:
        driver.quit()


if __name__ == "__main__":
    browsers = sys.argv[1:] or ["chrome", "firefox"]
    results = {b: smoke(b) for b in browsers}
    sys.exit(0 if all(results.values()) else 1)
EOF
cd ~/selenium2-lab && source env.sh && source .venv/bin/activate
python scripts/smoke_remote.py
# (a) Wrong Grid URL: the Python client cannot reach the hub
GRID_URL=http://localhost:4445 python scripts/smoke_remote.py chrome 2>&1 | grep -m1 -E "Connection refused|MaxRetryError"
# (b) Wrong app URL: "localhost" inside the browser container is the container itself
BASE_URL=http://localhost:5000 python scripts/smoke_remote.py chrome 2>&1 | grep -m1 -E "ERR_CONNECTION_REFUSED"
python - <<'EOF' &
import time
from framework.driver_factory import create_driver
d = create_driver("firefox", "observe-me"); time.sleep(8); d.quit()
EOF
sleep 5
curl -s http://localhost:4444/status | jq -r '.value.nodes[].slots[] | select(.session != null) | .session.capabilities["se:name"]'
wait
file artifacts/smoke-chrome.png artifacts/smoke-firefox.png artifacts/login-form-chrome.png
python scripts/smoke_remote.py chrome >/dev/null && echo "SMOKE OK"

log "Task 3: explicit waits and custom expected conditions"
cat <<'EOF' > ~/selenium2-lab/framework/waits.py
"""Explicit-wait helpers and custom expected conditions."""
from selenium.common.exceptions import NoSuchElementException, StaleElementReferenceException
from selenium.webdriver.support.ui import WebDriverWait

DEFAULT_TIMEOUT = 10


def wait(driver, timeout=DEFAULT_TIMEOUT, poll=0.25):
    return WebDriverWait(driver, timeout, poll_frequency=poll,
                         ignored_exceptions=(NoSuchElementException,
                                             StaleElementReferenceException))


class element_text_is_number:
    """Ready when the element's text is numeric. Returns the stripped text (truthy)."""

    def __init__(self, locator):
        self.locator = locator

    def __call__(self, driver):
        try:
            text = driver.find_element(*self.locator).text.strip()
        except (NoSuchElementException, StaleElementReferenceException):
            return False
        try:
            float(text)
        except ValueError:
            return False
        return text


class count_of_elements_at_least:
    """Ready when at least n elements match. Returns the list of elements."""

    def __init__(self, locator, n):
        self.locator = locator
        self.n = n

    def __call__(self, driver):
        elements = driver.find_elements(*self.locator)
        return elements if len(elements) >= self.n else False
EOF
cat <<'EOF' > ~/selenium2-lab/tests/unit/test_waits_unit.py
import pytest
from selenium.common.exceptions import NoSuchElementException, TimeoutException
from selenium.webdriver.common.by import By
from selenium.webdriver.support.ui import WebDriverWait

from framework.waits import count_of_elements_at_least, element_text_is_number


class FakeElement:
    def __init__(self, text=""):
        self.text = text


class FakeDriver:
    """Returns successive texts per find_element call; None means 'not in the DOM'."""

    def __init__(self, texts=(None,), count=0):
        self.texts = list(texts)
        self.count = count

    def find_element(self, by, value):
        text = self.texts.pop(0) if len(self.texts) > 1 else self.texts[0]
        if text is None:
            raise NoSuchElementException(f"no {value}")
        return FakeElement(text)

    def find_elements(self, by, value):
        return [FakeElement() for _ in range(self.count)]


LOC = (By.ID, "cpu")


def test_missing_element_is_not_ready():
    assert element_text_is_number(LOC)(FakeDriver([None])) is False


def test_non_numeric_text_is_not_ready():
    assert element_text_is_number(LOC)(FakeDriver(["Loading..."])) is False


def test_zero_is_returned_as_truthy_text():
    result = element_text_is_number(LOC)(FakeDriver([" 0.0 "]))
    assert result == "0.0" and bool(result)


def test_wait_until_number_appears():
    drv = FakeDriver([None, "", "n/a", "42.5"])
    assert WebDriverWait(drv, 2, poll_frequency=0.01).until(element_text_is_number(LOC)) == "42.5"


def test_count_at_least():
    assert count_of_elements_at_least(LOC, 3)(FakeDriver(count=2)) is False
    assert len(count_of_elements_at_least(LOC, 3)(FakeDriver(count=4))) == 4


def test_count_times_out():
    with pytest.raises(TimeoutException):
        WebDriverWait(FakeDriver(count=1), 0.2, poll_frequency=0.05).until(
            count_of_elements_at_least(LOC, 2))
EOF
cat <<'EOF' > ~/selenium2-lab/pytest.ini
[pytest]
pythonpath = .
testpaths = tests
addopts = -ra -m "not demo_failure"
markers =
    demo_failure: deliberately failing test used to demonstrate failure artefacts
    smoke: fast critical-path tests
EOF
cd ~/selenium2-lab && python -m pytest -q tests/unit/test_waits_unit.py
cat <<'EOF' > ~/selenium2-lab/scripts/waits_demo.py
#!/usr/bin/env python3
"""Naive vs implicit vs explicit waits on the delayed metrics panel."""
import os
import time

from selenium.common.exceptions import NoSuchElementException, TimeoutException
from selenium.webdriver.common.by import By
from selenium.webdriver.support import expected_conditions as EC

from framework.driver_factory import create_driver
from framework.waits import element_text_is_number, wait

BASE = os.environ.get("BASE_URL", "http://opsboard:5000")
CPU = (By.ID, "cpu")

driver = create_driver("chrome", "waits-demo")
try:
    driver.get(f"{BASE}/login")
    driver.find_element(By.ID, "username").send_keys("ops")
    driver.find_element(By.ID, "password").send_keys("ops123")
    driver.find_element(By.ID, "login-btn").click()
    wait(driver).until(EC.url_contains("/dashboard"))

    # 1. Naive: the page has loaded, but the AJAX content has not arrived yet
    try:
        print(f"[naive]    cpu={driver.find_element(*CPU).text}")
    except NoSuchElementException:
        print("[naive]    NoSuchElementException: #cpu is not in the DOM yet")

    # 2. Implicit wait: every find_element polls up to N seconds (global side effect)
    driver.get(f"{BASE}/dashboard")
    driver.implicitly_wait(5)
    t0 = time.perf_counter()
    cpu = driver.find_element(*CPU).text
    print(f"[implicit] cpu={cpu} found after {time.perf_counter() - t0:.2f}s")
    driver.implicitly_wait(0)   # never mix implicit and explicit waits

    # 3. Explicit waits: precise conditions, per call
    driver.get(f"{BASE}/dashboard")
    t0 = time.perf_counter()
    wait(driver).until(EC.invisibility_of_element_located((By.ID, "loading")))
    cpu = wait(driver).until(element_text_is_number(CPU))
    print(f"[explicit] cpu={cpu} after {time.perf_counter() - t0:.2f}s")

    # 4. Explicit wait that is too short: fails fast and loudly
    driver.get(f"{BASE}/dashboard")
    try:
        wait(driver, timeout=0.5).until(element_text_is_number(CPU))
    except TimeoutException:
        print("[timeout]  TimeoutException after 0.5s, as expected")
finally:
    driver.quit()
EOF
python scripts/waits_demo.py
python -m pytest -q tests/unit/test_waits_unit.py && python scripts/waits_demo.py | grep -c -E "^\[(naive|implicit|explicit|timeout)\]"

log "Task 4: Page Objects and pytest fixtures"
cat <<'EOF' > ~/selenium2-lab/framework/pages/base_page.py
from selenium.webdriver.support import expected_conditions as EC

from framework.waits import wait


class BasePage:
    path = "/"

    def __init__(self, driver, base_url):
        self.driver = driver
        self.base_url = base_url.rstrip("/")

    def open(self):
        self.driver.get(self.base_url + self.path)
        return self

    def find(self, locator, timeout=10):
        return wait(self.driver, timeout).until(EC.presence_of_element_located(locator))

    def find_visible(self, locator, timeout=10):
        return wait(self.driver, timeout).until(EC.visibility_of_element_located(locator))

    def click(self, locator, timeout=10):
        wait(self.driver, timeout).until(EC.element_to_be_clickable(locator)).click()

    def type(self, locator, text):
        element = self.find_visible(locator)
        element.clear()
        element.send_keys(text)

    @property
    def title(self):
        return self.driver.title
EOF
cat <<'EOF' > ~/selenium2-lab/framework/pages/login_page.py
from selenium.webdriver.common.by import By
from selenium.webdriver.support import expected_conditions as EC

from framework.pages.base_page import BasePage
from framework.pages.dashboard_page import DashboardPage
from framework.waits import wait


class LoginPage(BasePage):
    path = "/login"
    USERNAME = (By.ID, "username")
    PASSWORD = (By.ID, "password")
    SUBMIT = (By.ID, "login-btn")
    ERROR = (By.ID, "error")

    def login_as(self, username, password):
        self.type(self.USERNAME, username)
        self.type(self.PASSWORD, password)
        self.click(self.SUBMIT)
        return self

    def login_ok(self, username, password) -> DashboardPage:
        self.login_as(username, password)
        wait(self.driver).until(EC.url_contains("/dashboard"))
        return DashboardPage(self.driver, self.base_url)

    def error_text(self):
        return self.find_visible(self.ERROR).text
EOF
cat <<'EOF' > ~/selenium2-lab/framework/pages/dashboard_page.py
from selenium.webdriver.common.by import By
from selenium.webdriver.support import expected_conditions as EC
from selenium.webdriver.support.ui import Select

from framework.pages.base_page import BasePage
from framework.waits import element_text_is_number, wait


class DashboardPage(BasePage):
    path = "/dashboard"
    CURRENT_USER = (By.ID, "current-user")
    FLASH = (By.ID, "flash")
    LOADING = (By.ID, "loading")
    CPU = (By.ID, "cpu")
    MEM = (By.ID, "mem")
    ERROR_RATE = (By.ID, "error-rate")
    TBODY = (By.ID, "incident-body")
    ROWS = (By.CSS_SELECTOR, "#incident-body tr.incident-row")
    TITLE_CELL = (By.CSS_SELECTOR, "td.col-title")
    FILTER = (By.ID, "severity-filter")
    REFRESH = (By.ID, "refresh")
    ACK_ALL = (By.ID, "ack-all")
    ACK_RESULT = (By.ID, "ack-result")
    TOOLTIP = (By.ID, "tooltip")
    STATUS_FRAME = (By.ID, "status-frame")
    RUNBOOK_LINK = (By.ID, "runbook-link")
    NEW_INCIDENT = (By.ID, "new-incident")

    def current_user(self):
        return self.find_visible(self.CURRENT_USER).text

    def flash_text(self):
        return self.find_visible(self.FLASH).text

    def wait_for_metrics(self, timeout=10):
        w = wait(self.driver, timeout)
        w.until(EC.invisibility_of_element_located(self.LOADING))
        return {
            "cpu": float(w.until(element_text_is_number(self.CPU))),
            "mem": float(w.until(element_text_is_number(self.MEM))),
            "error_rate": float(w.until(element_text_is_number(self.ERROR_RATE))),
        }

    def incident_rows(self):
        self.find(self.TBODY)
        return self.driver.find_elements(*self.ROWS)

    def filter_by_severity(self, severity):
        Select(self.find_visible(self.FILTER)).select_by_value(severity)

    def visible_severities(self):
        return [r.get_attribute("data-severity") for r in self.incident_rows() if r.is_displayed()]

    def incident_titles(self):
        return [r.find_element(*self.TITLE_CELL).get_property("textContent").strip()
                for r in self.incident_rows()]

    def refresh_incidents(self):
        """Click Refresh and wait until the table has been re-rendered."""
        rows = self.incident_rows()
        old_first = rows[0] if rows else None
        self.click(self.REFRESH)
        if old_first is not None:
            wait(self.driver).until(EC.staleness_of(old_first))
        wait(self.driver).until(
            lambda d: d.find_element(*self.TBODY).get_attribute("data-state") == "ready")
        return self.incident_rows()
EOF
cat <<'EOF' > ~/selenium2-lab/conftest.py
import os
import pathlib
import re

import pytest
import requests

from framework.driver_factory import create_driver
from framework.pages.dashboard_page import DashboardPage
from framework.pages.login_page import LoginPage

ARTIFACTS = pathlib.Path(__file__).resolve().parent / "artifacts"


def pytest_addoption(parser):
    parser.addoption("--browser", default="chrome", choices=["chrome", "firefox"])
    parser.addoption("--base-url", default=os.environ.get("BASE_URL", "http://opsboard:5000"))
    parser.addoption("--api-url", default=os.environ.get("API_URL", "http://localhost:5000"))
    parser.addoption("--grid-url", default=os.environ.get("GRID_URL", "http://localhost:4444"))


def pytest_configure(config):
    ARTIFACTS.mkdir(exist_ok=True)


@pytest.fixture(scope="session")
def browser_name(request):
    return request.config.getoption("--browser")


@pytest.fixture(scope="session")
def base_url(request):
    return request.config.getoption("--base-url")


@pytest.fixture(scope="session")
def api_url(request):
    return request.config.getoption("--api-url")


@pytest.hookimpl(hookwrapper=True)
def pytest_runtest_makereport(item, call):
    """Attach each phase's report to the test item so fixtures can see the outcome."""
    outcome = yield
    report = outcome.get_result()
    setattr(item, "rep_" + report.when, report)


@pytest.fixture
def driver(request, browser_name):
    drv = create_driver(browser_name, test_name=request.node.nodeid,
                        grid_url=request.config.getoption("--grid-url"))
    yield drv
    report = getattr(request.node, "rep_call", None)
    if report is not None and report.failed:
        safe = re.sub(r"[^A-Za-z0-9_.-]+", "_", request.node.nodeid)
        try:
            drv.switch_to.default_content()
        except Exception:
            pass
        drv.save_screenshot(str(ARTIFACTS / f"FAILED_{browser_name}_{safe}.png"))
        (ARTIFACTS / f"FAILED_{browser_name}_{safe}.html").write_text(drv.page_source)
    drv.quit()


@pytest.fixture
def dashboard(driver, base_url) -> DashboardPage:
    """Logged-in dashboard via the real UI login flow."""
    return LoginPage(driver, base_url).open().login_ok("ops", "ops123")


@pytest.fixture
def api_session_cookie(api_url):
    """Log in over HTTP (no browser) and return the Flask session cookie value."""
    s = requests.Session()
    r = s.post(f"{api_url}/login", data={"username": "ops", "password": "ops123"},
               allow_redirects=False, timeout=5)
    assert r.status_code == 302, r.status_code
    return s.cookies.get("session")


@pytest.fixture
def fast_dashboard(driver, base_url, api_session_cookie) -> DashboardPage:
    """Logged-in dashboard by injecting the session cookie (skips the login UI)."""
    driver.get(f"{base_url}/healthz")          # must be on the cookie's domain first
    driver.add_cookie({"name": "session", "value": api_session_cookie, "path": "/"})
    page = DashboardPage(driver, base_url).open()
    assert page.current_user() == "ops"
    return page
EOF
cat <<'EOF' > ~/selenium2-lab/tests/test_login.py
import pytest

from framework.pages.login_page import LoginPage


@pytest.mark.smoke
def test_valid_login_shows_user(dashboard):
    assert dashboard.current_user() == "ops"
    assert dashboard.title == "OpsBoard - Dashboard"


@pytest.mark.parametrize("user,pwd,message", [
    ("ops", "wrong", "Invalid username or password"),
    ("nobody", "ops123", "Invalid username or password"),
    ("", "", "Username and password are required"),
])
def test_invalid_login(driver, base_url, user, pwd, message):
    page = LoginPage(driver, base_url).open().login_as(user, pwd)
    assert page.error_text() == message
    assert "/login" in driver.current_url
EOF
cat <<'EOF' > ~/selenium2-lab/tests/test_dashboard.py
import pytest


@pytest.mark.smoke
def test_metrics_panel_loads(dashboard):
    m = dashboard.wait_for_metrics()
    assert 0 <= m["cpu"] <= 100
    assert 0 <= m["mem"] <= 100
    assert m["error_rate"] >= 0


def test_filter_by_severity(dashboard):
    dashboard.filter_by_severity("critical")
    severities = dashboard.visible_severities()
    assert severities, "expected at least one critical incident"
    assert set(severities) == {"critical"}


def test_titles_include_hidden_rows(dashboard):
    dashboard.filter_by_severity("minor")
    titles = dashboard.incident_titles()
    assert "Disk usage above 90% on db-01" in titles      # critical row, currently hidden
    assert "Certificate expires in 14 days" in titles
EOF
cd ~/selenium2-lab && python -m pytest tests/test_login.py tests/test_dashboard.py -v
python -m pytest -q tests/test_login.py tests/test_dashboard.py --browser firefox
grep -c "By\." tests/test_login.py tests/test_dashboard.py

log "Task 5: advanced interactions and the stale element trap"
cat <<'EOF' > ~/selenium2-lab/tests/test_interactions.py
from selenium.webdriver.common.action_chains import ActionChains
from selenium.webdriver.common.by import By
from selenium.webdriver.support import expected_conditions as EC

from framework.waits import wait


def test_confirm_dialog_dismiss_then_accept(dashboard, driver):
    dashboard.click(dashboard.ACK_ALL)
    alert = wait(driver).until(EC.alert_is_present())
    assert alert.text == "Acknowledge all open incidents?"
    alert.dismiss()
    wait(driver).until(EC.text_to_be_present_in_element(dashboard.ACK_RESULT, "Cancelled"))

    dashboard.click(dashboard.ACK_ALL)
    wait(driver).until(EC.alert_is_present()).accept()
    wait(driver).until(EC.text_to_be_present_in_element(dashboard.ACK_RESULT, "Acknowledged"))


def test_iframe_cluster_status(dashboard, driver):
    wait(driver).until(EC.frame_to_be_available_and_switch_to_it(dashboard.STATUS_FRAME))
    assert driver.find_element(By.ID, "cluster-status").text == "HEALTHY"
    driver.switch_to.default_content()
    assert dashboard.current_user() == "ops"     # back in the top-level document


def test_runbook_opens_in_new_window(dashboard, driver):
    main = driver.current_window_handle
    dashboard.click(dashboard.RUNBOOK_LINK)
    wait(driver).until(EC.number_of_windows_to_be(2))
    new = [h for h in driver.window_handles if h != main][0]
    driver.switch_to.window(new)
    wait(driver).until(EC.title_is("OpsBoard - Runbook"))
    assert "Incident Runbook" in driver.find_element(By.ID, "runbook-title").text
    driver.close()
    driver.switch_to.window(main)
    assert driver.title == "OpsBoard - Dashboard"


def test_hover_shows_service_tooltip(dashboard, driver):
    row = dashboard.incident_rows()[0]
    ActionChains(driver).move_to_element(row).perform()
    tip = wait(driver).until(EC.visibility_of_element_located(dashboard.TOOLTIP))
    assert tip.text == "Service: " + row.get_attribute("data-service")


def test_javascript_execution(dashboard, driver):
    js_count = driver.execute_script("return document.querySelectorAll('#incident-body tr').length;")
    assert js_count == len(dashboard.incident_rows())
    last = dashboard.incident_rows()[-1]
    driver.execute_script(
        "arguments[0].scrollIntoView({block: 'center'}); arguments[0].style.outline = '3px solid red';",
        last)
    assert driver.execute_script("return arguments[0].dataset.severity;", last) in {
        "critical", "major", "minor"}
EOF
cd ~/selenium2-lab && python -m pytest -q tests/test_interactions.py
cat <<'EOF' > ~/selenium2-lab/tests/test_refresh.py
from framework.waits import wait


def test_refresh_keeps_first_incident(dashboard, driver):
    first = dashboard.incident_rows()[0]
    before = first.text
    dashboard.click(dashboard.REFRESH)
    wait(driver).until(
        lambda d: d.find_element(*dashboard.TBODY).get_attribute("data-state") == "ready")
    assert first.text == before          # BUG: 'first' points to a node that was replaced
EOF
python -m pytest -q tests/test_refresh.py 2>&1 | grep -E "StaleElementReference|failed|passed"
ls artifacts/ | grep FAILED_chrome_tests_test_refresh
grep data-state artifacts/FAILED_chrome_tests_test_refresh*.html | head -3
cat <<'EOF' > ~/selenium2-lab/tests/test_refresh.py
def test_refresh_keeps_first_incident(dashboard):
    first_id = dashboard.incident_rows()[0].get_attribute("data-id")
    rows = dashboard.refresh_incidents()        # waits for staleness_of(old) + data-state=ready
    assert rows, "table empty after refresh"
    assert rows[0].get_attribute("data-id") == first_id


def test_refresh_preserves_filter(dashboard):
    dashboard.filter_by_severity("major")
    dashboard.refresh_incidents()
    assert set(dashboard.visible_severities()) == {"major"}
EOF
python -m pytest -q tests/test_refresh.py
python -m pytest -q tests/test_interactions.py tests/test_refresh.py --browser firefox

log "Task 6: data-driven incident creation, cookie login, upload, API cross-check"
cat <<'EOF' > ~/selenium2-lab/data/incidents.csv
case_id,title,severity,service,attach_log,expect_ok,expected_error
valid-critical-db,Replication lag on db-02,critical,postgres,yes,true,
valid-major-api,5xx spike on payments API,major,payments,no,true,
valid-minor-cert,Expiring TLS cert on edge,minor,ingress,yes,true,
missing-title,,major,payments,no,false,Title is required
missing-service,Queue backlog growing,minor,,no,false,Service is required
EOF
cat <<'EOF' > ~/selenium2-lab/framework/pages/incident_form_page.py
from selenium.webdriver.common.by import By
from selenium.webdriver.support.ui import Select

from framework.pages.base_page import BasePage


class NewIncidentPage(BasePage):
    path = "/incidents/new"
    TITLE = (By.ID, "title")
    SEVERITY = (By.ID, "severity")
    SERVICE = (By.ID, "service")
    ATTACHMENT = (By.ID, "attachment")
    SUBMIT = (By.ID, "submit-incident")
    ERROR = (By.ID, "form-error")

    def create(self, title, severity, service, attachment_path=None):
        self.type(self.TITLE, title)
        Select(self.find_visible(self.SEVERITY)).select_by_value(severity)
        self.type(self.SERVICE, service)
        if attachment_path:
            self.find(self.ATTACHMENT).send_keys(attachment_path)
        self.click(self.SUBMIT)
        return self

    def error_text(self):
        return self.find_visible(self.ERROR).text
EOF
cat <<'EOF' > ~/selenium2-lab/tests/test_incidents.py
import csv
import pathlib
import re
import uuid

import pytest
import requests
from selenium.webdriver.support import expected_conditions as EC

from framework.pages.dashboard_page import DashboardPage
from framework.pages.incident_form_page import NewIncidentPage
from framework.waits import wait

CSV_FILE = pathlib.Path(__file__).resolve().parent.parent / "data" / "incidents.csv"


def load_cases():
    with CSV_FILE.open(newline="") as fh:
        return [pytest.param(row, id=row["case_id"]) for row in csv.DictReader(fh)]


@pytest.mark.parametrize("case", load_cases())
def test_create_incident(case, fast_dashboard, driver, base_url, api_url, tmp_path):
    # Unique titles keep tests independent when they run in parallel
    title = f"{case['title']} [{uuid.uuid4().hex[:6]}]" if case["title"] else ""
    attachment = None
    if case["attach_log"] == "yes":
        attachment = tmp_path / f"{case['case_id']}.log"
        attachment.write_text("2024-05-01T10:00:00Z ERROR upstream timeout\n" * 50)

    form = NewIncidentPage(driver, base_url).open()
    form.create(title, case["severity"], case["service"],
                str(attachment) if attachment else None)

    if case["expect_ok"] == "true":
        wait(driver).until(EC.url_contains("/dashboard"))
        page = DashboardPage(driver, base_url)
        flash = page.flash_text()
        assert re.match(r"^Incident #\d+ created", flash), flash
        if attachment:
            assert flash.endswith(f"with attachment {attachment.name}")
        # Cross-check the UI action against the backend API (host-side URL)
        api = requests.get(f"{api_url}/api/incidents", timeout=5).json()
        match = [i for i in api if i["title"] == title]
        assert len(match) == 1
        assert match[0]["severity"] == case["severity"]
        assert match[0]["service"] == case["service"]
        assert match[0]["attachment"] == (attachment.name if attachment else "")
        assert title in page.incident_titles()
    else:
        assert form.error_text() == case["expected_error"]
        assert driver.current_url.endswith("/incidents/new")
EOF
cd ~/selenium2-lab && python -m pytest tests/test_incidents.py -v
$DC exec -T opsboard ls /tmp/uploads | grep -E "valid-(critical-db|minor-cert)\.log" | head -2
python -m pytest -q --durations=0 tests/test_login.py::test_valid_login_shows_user "tests/test_incidents.py::test_create_incident[missing-title]" 2>&1 | grep setup
python -m pytest -q tests/test_incidents.py --browser firefox
curl -s http://localhost:5000/api/incidents | jq '[.[] | select(.attachment != "")] | length'

log "Task 7: parallel cross-browser execution, Grid observability, reporting"
cd ~/selenium2-lab
time python -m pytest -q --browser chrome
python -m pytest -q -n 4 --browser chrome > /tmp/parallel.log 2>&1 &
sleep 12
curl -s -X POST http://localhost:4444/graphql -H 'Content-Type: application/json' \
  -d '{"query":"{ grid { nodeCount maxSession sessionCount sessionQueueSize } }"}' | jq -c .data.grid
wait
tail -1 /tmp/parallel.log
cat <<'EOF' > ~/selenium2-lab/scripts/summarise_junit.py
#!/usr/bin/env python3
"""Summarise pytest JUnit XML reports; --strict exits 1 on any failure/error."""
import argparse
import sys
import xml.etree.ElementTree as ET


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--strict", action="store_true")
    ap.add_argument("reports", nargs="+")
    args = ap.parse_args()
    bad = 0
    for path in args.reports:
        root = ET.parse(path).getroot()
        suites = [root] if root.tag == "testsuite" else list(root.iter("testsuite"))
        for s in suites:
            failures, errors = int(s.get("failures", 0)), int(s.get("errors", 0))
            bad += failures + errors
            print(f"{path}: tests={s.get('tests')} failures={failures} errors={errors} "
                  f"skipped={s.get('skipped')} time={float(s.get('time', 0)):.1f}s")
            cases = sorted(s.iter("testcase"), key=lambda c: float(c.get("time", 0)), reverse=True)
            for c in cases[:3]:
                print(f"    slowest: {c.get('classname')}::{c.get('name')} {float(c.get('time', 0)):.2f}s")
    return 1 if (args.strict and bad) else 0


if __name__ == "__main__":
    sys.exit(main())
EOF
cat <<'EOF' > ~/selenium2-lab/scripts/run_matrix.sh
#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
for b in chrome firefox; do
  echo "=== $b ==="
  python -m pytest -q -n 2 --browser "$b" --junitxml="artifacts/junit-$b.xml"
done
python scripts/summarise_junit.py --strict artifacts/junit-chrome.xml artifacts/junit-firefox.xml
EOF
chmod +x ~/selenium2-lab/scripts/*.sh ~/selenium2-lab/scripts/*.py
./scripts/run_matrix.sh
cat <<'EOF' > ~/selenium2-lab/tests/test_demo_failure.py
import pytest
from selenium.webdriver.common.by import By


@pytest.mark.demo_failure
def test_cluster_reports_degraded(dashboard, driver):
    """Deliberately wrong expectation: demonstrates screenshot + DOM capture on failure."""
    driver.switch_to.frame(driver.find_element(*dashboard.STATUS_FRAME))
    assert driver.find_element(By.ID, "cluster-status").text == "DEGRADED"
EOF
python -m pytest -q --collect-only | tail -1
python -m pytest -q -m demo_failure 2>&1 | grep -E "^FAILED|failed"
ls artifacts/ | grep demo_failure
python scripts/summarise_junit.py --strict artifacts/junit-chrome.xml artifacts/junit-firefox.xml >/dev/null && echo "MATRIX GREEN"
file artifacts/FAILED_chrome_tests_test_demo_failure.py_test_cluster_reports_degraded.png

log "Task 8: synthetic monitoring, SLOs, fault injection"
cat <<'EOF' > ~/selenium2-lab/framework/slo.py
"""SLO evaluation for synthetic journeys."""


def evaluate_slo(steps, slo):
    breaches = []
    for name, threshold in slo.items():
        value = steps.get(name)
        if value is None or value > threshold:
            breaches.append({"step": name, "value": value, "threshold": threshold})
    return breaches
EOF
cat <<'EOF' > ~/selenium2-lab/tests/unit/test_slo_unit.py
from framework.slo import evaluate_slo

SLO = {"login_s": 3.0, "metrics_s": 2.0}


def test_healthy():
    assert evaluate_slo({"login_s": 1.0, "metrics_s": 1.5}, SLO) == []


def test_breach():
    assert evaluate_slo({"login_s": 1.0, "metrics_s": 3.4}, SLO) == [
        {"step": "metrics_s", "value": 3.4, "threshold": 2.0}]


def test_missing_step_is_breach():
    assert evaluate_slo({"login_s": 1.0}, SLO) == [
        {"step": "metrics_s", "value": None, "threshold": 2.0}]


def test_boundary_is_not_breach():
    assert evaluate_slo({"login_s": 3.0, "metrics_s": 2.0}, SLO) == []
EOF
cd ~/selenium2-lab && python -m pytest -q tests/unit/test_slo_unit.py
cat <<'EOF' > ~/selenium2-lab/scripts/synthetic_monitor.py
#!/usr/bin/env python3
"""Synthetic user-journey monitor for OpsBoard.
Exit codes: 0 = healthy, 1 = journey failed, 2 = SLO breach."""
import argparse
import datetime
import json
import os
import pathlib
import sys
import time

from selenium.common.exceptions import TimeoutException, WebDriverException
from selenium.webdriver.support import expected_conditions as EC

from framework.driver_factory import create_driver
from framework.pages.login_page import LoginPage
from framework.slo import evaluate_slo
from framework.waits import wait

SLO = {"login_s": 3.0, "metrics_s": 2.0, "runbook_s": 3.0}

NAV_JS = """
const n = performance.getEntriesByType('navigation')[0];
return {ttfb_ms: n.responseStart - n.requestStart,
        dom_ms: n.domContentLoadedEventEnd - n.startTime,
        load_ms: n.loadEventEnd - n.startTime};
"""
RES_JS = ("return performance.getEntriesByType('resource')"
          ".filter(e => e.name.indexOf('/api/metrics') !== -1)"
          ".map(e => Math.round(e.duration));")


def run_journey(browser, base_url):
    result = {"ts": datetime.datetime.now(datetime.timezone.utc).isoformat(timespec="seconds"),
              "browser": browser, "steps": {}, "ok": True, "error": None}
    driver = create_driver(browser, "synthetic-monitor")
    try:
        t0 = time.perf_counter()
        dash = LoginPage(driver, base_url).open().login_ok("ops", "ops123")
        result["steps"]["login_s"] = round(time.perf_counter() - t0, 3)
        result["nav_timing"] = {k: round(v, 1) for k, v in driver.execute_script(NAV_JS).items()}

        t1 = time.perf_counter()
        dash.wait_for_metrics(timeout=10)
        result["steps"]["metrics_s"] = round(time.perf_counter() - t1, 3)
        result["api_metrics_ms"] = driver.execute_script(RES_JS)

        t2 = time.perf_counter()
        main = driver.current_window_handle
        dash.click(dash.RUNBOOK_LINK)
        wait(driver).until(EC.number_of_windows_to_be(2))
        driver.switch_to.window([h for h in driver.window_handles if h != main][0])
        wait(driver).until(EC.title_is("OpsBoard - Runbook"))
        result["steps"]["runbook_s"] = round(time.perf_counter() - t2, 3)
        driver.close()
        driver.switch_to.window(main)

        try:   # Chrome only; Firefox does not support the log endpoint
            logs = driver.get_log("browser")
            result["console_errors"] = sum(1 for e in logs if e.get("level") == "SEVERE")
        except Exception:
            result["console_errors"] = None
    except (TimeoutException, WebDriverException) as exc:
        result["ok"] = False
        result["error"] = type(exc).__name__
    finally:
        driver.quit()
    return result


def to_prometheus(result, breaches):
    b = result["browser"]
    lines = ["# HELP opsboard_synthetic_step_seconds Duration of each synthetic journey step.",
             "# TYPE opsboard_synthetic_step_seconds gauge"]
    for step, value in result["steps"].items():
        name = step.removesuffix("_s")
        lines.append(f'opsboard_synthetic_step_seconds{{browser="{b}",step="{name}"}} {value}')
    lines += ["# HELP opsboard_synthetic_success 1 if the journey completed.",
              "# TYPE opsboard_synthetic_success gauge",
              f'opsboard_synthetic_success{{browser="{b}"}} {1 if result["ok"] else 0}',
              "# HELP opsboard_synthetic_slo_breaches Number of SLO breaches in the last run.",
              "# TYPE opsboard_synthetic_slo_breaches gauge",
              f'opsboard_synthetic_slo_breaches{{browser="{b}"}} {len(breaches)}',
              "# TYPE opsboard_synthetic_last_run_timestamp_seconds gauge",
              f'opsboard_synthetic_last_run_timestamp_seconds{{browser="{b}"}} {int(time.time())}']
    return "\n".join(lines) + "\n"


def main():
    lab = os.environ.get("LAB_HOME", ".")
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--browser", default="chrome", choices=["chrome", "firefox"])
    ap.add_argument("--base-url", default=os.environ.get("BASE_URL", "http://opsboard:5000"))
    ap.add_argument("--jsonl", default=f"{lab}/artifacts/synthetic.jsonl")
    ap.add_argument("--prom", default=f"{lab}/artifacts/synthetic.prom")
    args = ap.parse_args()

    result = run_journey(args.browser, args.base_url)
    breaches = evaluate_slo(result["steps"], SLO)
    result["breaches"] = breaches
    pathlib.Path(args.jsonl).parent.mkdir(parents=True, exist_ok=True)
    with open(args.jsonl, "a") as fh:
        fh.write(json.dumps(result) + "\n")
    pathlib.Path(args.prom).write_text(to_prometheus(result, breaches))

    status = "FAIL" if not result["ok"] else ("SLO_BREACH" if breaches else "OK")
    print(f"{status} browser={args.browser} steps={json.dumps(result['steps'])} "
          f"breaches={len(breaches)} error={result['error']}")
    if not result["ok"]:
        return 1
    return 2 if breaches else 0


if __name__ == "__main__":
    sys.exit(main())
EOF
chmod +x ~/selenium2-lab/scripts/synthetic_monitor.py
cd ~/selenium2-lab && rm -f artifacts/synthetic.jsonl
for i in 1 2 3; do python scripts/synthetic_monitor.py; echo "exit=$?"; done
curl -s "http://localhost:5000/admin/latency?ms=3000"
python scripts/synthetic_monitor.py; echo "exit=$?"

curl -s "http://localhost:5000/admin/latency?ms=12000"
python scripts/synthetic_monitor.py; echo "exit=$?"

curl -s "http://localhost:5000/admin/latency?ms=800"
python scripts/synthetic_monitor.py; echo "exit=$?"
jq -r '[.ts, .browser, (if .ok then "ok" else "FAIL" end), (.steps.metrics_s // "n/a"), (.api_metrics_ms // [] | tostring), (.breaches | length)] | @tsv' artifacts/synthetic.jsonl
cat artifacts/synthetic.prom
jq -s '[.[] | .steps.metrics_s | select(. != null)] | {runs: length, p_max: max, mean: (add/length)}' artifacts/synthetic.jsonl
python scripts/synthetic_monitor.py --browser firefox; echo "exit=$?"
jq -s -e 'map(select((.breaches | length) > 0)) | length >= 2' artifacts/synthetic.jsonl
grep -c '^opsboard_synthetic_' artifacts/synthetic.prom

log "Validation"
cat <<'EOF' > ~/selenium2-lab/validate.sh
#!/usr/bin/env bash
# Final validation for the Python Selenium II lab
cd "$HOME/selenium2-lab" || exit 1
source env.sh
source .venv/bin/activate
curl -s "http://localhost:5000/admin/latency?ms=800" >/dev/null
if docker info >/dev/null 2>&1; then DC="docker compose"; else DC="sudo docker compose"; fi

PASS=0; FAIL=0
check() {
  local desc="$1"; shift
  if "$@" >/dev/null 2>&1; then echo "[PASS] $desc"; PASS=$((PASS+1));
  else echo "[FAIL] $desc"; FAIL=$((FAIL+1)); fi
}

check "T1 OpsBoard /healthz responds"          curl -fsS http://localhost:5000/healthz
check "T1 Grid ready"                           bash -c 'curl -fsS http://localhost:4444/status | jq -e ".value.ready == true"'
check "T1 Grid has chrome + firefox nodes"      bash -c 'curl -fsS http://localhost:4444/status | jq -e "[.value.nodes[].slots[0].stereotype.browserName] | sort == [\"chrome\",\"firefox\"]"'
check "T2 smoke screenshots are PNG"            bash -c 'file artifacts/smoke-chrome.png artifacts/smoke-firefox.png | grep -c "PNG image data" | grep -qx 2'
check "T2 remote smoke run (chrome)"            python scripts/smoke_remote.py chrome
check "T3 custom wait conditions"               python -m pytest -q tests/unit/test_waits_unit.py
check "T4 POM login + dashboard tests"          python -m pytest -q tests/test_login.py tests/test_dashboard.py
check "T4 no raw locators in tests"             bash -c '! grep -q "By\." tests/test_login.py tests/test_dashboard.py'
check "T5 interactions + stale-safe refresh"    python -m pytest -q tests/test_interactions.py tests/test_refresh.py
check "T6 data-driven incidents (chrome)"       python -m pytest -q tests/test_incidents.py
check "T6 uploads reached the server"           bash -c "$DC exec -T opsboard ls /tmp/uploads | grep -q valid-critical-db.log"
check "T7 cross-browser JUnit reports green"    python scripts/summarise_junit.py --strict artifacts/junit-chrome.xml artifacts/junit-firefox.xml
check "T7 failure artefacts captured"           bash -c 'ls artifacts/FAILED_chrome_*demo_failure*.png'
check "T8 SLO evaluator unit tests"             python -m pytest -q tests/unit/test_slo_unit.py
check "T8 synthetic journey healthy now"        python scripts/synthetic_monitor.py --jsonl /tmp/validate.jsonl --prom /tmp/validate.prom
check "T8 breaches recorded in history"         bash -c 'jq -s -e "map(select((.breaches|length) > 0)) | length >= 1" artifacts/synthetic.jsonl'
check "T8 Prometheus textfile exported"         grep -q "^opsboard_synthetic_success" artifacts/synthetic.prom

echo "Result: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
EOF
chmod +x ~/selenium2-lab/validate.sh
~/selenium2-lab/validate.sh

log "Challenge Extension: containerised scheduled monitor with anomaly detection"
cd ~/selenium2-lab && source env.sh && source .venv/bin/activate
cat <<'EOF' > ~/selenium2-lab/framework/anomaly.py
"""Rolling z-score anomaly detection."""
import statistics


def zscore_anomalies(values, window=10, threshold=3.0):
    """Return a list of booleans, one per value.

    For each point after the first `window` points, compare it with the mean and
    standard deviation of the previous `window` values. std == 0 means
    'flag only if x != mean'.
    """
    flags = [False] * len(values)
    for i in range(window, len(values)):
        prev = values[i - window:i]
        mean = statistics.fmean(prev)
        std = statistics.pstdev(prev)
        x = values[i]
        if std == 0:
            flags[i] = x != mean
        else:
            flags[i] = abs(x - mean) / std > threshold
    return flags
EOF
cat <<'EOF' > ~/selenium2-lab/tests/unit/test_anomaly_unit.py
from framework.anomaly import zscore_anomalies

BASE = [1.0, 1.1, 0.9, 1.0, 1.05, 0.95, 1.0, 1.1, 0.9, 1.0]


def test_length_matches_input():
    assert len(zscore_anomalies(BASE + [1.0, 1.0])) == 12


def test_first_window_is_never_flagged():
    assert zscore_anomalies([1, 1, 1, 1, 1, 100], window=10) == [False] * 6


def test_spike_is_flagged():
    flags = zscore_anomalies(BASE + [3.0])
    assert flags[-1] is True and not any(flags[:-1])


def test_normal_value_is_not_flagged():
    assert zscore_anomalies(BASE + [1.02])[-1] is False


def test_std_zero_same_value_not_flagged():
    assert zscore_anomalies([1.0] * 10 + [1.0])[-1] is False


def test_std_zero_different_value_flagged():
    assert zscore_anomalies([1.0] * 10 + [1.01])[-1] is True


def test_threshold_is_respected():
    assert zscore_anomalies(BASE + [1.3], threshold=1.0)[-1] is True
    assert zscore_anomalies(BASE + [1.3], threshold=10.0)[-1] is False
EOF
python -m pytest -q tests/unit/test_anomaly_unit.py
cat <<'EOF' > ~/selenium2-lab/scripts/monitor_service.py
#!/usr/bin/env python3
"""Scheduled synthetic monitor: runs the journey every INTERVAL_S seconds,
alternating Chrome and Firefox, and serves Prometheus metrics on :9105/metrics."""
import json
import os
import pathlib
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, HTTPServer

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import synthetic_monitor as sm                      # noqa: E402
from framework.anomaly import zscore_anomalies      # noqa: E402
from framework.slo import evaluate_slo              # noqa: E402

INTERVAL = int(os.environ.get("INTERVAL_S", "30"))
BASE_URL = os.environ.get("BASE_URL", "http://opsboard:5000")
PORT = int(os.environ.get("METRICS_PORT", "9105"))
OUT = pathlib.Path(os.environ.get("OUT_DIR", "/tmp/monitor"))
OUT.mkdir(parents=True, exist_ok=True)
BROWSERS = ["chrome", "firefox"]

LOCK = threading.Lock()
LATEST = {}      # browser -> (result, breaches)
HISTORY = {}     # browser -> [metrics_s, ...]
ANOMALY = {}     # browser -> 0/1


def render():
    families = {}
    with LOCK:
        for browser, (res, breaches) in sorted(LATEST.items()):
            for line in sm.to_prometheus(res, breaches).splitlines():
                if line.startswith("#"):
                    fam = families.setdefault(line.split()[2], {"head": [], "samples": []})
                    if line not in fam["head"]:
                        fam["head"].append(line)
                else:
                    families.setdefault(line.split("{")[0], {"head": [], "samples": []})["samples"].append(line)
        fam = families.setdefault("opsboard_synthetic_metrics_anomaly", {"head": [], "samples": []})
        fam["head"] = ["# HELP opsboard_synthetic_metrics_anomaly 1 if the latest metrics_s value is anomalous.",
                       "# TYPE opsboard_synthetic_metrics_anomaly gauge"]
        for browser, flag in sorted(ANOMALY.items()):
            fam["samples"].append(f'opsboard_synthetic_metrics_anomaly{{browser="{browser}"}} {flag}')
    out = []
    for fam in families.values():
        out += fam["head"] + fam["samples"]
    return "\n".join(out) + "\n"


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path != "/metrics":
            self.send_response(404)
            self.end_headers()
            return
        body = render().encode()
        self.send_response(200)
        self.send_header("Content-Type", "text/plain; version=0.0.4")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):
        pass


def loop():
    i = 0
    while True:
        browser = BROWSERS[i % len(BROWSERS)]
        i += 1
        started = time.time()
        res = sm.run_journey(browser, BASE_URL)
        breaches = evaluate_slo(res["steps"], sm.SLO)
        res["breaches"] = breaches
        with open(OUT / "synthetic.jsonl", "a") as fh:
            fh.write(json.dumps(res) + "\n")
        with LOCK:
            LATEST[browser] = (res, breaches)
            hist = HISTORY.setdefault(browser, [])
            if "metrics_s" in res["steps"]:
                hist.append(res["steps"]["metrics_s"])
                ANOMALY[browser] = 1 if (len(hist) > 10 and zscore_anomalies(hist)[-1]) else 0
            else:
                ANOMALY[browser] = 0
        (OUT / "synthetic.prom").write_text(render())
        print(f"{res['ts']} {browser} ok={res['ok']} steps={res['steps']} "
              f"breaches={len(breaches)} anomaly={ANOMALY.get(browser)}", flush=True)
        time.sleep(max(0, INTERVAL - (time.time() - started)))


if __name__ == "__main__":
    threading.Thread(target=loop, daemon=True).start()
    HTTPServer(("0.0.0.0", PORT), Handler).serve_forever()
EOF
cat <<'EOF' > ~/selenium2-lab/Dockerfile.monitor
FROM python:3.11-slim
WORKDIR /app
COPY requirements.txt /tmp/requirements.txt
RUN pip install --no-cache-dir $(grep '^selenium==' /tmp/requirements.txt)
COPY framework/ framework/
COPY scripts/synthetic_monitor.py scripts/monitor_service.py scripts/
ENV PYTHONPATH=/app
EXPOSE 9105
CMD ["python", "scripts/monitor_service.py"]
EOF
cat <<'EOF' >> ~/selenium2-lab/docker-compose.yml

  monitor:
    build:
      context: .
      dockerfile: Dockerfile.monitor
    container_name: synthetic-monitor
    depends_on:
      - opsboard
      - selenium-hub
      - chrome
      - firefox
    environment:
      - GRID_URL=http://selenium-hub:4444
      - BASE_URL=http://opsboard:5000
      - INTERVAL_S=30
    ports:
      - "9105:9105"
EOF
curl -s "http://localhost:5000/admin/latency?ms=800"
retry 3 $DC up -d --build monitor
for i in $(seq 1 60); do curl -fsS http://localhost:9105/metrics >/dev/null 2>&1 && break; sleep 2; done
sleep 90
curl -s localhost:9105/metrics
ts=$(curl -s localhost:9105/metrics | grep -m1 '^opsboard_synthetic_last_run_timestamp_seconds' | awk '{print $2}')
echo "newest run timestamp age: $(( $(date +%s) - ts ))s"
echo "baseline at 800 ms for ~12 minutes (10-point window, alternating browsers)"
sleep 720
curl -s localhost:9105/metrics | grep '^opsboard_synthetic_metrics_anomaly'
curl -s "http://localhost:5000/admin/latency?ms=2500"
for i in $(seq 1 24); do
  sleep 15
  curl -s localhost:9105/metrics | grep '^opsboard_synthetic_metrics_anomaly'
  curl -s localhost:9105/metrics | grep -q '^opsboard_synthetic_metrics_anomaly{browser="[a-z]*"} 1' && { echo "anomaly gauge flipped to 1"; break; }
done
$DC logs --tail 6 monitor
curl -s "http://localhost:5000/admin/latency?ms=800"

log "Cleanup (only if DO_CLEANUP=1)"
if [ "${DO_CLEANUP:-0}" = "1" ]; then
  cd ~/selenium2-lab
  deactivate 2>/dev/null || true
  $DC down --rmi local --volumes
  $DK image rm selenium/hub:4.21.0 selenium/node-chrome:4.21.0 selenium/node-firefox:4.21.0 python:3.11-slim 2>/dev/null || true
  $DK image prune -f
  # Optional: remove the project completely
  # rm -rf ~/selenium2-lab
else
  echo "skipped. To clean up later: cd ~/selenium2-lab && $DC down --rmi local --volumes"
fi
echo "SELENIUM2 LAB DONE"
# END_OF_SELENIUM2

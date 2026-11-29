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

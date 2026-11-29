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

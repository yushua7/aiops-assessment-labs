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

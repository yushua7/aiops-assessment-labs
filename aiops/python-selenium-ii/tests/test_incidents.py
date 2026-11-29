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

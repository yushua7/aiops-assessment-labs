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

import pytest
from selenium.webdriver.common.by import By


@pytest.mark.demo_failure
def test_cluster_reports_degraded(dashboard, driver):
    """Deliberately wrong expectation: demonstrates screenshot + DOM capture on failure."""
    driver.switch_to.frame(driver.find_element(*dashboard.STATUS_FRAME))
    assert driver.find_element(By.ID, "cluster-status").text == "DEGRADED"

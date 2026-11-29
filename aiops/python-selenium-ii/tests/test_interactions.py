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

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

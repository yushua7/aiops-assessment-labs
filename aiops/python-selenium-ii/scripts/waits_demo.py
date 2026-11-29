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

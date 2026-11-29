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

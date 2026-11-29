"""Explicit-wait helpers and custom expected conditions."""
from selenium.common.exceptions import NoSuchElementException, StaleElementReferenceException
from selenium.webdriver.support.ui import WebDriverWait

DEFAULT_TIMEOUT = 10


def wait(driver, timeout=DEFAULT_TIMEOUT, poll=0.25):
    return WebDriverWait(driver, timeout, poll_frequency=poll,
                         ignored_exceptions=(NoSuchElementException,
                                             StaleElementReferenceException))


class element_text_is_number:
    """Ready when the element's text is numeric. Returns the stripped text (truthy)."""

    def __init__(self, locator):
        self.locator = locator

    def __call__(self, driver):
        try:
            text = driver.find_element(*self.locator).text.strip()
        except (NoSuchElementException, StaleElementReferenceException):
            return False
        try:
            float(text)
        except ValueError:
            return False
        return text


class count_of_elements_at_least:
    """Ready when at least n elements match. Returns the list of elements."""

    def __init__(self, locator, n):
        self.locator = locator
        self.n = n

    def __call__(self, driver):
        elements = driver.find_elements(*self.locator)
        return elements if len(elements) >= self.n else False

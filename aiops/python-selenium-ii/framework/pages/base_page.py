from selenium.webdriver.support import expected_conditions as EC

from framework.waits import wait


class BasePage:
    path = "/"

    def __init__(self, driver, base_url):
        self.driver = driver
        self.base_url = base_url.rstrip("/")

    def open(self):
        self.driver.get(self.base_url + self.path)
        return self

    def find(self, locator, timeout=10):
        return wait(self.driver, timeout).until(EC.presence_of_element_located(locator))

    def find_visible(self, locator, timeout=10):
        return wait(self.driver, timeout).until(EC.visibility_of_element_located(locator))

    def click(self, locator, timeout=10):
        wait(self.driver, timeout).until(EC.element_to_be_clickable(locator)).click()

    def type(self, locator, text):
        element = self.find_visible(locator)
        element.clear()
        element.send_keys(text)

    @property
    def title(self):
        return self.driver.title

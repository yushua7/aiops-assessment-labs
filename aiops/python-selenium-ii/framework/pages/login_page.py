from selenium.webdriver.common.by import By
from selenium.webdriver.support import expected_conditions as EC

from framework.pages.base_page import BasePage
from framework.pages.dashboard_page import DashboardPage
from framework.waits import wait


class LoginPage(BasePage):
    path = "/login"
    USERNAME = (By.ID, "username")
    PASSWORD = (By.ID, "password")
    SUBMIT = (By.ID, "login-btn")
    ERROR = (By.ID, "error")

    def login_as(self, username, password):
        self.type(self.USERNAME, username)
        self.type(self.PASSWORD, password)
        self.click(self.SUBMIT)
        return self

    def login_ok(self, username, password) -> DashboardPage:
        self.login_as(username, password)
        wait(self.driver).until(EC.url_contains("/dashboard"))
        return DashboardPage(self.driver, self.base_url)

    def error_text(self):
        return self.find_visible(self.ERROR).text

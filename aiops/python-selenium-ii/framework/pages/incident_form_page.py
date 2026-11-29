from selenium.webdriver.common.by import By
from selenium.webdriver.support.ui import Select

from framework.pages.base_page import BasePage


class NewIncidentPage(BasePage):
    path = "/incidents/new"
    TITLE = (By.ID, "title")
    SEVERITY = (By.ID, "severity")
    SERVICE = (By.ID, "service")
    ATTACHMENT = (By.ID, "attachment")
    SUBMIT = (By.ID, "submit-incident")
    ERROR = (By.ID, "form-error")

    def create(self, title, severity, service, attachment_path=None):
        self.type(self.TITLE, title)
        Select(self.find_visible(self.SEVERITY)).select_by_value(severity)
        self.type(self.SERVICE, service)
        if attachment_path:
            self.find(self.ATTACHMENT).send_keys(attachment_path)
        self.click(self.SUBMIT)
        return self

    def error_text(self):
        return self.find_visible(self.ERROR).text

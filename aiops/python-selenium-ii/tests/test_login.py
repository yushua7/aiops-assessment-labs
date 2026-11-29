import pytest

from framework.pages.login_page import LoginPage


@pytest.mark.smoke
def test_valid_login_shows_user(dashboard):
    assert dashboard.current_user() == "ops"
    assert dashboard.title == "OpsBoard - Dashboard"


@pytest.mark.parametrize("user,pwd,message", [
    ("ops", "wrong", "Invalid username or password"),
    ("nobody", "ops123", "Invalid username or password"),
    ("", "", "Username and password are required"),
])
def test_invalid_login(driver, base_url, user, pwd, message):
    page = LoginPage(driver, base_url).open().login_as(user, pwd)
    assert page.error_text() == message
    assert "/login" in driver.current_url

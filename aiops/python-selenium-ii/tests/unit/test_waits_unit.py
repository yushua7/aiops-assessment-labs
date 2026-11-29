import pytest
from selenium.common.exceptions import NoSuchElementException, TimeoutException
from selenium.webdriver.common.by import By
from selenium.webdriver.support.ui import WebDriverWait

from framework.waits import count_of_elements_at_least, element_text_is_number


class FakeElement:
    def __init__(self, text=""):
        self.text = text


class FakeDriver:
    """Returns successive texts per find_element call; None means 'not in the DOM'."""

    def __init__(self, texts=(None,), count=0):
        self.texts = list(texts)
        self.count = count

    def find_element(self, by, value):
        text = self.texts.pop(0) if len(self.texts) > 1 else self.texts[0]
        if text is None:
            raise NoSuchElementException(f"no {value}")
        return FakeElement(text)

    def find_elements(self, by, value):
        return [FakeElement() for _ in range(self.count)]


LOC = (By.ID, "cpu")


def test_missing_element_is_not_ready():
    assert element_text_is_number(LOC)(FakeDriver([None])) is False


def test_non_numeric_text_is_not_ready():
    assert element_text_is_number(LOC)(FakeDriver(["Loading..."])) is False


def test_zero_is_returned_as_truthy_text():
    result = element_text_is_number(LOC)(FakeDriver([" 0.0 "]))
    assert result == "0.0" and bool(result)


def test_wait_until_number_appears():
    drv = FakeDriver([None, "", "n/a", "42.5"])
    assert WebDriverWait(drv, 2, poll_frequency=0.01).until(element_text_is_number(LOC)) == "42.5"


def test_count_at_least():
    assert count_of_elements_at_least(LOC, 3)(FakeDriver(count=2)) is False
    assert len(count_of_elements_at_least(LOC, 3)(FakeDriver(count=4))) == 4


def test_count_times_out():
    with pytest.raises(TimeoutException):
        WebDriverWait(FakeDriver(count=1), 0.2, poll_frequency=0.05).until(
            count_of_elements_at_least(LOC, 2))

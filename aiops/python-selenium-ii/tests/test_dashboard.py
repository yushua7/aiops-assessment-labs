import pytest


@pytest.mark.smoke
def test_metrics_panel_loads(dashboard):
    m = dashboard.wait_for_metrics()
    assert 0 <= m["cpu"] <= 100
    assert 0 <= m["mem"] <= 100
    assert m["error_rate"] >= 0


def test_filter_by_severity(dashboard):
    dashboard.filter_by_severity("critical")
    severities = dashboard.visible_severities()
    assert severities, "expected at least one critical incident"
    assert set(severities) == {"critical"}


def test_titles_include_hidden_rows(dashboard):
    dashboard.filter_by_severity("minor")
    titles = dashboard.incident_titles()
    assert "Disk usage above 90% on db-01" in titles      # critical row, currently hidden
    assert "Certificate expires in 14 days" in titles

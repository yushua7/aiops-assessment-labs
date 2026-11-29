def test_refresh_keeps_first_incident(dashboard):
    first_id = dashboard.incident_rows()[0].get_attribute("data-id")
    rows = dashboard.refresh_incidents()        # waits for staleness_of(old) + data-state=ready
    assert rows, "table empty after refresh"
    assert rows[0].get_attribute("data-id") == first_id


def test_refresh_preserves_filter(dashboard):
    dashboard.filter_by_severity("major")
    dashboard.refresh_incidents()
    assert set(dashboard.visible_severities()) == {"major"}

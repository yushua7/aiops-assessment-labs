import pytest

ITEM = {"name": "dell-psu-750w", "quantity": 5, "price": 120.0}


def _create(client, token, auth, **overrides):
    return client.post("/api/v1/items", json={**ITEM, **overrides}, headers=auth(token))


def test_create_requires_auth(client):
    assert client.post("/api/v1/items", json=ITEM).status_code == 401


def test_create_item(client, user_token, auth):
    resp = _create(client, user_token, auth)
    assert resp.status_code == 201
    assert resp.get_json()["name"] == ITEM["name"]
    assert resp.headers["Location"].endswith(f"/api/v1/items/{resp.get_json()['id']}")


def test_create_item_validation(client, user_token, auth):
    resp = client.post("/api/v1/items", json={"name": "", "quantity": -1, "price": "x"},
                       headers=auth(user_token))
    assert resp.status_code == 422
    assert set(resp.get_json()["messages"]) == {"name", "quantity", "price"}


def test_list_pagination(client, user_token, auth):
    for i in range(3):
        _create(client, user_token, auth, name=f"disk-{i}")
    body = client.get("/api/v1/items?per_page=2", headers=auth(user_token)).get_json()
    assert body["total"] == 3
    assert len(body["items"]) == 2


def test_get_missing_returns_404(client, user_token, auth):
    resp = client.get("/api/v1/items/12345", headers=auth(user_token))
    assert resp.status_code == 404
    assert resp.get_json()["error"] == "Not Found"


def test_patch_updates_quantity(client, user_token, auth):
    item_id = _create(client, user_token, auth).get_json()["id"]
    resp = client.patch(f"/api/v1/items/{item_id}", json={"quantity": 1}, headers=auth(user_token))
    assert resp.status_code == 200
    assert resp.get_json()["quantity"] == 1
    assert resp.get_json()["price"] == ITEM["price"]


def test_admin_can_delete(client, user_token, admin_token, auth):
    item_id = _create(client, user_token, auth).get_json()["id"]
    assert client.delete(f"/api/v1/items/{item_id}", headers=auth(admin_token)).status_code == 204
    assert client.get(f"/api/v1/items/{item_id}", headers=auth(admin_token)).status_code == 404


def test_user_cannot_delete(client, user_token, auth):
    item_id = _create(client, user_token, auth).get_json()["id"]
    assert client.delete(f"/api/v1/items/{item_id}", headers=auth(user_token)).status_code == 403
    assert client.get(f"/api/v1/items/{item_id}", headers=auth(user_token)).status_code == 200


def test_location_roundtrip(client, user_token, auth):
    resp = _create(client, user_token, auth, name="loc-test", location="rack-B1")
    assert resp.status_code == 201
    assert resp.get_json()["location"] == "rack-B1"
    long = client.patch(f"/api/v1/items/{resp.get_json()['id']}", json={"location": "x" * 65},
                        headers=auth(user_token))
    assert long.status_code == 422

def test_register_success(client):
    resp = client.post("/api/v1/auth/register", json={"username": "carol", "password": "carolpass1"})
    body = resp.get_json()
    assert resp.status_code == 201
    assert body["role"] == "user"
    assert "password" not in body and "password_hash" not in body


def test_register_duplicate_conflict(client):
    payload = {"username": "dave", "password": "davepass12"}
    client.post("/api/v1/auth/register", json=payload)
    assert client.post("/api/v1/auth/register", json=payload).status_code == 409


def test_register_short_password_rejected(client):
    resp = client.post("/api/v1/auth/register", json={"username": "erin", "password": "short"})
    assert resp.status_code == 422
    assert "password" in resp.get_json()["messages"]


def test_login_bad_credentials(client):
    resp = client.post("/api/v1/auth/login", json={"username": "nobody", "password": "whatever1"})
    assert resp.status_code == 401


def test_me_with_token(client, user_token, auth):
    resp = client.get("/api/v1/auth/me", headers=auth(user_token))
    assert resp.status_code == 200
    assert resp.get_json()["username"] == "bob"


def test_me_without_token(client):
    assert client.get("/api/v1/auth/me").status_code == 401

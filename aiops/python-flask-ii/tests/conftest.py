import pytest

from app import create_app
from app.extensions import db
from app.models import User


@pytest.fixture
def app():
    app = create_app("testing")
    with app.app_context():
        db.create_all()          # tests use create_all; real envs use migrations
        yield app
        db.session.remove()
        db.drop_all()


@pytest.fixture
def client(app):
    return app.test_client()


def _login(client, username, password):
    resp = client.post("/api/v1/auth/login", json={"username": username, "password": password})
    assert resp.status_code == 200, resp.get_json()
    return resp.get_json()["access_token"]


@pytest.fixture
def user_token(client):
    client.post("/api/v1/auth/register", json={"username": "bob", "password": "bobpassword"})
    return _login(client, "bob", "bobpassword")


@pytest.fixture
def admin_token(client):
    admin = User(username="root", role="admin")
    admin.set_password("rootpassword")
    db.session.add(admin)
    db.session.commit()
    return _login(client, "root", "rootpassword")


@pytest.fixture
def auth():
    return lambda token: {"Authorization": f"Bearer {token}"}

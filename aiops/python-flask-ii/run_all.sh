#!/usr/bin/env bash
unset http_proxy https_proxy HTTP_PROXY HTTPS_PROXY ALL_PROXY all_proxy
export NO_PROXY=localhost,127.0.0.1 no_proxy=localhost,127.0.0.1
export DEBIAN_FRONTEND=noninteractive
log(){ echo; echo "=== $* ==="; }
retry(){ local n=$1 i; shift; for i in $(seq 1 "$n"); do "$@" && return 0; echo "retry $i/$n: $*"; sleep 5; done; return 1; }
wuntil(){ local t=$1; shift; local end=$((SECONDS+t)); until eval "$*" >/dev/null 2>&1; do [ $SECONDS -ge $end ] && return 1; sleep 2; done; return 0; }

log "Setup"
sudo chmod 666 /var/run/docker.sock
retry 5 sudo apt-get -o DPkg::Lock::Timeout=300 update -qq
retry 3 sudo apt-get -o DPkg::Lock::Timeout=300 install -y -qq python3 python3-venv python3-pip git curl jq sqlite3 tree ca-certificates gnupg
docker compose version >/dev/null 2>&1 || retry 3 sudo apt-get -o DPkg::Lock::Timeout=300 install -y -qq docker-compose-plugin
docker compose version
docker run --rm hello-world 2>&1 | head -n 2
git config --global user.name  >/dev/null || git config --global user.name "AIOps Student"
git config --global user.email >/dev/null || git config --global user.email "student@example.local"
git config --global init.defaultBranch main
retry 3 docker pull python:3.10-slim
retry 3 docker pull postgres:16-alpine
retry 3 docker pull nginx:1.27-alpine

log "Task 1: scaffold"
mkdir -p ~/inventory-api && cd ~/inventory-api
python3 -m venv .venv
source .venv/bin/activate
pip install --upgrade pip==24.0
cat <<'EOF' > requirements.txt
Flask==3.0.3
Werkzeug==3.0.3
Flask-SQLAlchemy==3.1.1
SQLAlchemy==2.0.31
Flask-Migrate==4.0.7
alembic==1.13.2
Flask-JWT-Extended==4.6.0
PyJWT==2.8.0
marshmallow==3.21.3
gunicorn==22.0.0
psycopg2-binary==2.9.9
EOF
cat <<'EOF' > requirements-dev.txt
-r requirements.txt
pytest==8.2.2
httpie==3.2.3
EOF
retry 3 pip install -r requirements-dev.txt
pip show flask flask-sqlalchemy flask-jwt-extended | grep -E '^(Name|Version)'
mkdir -p app/auth app/items tests nginx
touch app/auth/__init__.py app/items/__init__.py tests/__init__.py
cat <<'EOF' > app/config.py
import os
from datetime import timedelta


class BaseConfig:
    SQLALCHEMY_TRACK_MODIFICATIONS = False
    JWT_ACCESS_TOKEN_EXPIRES = timedelta(minutes=30)
    JSON_SORT_KEYS = True


class DevelopmentConfig(BaseConfig):
    DEBUG = True
    SECRET_KEY = os.environ.get("SECRET_KEY", "dev-secret-key-change-me-0123456789abcdef")
    JWT_SECRET_KEY = os.environ.get("JWT_SECRET_KEY", "dev-jwt-secret-change-me-0123456789abcdef")
    # Relative SQLite paths are resolved inside the Flask instance/ folder
    SQLALCHEMY_DATABASE_URI = os.environ.get("DATABASE_URL", "sqlite:///inventory.db")


class TestingConfig(BaseConfig):
    TESTING = True
    SECRET_KEY = "testing-secret-key-0123456789abcdef0123456789"
    JWT_SECRET_KEY = "testing-jwt-secret-0123456789abcdef0123456789"
    SQLALCHEMY_DATABASE_URI = "sqlite:///:memory:"


class ProductionConfig(BaseConfig):
    DEBUG = False
    SECRET_KEY = os.environ.get("SECRET_KEY")
    JWT_SECRET_KEY = os.environ.get("JWT_SECRET_KEY")
    SQLALCHEMY_DATABASE_URI = os.environ.get("DATABASE_URL")
    SQLALCHEMY_ENGINE_OPTIONS = {"pool_pre_ping": True}


config_by_name = {
    "development": DevelopmentConfig,
    "testing": TestingConfig,
    "production": ProductionConfig,
}
EOF
cat <<'EOF' > app/extensions.py
from flask_jwt_extended import JWTManager
from flask_migrate import Migrate
from flask_sqlalchemy import SQLAlchemy

# Created unbound here, bound to an app inside create_app()
db = SQLAlchemy()
migrate = Migrate()
jwt = JWTManager()
EOF
cat <<'EOF' > app/models.py
# Models are added in Task 2
EOF
cat <<'EOF' > app/health.py
from flask import Blueprint

from .extensions import db

bp = Blueprint("health", __name__)


@bp.get("/health")
def health():
    try:
        db.session.execute(db.text("SELECT 1"))
        return {"status": "ok", "database": "ok"}, 200
    except Exception as exc:  # report, do not crash
        return {"status": "degraded", "database": str(exc.__class__.__name__)}, 503
EOF
cat <<'EOF' > app/__init__.py
import os

from flask import Flask

from .config import config_by_name
from .extensions import db, jwt, migrate


def create_app(config_name=None):
    app = Flask(__name__)
    config_name = config_name or os.environ.get("APP_ENV", "development")
    app.config.from_object(config_by_name[config_name])

    db.init_app(app)
    migrate.init_app(app, db, render_as_batch=True)
    jwt.init_app(app)

    from . import models  # noqa: F401  (register models with SQLAlchemy metadata)
    from .health import bp as health_bp

    app.register_blueprint(health_bp)
    return app
EOF
cat <<'EOF' > wsgi.py
from app import create_app

app = create_app()
EOF
cat <<'EOF' > .gitignore
.venv/
__pycache__/
*.pyc
instance/
.env
.pytest_cache/
EOF
git init -q
git add .
git commit -qm "Task 1: app factory, config classes, health blueprint"
git log --oneline
export FLASK_APP=wsgi:app
flask routes
flask run --port 5000 > /tmp/flask.log 2>&1 &
FP=$!
wuntil 30 "curl -s localhost:5000/health | grep -q ok"
curl -s localhost:5000/health | jq .
kill $FP; wait $FP 2>/dev/null; sleep 1; pkill -f "flask run" 2>/dev/null

log "Task 2: models and migrations"
cat <<'EOF' > app/models.py
from datetime import datetime, timezone

from werkzeug.security import check_password_hash, generate_password_hash

from .extensions import db


def utcnow():
    return datetime.now(timezone.utc)


class User(db.Model):
    __tablename__ = "users"

    id = db.Column(db.Integer, primary_key=True)
    username = db.Column(db.String(64), unique=True, nullable=False, index=True)
    password_hash = db.Column(db.String(256), nullable=False)
    role = db.Column(db.String(16), nullable=False, default="user")
    created_at = db.Column(db.DateTime(timezone=True), nullable=False, default=utcnow)

    def set_password(self, password):
        self.password_hash = generate_password_hash(password)

    def check_password(self, password):
        return check_password_hash(self.password_hash, password)

    def __repr__(self):
        return f"<User {self.username} ({self.role})>"


class Item(db.Model):
    __tablename__ = "items"

    id = db.Column(db.Integer, primary_key=True)
    name = db.Column(db.String(80), unique=True, nullable=False)
    quantity = db.Column(db.Integer, nullable=False, default=0)
    price = db.Column(db.Float, nullable=False, default=0.0)
    created_at = db.Column(db.DateTime(timezone=True), nullable=False, default=utcnow)
    updated_at = db.Column(db.DateTime(timezone=True), nullable=False, default=utcnow, onupdate=utcnow)

    def __repr__(self):
        return f"<Item {self.name} x{self.quantity}>"
EOF
rm -f instance/inventory.db
export FLASK_APP=wsgi:app
flask db init
flask db migrate -m "initial schema"
grep -nE "create_table|create_index|def (upgrade|downgrade)" migrations/versions/*_initial_schema.py
flask db upgrade
flask db current
sqlite3 instance/inventory.db ".tables"
sqlite3 instance/inventory.db ".schema items"
python - <<'EOF'
from app import create_app
from app.extensions import db
from app.models import Item

app = create_app()
with app.app_context():
    db.session.add(Item(name="seagate-4tb-hdd", quantity=12, price=89.5))
    db.session.commit()
    print(db.session.execute(db.select(Item)).scalars().all())
EOF
git add . && git commit -qm "Task 2: models and initial migration"
sqlite3 instance/inventory.db "SELECT name, quantity FROM items;"
ls migrations/versions/

log "Task 3: schemas, items blueprint, error handlers"
cat <<'EOF' > app/schemas.py
from marshmallow import Schema, fields, validate


class ItemSchema(Schema):
    id = fields.Int(dump_only=True)
    name = fields.Str(required=True, validate=validate.Length(min=1, max=80))
    quantity = fields.Int(required=True, validate=validate.Range(min=0))
    price = fields.Float(required=True, validate=validate.Range(min=0))
    created_at = fields.DateTime(dump_only=True)
    updated_at = fields.DateTime(dump_only=True)


class UserSchema(Schema):
    id = fields.Int(dump_only=True)
    username = fields.Str(
        required=True,
        validate=[validate.Length(min=3, max=64), validate.Regexp(r"^[a-zA-Z0-9_.-]+$")],
    )
    password = fields.Str(required=True, load_only=True, validate=validate.Length(min=8))
    role = fields.Str(dump_only=True)
    created_at = fields.DateTime(dump_only=True)


class LoginSchema(Schema):
    username = fields.Str(required=True)
    password = fields.Str(required=True, load_only=True)


item_schema = ItemSchema()
items_schema = ItemSchema(many=True)
user_schema = UserSchema()
login_schema = LoginSchema()
EOF
cat <<'EOF' > app/items/routes.py
from flask import Blueprint, abort, request

from ..extensions import db
from ..models import Item
from ..schemas import item_schema, items_schema

bp = Blueprint("items", __name__, url_prefix="/api/v1/items")


def _payload():
    # silent=True: a missing or invalid JSON body becomes {} and is then rejected by validation
    return request.get_json(silent=True) or {}


def _name_taken(name):
    return db.session.execute(db.select(Item).filter_by(name=name)).scalar_one_or_none() is not None


@bp.get("")
def list_items():
    page = request.args.get("page", 1, type=int)
    per_page = request.args.get("per_page", 10, type=int)
    pagination = db.paginate(
        db.select(Item).order_by(Item.id),
        page=page, per_page=per_page, max_per_page=100, error_out=False,
    )
    return {
        "items": items_schema.dump(pagination.items),
        "page": pagination.page,
        "per_page": pagination.per_page,
        "total": pagination.total,
    }


@bp.post("")
def create_item():
    data = item_schema.load(_payload())
    if _name_taken(data["name"]):
        abort(409, description=f"Item '{data['name']}' already exists")
    item = Item(**data)
    db.session.add(item)
    db.session.commit()
    return item_schema.dump(item), 201, {"Location": f"/api/v1/items/{item.id}"}


@bp.get("/<int:item_id>")
def get_item(item_id):
    item = db.get_or_404(Item, item_id, description=f"Item {item_id} not found")
    return item_schema.dump(item)


@bp.patch("/<int:item_id>")
def update_item(item_id):
    item = db.get_or_404(Item, item_id, description=f"Item {item_id} not found")
    data = item_schema.load(_payload(), partial=True)
    if "name" in data and data["name"] != item.name and _name_taken(data["name"]):
        abort(409, description=f"Item '{data['name']}' already exists")
    for key, value in data.items():
        setattr(item, key, value)
    db.session.commit()
    return item_schema.dump(item)


@bp.delete("/<int:item_id>")
def delete_item(item_id):
    item = db.get_or_404(Item, item_id, description=f"Item {item_id} not found")
    db.session.delete(item)
    db.session.commit()
    return "", 204
EOF
cat <<'EOF' > app/__init__.py
import os

from flask import Flask
from marshmallow import ValidationError
from werkzeug.exceptions import HTTPException

from .config import config_by_name
from .extensions import db, jwt, migrate


def register_error_handlers(app):
    @app.errorhandler(ValidationError)
    def handle_validation(err):
        return {"error": "Validation failed", "messages": err.messages}, 422

    @app.errorhandler(HTTPException)
    def handle_http(err):
        return {"error": err.name, "message": err.description}, err.code


def create_app(config_name=None):
    app = Flask(__name__)
    config_name = config_name or os.environ.get("APP_ENV", "development")
    app.config.from_object(config_by_name[config_name])

    db.init_app(app)
    migrate.init_app(app, db, render_as_batch=True)
    jwt.init_app(app)

    from . import models  # noqa: F401
    from .health import bp as health_bp
    from .items.routes import bp as items_bp

    app.register_blueprint(health_bp)
    app.register_blueprint(items_bp)
    register_error_handlers(app)
    return app
EOF
export FLASK_APP=wsgi:app
flask run --port 5000 > /tmp/flask.log 2>&1 &
FP=$!
wuntil 30 "curl -s localhost:5000/health | grep -q ok"
curl -s -X POST localhost:5000/api/v1/items -H 'Content-Type: application/json' \
  -d '{"name":"intel-x710-nic","quantity":4,"price":310.0}' | jq .
curl -s -X POST localhost:5000/api/v1/items -H 'Content-Type: application/json' \
  -d '{"name":"","quantity":-3,"price":"cheap"}' | jq .
curl -s -o /dev/null -w '%{http_code}\n' -X POST localhost:5000/api/v1/items \
  -H 'Content-Type: application/json' -d '{"name":"intel-x710-nic","quantity":1,"price":1}'
curl -s localhost:5000/api/v1/items/999 | jq .
curl -s -X PUT localhost:5000/api/v1/items/1 | jq .
curl -s 'localhost:5000/api/v1/items?per_page=1&page=2' | jq '{page,per_page,total,names:[.items[].name]}'
curl -s -X PATCH localhost:5000/api/v1/items/2 -H 'Content-Type: application/json' \
  -d '{"quantity":3}' | jq '{name,quantity}'
curl -s -o /dev/null -w '%{http_code}\n' -X PATCH localhost:5000/api/v1/items/2 \
  -H 'Content-Type: application/json' -d '{"name":"seagate-4tb-hdd"}'
curl -s -o /dev/null -w '%{http_code}\n' -X PATCH localhost:5000/api/v1/items/2 \
  -H 'Content-Type: application/json' -d '{"quantity":-1}'
kill $FP; wait $FP 2>/dev/null; sleep 1; pkill -f "flask run" 2>/dev/null
git add . && git commit -qm "Task 3: items blueprint, schemas, error handlers"

log "Task 4: JWT, roles, CLI"
cat <<'EOF' > app/auth/decorators.py
from functools import wraps

from flask_jwt_extended import get_jwt, jwt_required


def admin_required(fn):
    """Require a valid JWT whose 'role' claim is 'admin'."""
    @wraps(fn)
    @jwt_required()
    def wrapper(*args, **kwargs):
        if get_jwt().get("role") != "admin":
            return {"msg": "Admins only"}, 403
        return fn(*args, **kwargs)
    return wrapper
EOF
cat <<'EOF' > app/auth/routes.py
from flask import Blueprint, abort, request
from flask_jwt_extended import create_access_token, get_jwt_identity, jwt_required

from ..extensions import db
from ..models import User
from ..schemas import login_schema, user_schema

bp = Blueprint("auth", __name__, url_prefix="/api/v1/auth")


@bp.post("/register")
def register():
    data = user_schema.load(request.get_json(silent=True) or {})
    exists = db.session.execute(
        db.select(User).filter_by(username=data["username"])
    ).scalar_one_or_none()
    if exists:
        abort(409, description="Username already exists")
    user = User(username=data["username"], role="user")
    user.set_password(data["password"])
    db.session.add(user)
    db.session.commit()
    return user_schema.dump(user), 201


@bp.post("/login")
def login():
    data = login_schema.load(request.get_json(silent=True) or {})
    user = db.session.execute(
        db.select(User).filter_by(username=data["username"])
    ).scalar_one_or_none()
    if user is None or not user.check_password(data["password"]):
        return {"msg": "Bad username or password"}, 401
    token = create_access_token(identity=str(user.id), additional_claims={"role": user.role})
    return {"access_token": token, "token_type": "Bearer"}


@bp.get("/me")
@jwt_required()
def me():
    user = db.get_or_404(User, int(get_jwt_identity()), description="User no longer exists")
    return user_schema.dump(user)
EOF
cat <<'EOF' > app/cli.py
import click

from .extensions import db
from .models import User


def register_cli(app):
    @app.cli.command("create-admin")
    @click.option("--username", required=True)
    @click.option("--password", required=True)
    def create_admin(username, password):
        """Create an admin user, or promote an existing user to admin."""
        user = db.session.execute(db.select(User).filter_by(username=username)).scalar_one_or_none()
        if user is None:
            user = User(username=username)
            db.session.add(user)
        user.role = "admin"
        user.set_password(password)
        db.session.commit()
        click.echo(f"Admin '{username}' ready (id={user.id})")
EOF
cat <<'EOF' > app/items/routes.py
from flask import Blueprint, abort, request
from flask_jwt_extended import jwt_required

from ..auth.decorators import admin_required
from ..extensions import db
from ..models import Item
from ..schemas import item_schema, items_schema

bp = Blueprint("items", __name__, url_prefix="/api/v1/items")


def _payload():
    return request.get_json(silent=True) or {}


def _name_taken(name):
    return db.session.execute(db.select(Item).filter_by(name=name)).scalar_one_or_none() is not None


@bp.get("")
@jwt_required()
def list_items():
    page = request.args.get("page", 1, type=int)
    per_page = request.args.get("per_page", 10, type=int)
    pagination = db.paginate(
        db.select(Item).order_by(Item.id),
        page=page, per_page=per_page, max_per_page=100, error_out=False,
    )
    return {
        "items": items_schema.dump(pagination.items),
        "page": pagination.page,
        "per_page": pagination.per_page,
        "total": pagination.total,
    }


@bp.post("")
@jwt_required()
def create_item():
    data = item_schema.load(_payload())
    if _name_taken(data["name"]):
        abort(409, description=f"Item '{data['name']}' already exists")
    item = Item(**data)
    db.session.add(item)
    db.session.commit()
    return item_schema.dump(item), 201, {"Location": f"/api/v1/items/{item.id}"}


@bp.get("/<int:item_id>")
@jwt_required()
def get_item(item_id):
    item = db.get_or_404(Item, item_id, description=f"Item {item_id} not found")
    return item_schema.dump(item)


@bp.patch("/<int:item_id>")
@jwt_required()
def update_item(item_id):
    item = db.get_or_404(Item, item_id, description=f"Item {item_id} not found")
    data = item_schema.load(_payload(), partial=True)
    if "name" in data and data["name"] != item.name and _name_taken(data["name"]):
        abort(409, description=f"Item '{data['name']}' already exists")
    for key, value in data.items():
        setattr(item, key, value)
    db.session.commit()
    return item_schema.dump(item)


@bp.delete("/<int:item_id>")
@admin_required
def delete_item(item_id):
    item = db.get_or_404(Item, item_id, description=f"Item {item_id} not found")
    db.session.delete(item)
    db.session.commit()
    return "", 204
EOF
cat <<'EOF' > app/__init__.py
import os

from flask import Flask
from marshmallow import ValidationError
from werkzeug.exceptions import HTTPException
from werkzeug.middleware.proxy_fix import ProxyFix

from .config import config_by_name
from .extensions import db, jwt, migrate


def register_error_handlers(app):
    @app.errorhandler(ValidationError)
    def handle_validation(err):
        return {"error": "Validation failed", "messages": err.messages}, 422

    @app.errorhandler(HTTPException)
    def handle_http(err):
        return {"error": err.name, "message": err.description}, err.code


def create_app(config_name=None):
    app = Flask(__name__)
    config_name = config_name or os.environ.get("APP_ENV", "development")
    app.config.from_object(config_by_name[config_name])

    if config_name == "production":
        missing = [k for k in ("SECRET_KEY", "JWT_SECRET_KEY", "SQLALCHEMY_DATABASE_URI")
                   if not app.config.get(k)]
        if missing:
            raise RuntimeError(f"Missing required production settings: {', '.join(missing)}")
        # Trust one proxy hop (Nginx) for client IP and scheme
        app.wsgi_app = ProxyFix(app.wsgi_app, x_for=1, x_proto=1)

    db.init_app(app)
    migrate.init_app(app, db, render_as_batch=True)
    jwt.init_app(app)

    from . import models  # noqa: F401
    from .auth.routes import bp as auth_bp
    from .cli import register_cli
    from .health import bp as health_bp
    from .items.routes import bp as items_bp

    app.register_blueprint(health_bp)
    app.register_blueprint(auth_bp)
    app.register_blueprint(items_bp)
    register_error_handlers(app)
    register_cli(app)
    return app
EOF
export FLASK_APP=wsgi:app
flask create-admin --username admin --password 'AdminPass123!'
flask run --port 5000 > /tmp/flask.log 2>&1 &
FP=$!
wuntil 30 "curl -s localhost:5000/health | grep -q ok"
curl -s -X POST localhost:5000/api/v1/auth/register -H 'Content-Type: application/json' \
  -d '{"username":"alice","password":"alicepass1"}' | jq .
curl -s localhost:5000/api/v1/items | jq .
USER_TOKEN=$(curl -s -X POST localhost:5000/api/v1/auth/login -H 'Content-Type: application/json' \
  -d '{"username":"alice","password":"alicepass1"}' | jq -r .access_token)
ADMIN_TOKEN=$(http --ignore-stdin --body POST :5000/api/v1/auth/login username=admin password='AdminPass123!' | jq -r .access_token)
echo "$USER_TOKEN" | cut -d. -f2 | tr '_-' '/+' | base64 -d 2>/dev/null; echo
http --ignore-stdin --body :5000/api/v1/auth/me "Authorization:Bearer $USER_TOKEN"
curl -s -o /dev/null -w 'user delete:  %{http_code}\n' -X DELETE localhost:5000/api/v1/items/1 \
  -H "Authorization: Bearer $USER_TOKEN"
curl -s -o /dev/null -w 'admin delete: %{http_code}\n' -X DELETE localhost:5000/api/v1/items/1 \
  -H "Authorization: Bearer $ADMIN_TOKEN"
curl -s -o /dev/null -w 'bad token:    %{http_code}\n' localhost:5000/api/v1/items \
  -H "Authorization: Bearer not.a.token"
curl -s -o /dev/null -w 'bad login:    %{http_code}\n' -X POST localhost:5000/api/v1/auth/login \
  -H 'Content-Type: application/json' -d '{"username":"alice","password":"wrong"}'
kill $FP; wait $FP 2>/dev/null; sleep 1; pkill -f "flask run" 2>/dev/null
git add . && git commit -qm "Task 4: JWT auth, admin role, create-admin CLI"

log "Task 5: pytest"
cat <<'EOF' > pytest.ini
[pytest]
testpaths = tests
pythonpath = .
addopts = -q
EOF
cat <<'EOF' > tests/conftest.py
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
EOF
cat <<'EOF' > tests/test_health.py
def test_health_ok(client):
    resp = client.get("/health")
    assert resp.status_code == 200
    assert resp.get_json() == {"status": "ok", "database": "ok"}
EOF
cat <<'EOF' > tests/test_auth.py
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
EOF
cat <<'EOF' > tests/test_items.py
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
EOF
python -m pytest
git add . && git commit -qm "Task 5: pytest suite"
sed -i 's/^@admin_required$/@jwt_required()/' app/items/routes.py
python -m pytest -k cannot_delete 2>&1 | tail -3
git checkout app/items/routes.py
python -m pytest -v | tail -n 3

log "Task 6: gunicorn and Docker image"
APP_ENV=production DATABASE_URL=sqlite:////tmp/gunicorn-test.db \
SECRET_KEY=local-test-secret-0123456789abcdef JWT_SECRET_KEY=local-test-jwt-0123456789abcdef0123 \
gunicorn --workers 2 --bind 127.0.0.1:8000 --access-logfile - wsgi:app > /tmp/gunicorn.log 2>&1 &
GP=$!
wuntil 30 "curl -s localhost:8000/health | grep -q ok"
curl -s localhost:8000/health | jq -c .
grep -E "Listening|Booting worker" /tmp/gunicorn.log
kill $GP; wait $GP 2>/dev/null; sleep 1; pkill -f "gunicorn --workers 2" 2>/dev/null
APP_ENV=production python -c "from app import create_app; create_app()" 2>&1 | tail -n 1
cat <<'EOF' > entrypoint.sh
#!/bin/sh
set -e
echo "Applying database migrations..."
flask db upgrade
echo "Starting gunicorn with ${GUNICORN_WORKERS:-2} workers"
exec gunicorn \
  --workers "${GUNICORN_WORKERS:-2}" \
  --bind 0.0.0.0:8000 \
  --access-logfile - \
  --error-logfile - \
  --timeout 30 \
  wsgi:app
EOF
chmod +x entrypoint.sh
cat <<'EOF' > .dockerignore
.venv
.git
instance
__pycache__
*.pyc
.pytest_cache
.env
tests
nginx
docker-compose.yml
EOF
cat <<'EOF' > Dockerfile
FROM python:3.10-slim

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    PIP_NO_CACHE_DIR=1 \
    FLASK_APP=wsgi:app \
    APP_ENV=production

WORKDIR /app

RUN useradd --create-home --uid 10001 appuser

# Copy requirements first so the dependency layer is cached between code changes
COPY requirements.txt .
RUN pip install -r requirements.txt

COPY --chown=appuser:appuser . .
RUN chmod +x entrypoint.sh

USER appuser
EXPOSE 8000
ENTRYPOINT ["./entrypoint.sh"]
EOF
retry 3 docker build -t inventory-api:1.0 .
docker image ls inventory-api
docker rm -f api-smoke >/dev/null 2>&1
docker run -d --name api-smoke -p 8001:8000 \
  -e DATABASE_URL=sqlite:////tmp/smoke.db \
  -e SECRET_KEY=smoke-secret-0123456789abcdef0123 \
  -e JWT_SECRET_KEY=smoke-jwt-secret-0123456789abcdef0123 \
  inventory-api:1.0
wuntil 40 "curl -s localhost:8001/health | grep -q ok"
docker logs api-smoke 2>&1 | head -n 6
curl -s localhost:8001/health | jq -c .
docker exec api-smoke id
time docker stop api-smoke
docker logs api-smoke 2>&1 | grep -i "shutting down"
docker rm api-smoke
git add . && git commit -qm "Task 6: gunicorn, Dockerfile, entrypoint"

log "Task 7: compose stack"
cat <<EOF > .env
POSTGRES_USER=inventory
POSTGRES_PASSWORD=$(python3 -c "import secrets; print(secrets.token_hex(16))")
POSTGRES_DB=inventory
SECRET_KEY=$(python3 -c "import secrets; print(secrets.token_hex(32))")
JWT_SECRET_KEY=$(python3 -c "import secrets; print(secrets.token_hex(32))")
GUNICORN_WORKERS=2
EOF
chmod 600 .env
cut -d= -f1 .env
cat <<'EOF' > nginx/default.conf
upstream inventory_api {
    server api:8000;
}

server {
    listen 80;
    server_name _;
    client_max_body_size 1m;

    location = /nginx-health {
        access_log off;
        default_type text/plain;
        return 200 "ok\n";
    }

    location / {
        proxy_pass         http://inventory_api;
        proxy_set_header   Host              $host;
        proxy_set_header   X-Real-IP         $remote_addr;
        proxy_set_header   X-Forwarded-For   $proxy_add_x_forwarded_for;
        proxy_set_header   X-Forwarded-Proto $scheme;
        proxy_connect_timeout 5s;
        proxy_read_timeout    30s;
    }
}
EOF
cat <<'EOF' > docker-compose.yml
services:
  db:
    image: postgres:16-alpine
    restart: unless-stopped
    environment:
      POSTGRES_USER: ${POSTGRES_USER}
      POSTGRES_PASSWORD: ${POSTGRES_PASSWORD}
      POSTGRES_DB: ${POSTGRES_DB}
    volumes:
      - pgdata:/var/lib/postgresql/data
    healthcheck:
      test: ["CMD-SHELL", "pg_isready -U $${POSTGRES_USER} -d $${POSTGRES_DB}"]
      interval: 5s
      timeout: 3s
      retries: 10

  api:
    build: .
    image: inventory-api:1.0
    restart: unless-stopped
    environment:
      APP_ENV: production
      DATABASE_URL: postgresql+psycopg2://${POSTGRES_USER}:${POSTGRES_PASSWORD}@db:5432/${POSTGRES_DB}
      SECRET_KEY: ${SECRET_KEY}
      JWT_SECRET_KEY: ${JWT_SECRET_KEY}
      GUNICORN_WORKERS: ${GUNICORN_WORKERS:-2}
    expose:
      - "8000"
    depends_on:
      db:
        condition: service_healthy
    healthcheck:
      test: ["CMD", "python", "-c", "import urllib.request; urllib.request.urlopen('http://127.0.0.1:8000/health', timeout=3)"]
      interval: 10s
      timeout: 5s
      retries: 5
      start_period: 10s

  nginx:
    image: nginx:1.27-alpine
    restart: unless-stopped
    ports:
      - "8080:80"
    volumes:
      - ./nginx/default.conf:/etc/nginx/conf.d/default.conf:ro
    depends_on:
      api:
        condition: service_healthy

volumes:
  pgdata:
EOF
docker compose config --quiet && echo "compose file OK"
docker run --rm -v "$PWD/nginx/default.conf:/etc/nginx/conf.d/default.conf:ro" \
  --add-host api:127.0.0.1 nginx:1.27-alpine nginx -t
docker compose up -d --build
wuntil 180 "curl -s localhost:8080/health | grep -q ok"
docker compose ps
docker compose logs api | grep -E "Running upgrade|Listening"
docker compose exec -T api flask create-admin --username admin --password 'AdminPass123!'
BASE=http://localhost:8080
curl -s $BASE/health | jq -c .
curl -s -X POST $BASE/api/v1/auth/register -H 'Content-Type: application/json' \
  -d '{"username":"opsbot","password":"opsbotpass1"}' | jq -c '{username,role}'
TOKEN=$(curl -s -X POST $BASE/api/v1/auth/login -H 'Content-Type: application/json' \
  -d '{"username":"opsbot","password":"opsbotpass1"}' | jq -r .access_token)
for n in samsung-1tb-ssd mellanox-cx5-nic hp-psu-800w; do
  curl -s -X POST $BASE/api/v1/items -H "Authorization: Bearer $TOKEN" \
    -H 'Content-Type: application/json' -d "{\"name\":\"$n\",\"quantity\":10,\"price\":99.9}" | jq -c '{id,name}'
done
curl -s "$BASE/api/v1/items?per_page=2" -H "Authorization: Bearer $TOKEN" | jq -c '{total, per_page}'
curl -sI $BASE/health | grep -i '^server'
docker compose exec -T db psql -U inventory -d inventory -c "SELECT id, name, quantity FROM items ORDER BY id;"
docker compose restart api
wuntil 120 "docker compose ps api | grep -q '(healthy)'"
curl -s http://localhost:8080/api/v1/items -H "Authorization: Bearer $TOKEN" | jq '.total'
curl -s -m 3 localhost:8000/health || echo "port 8000 not exposed on host (correct)"
docker compose logs nginx | grep '"GET /api/v1/items' | tail -n 1
git add . && git commit -qm "Task 7: compose stack with postgres and nginx"

log "Task 8: schema evolution and 502 drill"
curl -s -X POST http://localhost:8080/api/v1/items -H "Authorization: Bearer $TOKEN" \
  -H 'Content-Type: application/json' \
  -d '{"name":"wd-8tb-hdd","quantity":2,"price":150,"location":"rack-A3"}' | jq -c .
sed -i '/price = db.Column(db.Float/a\    location = db.Column(db.String(64), nullable=True)' app/models.py
sed -i '/price = fields.Float/a\    location = fields.Str(allow_none=True, validate=validate.Length(max=64))' app/schemas.py
grep -n location app/models.py app/schemas.py
cat <<'EOF' >> tests/test_items.py


def test_location_roundtrip(client, user_token, auth):
    resp = _create(client, user_token, auth, name="loc-test", location="rack-B1")
    assert resp.status_code == 201
    assert resp.get_json()["location"] == "rack-B1"
    long = client.patch(f"/api/v1/items/{resp.get_json()['id']}", json={"location": "x" * 65},
                        headers=auth(user_token))
    assert long.status_code == 422
EOF
python -m pytest
source .venv/bin/activate
export FLASK_APP=wsgi:app
unset APP_ENV DATABASE_URL
flask db upgrade
flask db migrate -m "add location to items"
cat migrations/versions/*_add_location_to_items.py | sed -n '/def upgrade/,$p'
flask db upgrade
flask db downgrade
flask db upgrade
flask db history
docker compose exec -T db pg_dump -U inventory -d inventory > /tmp/inventory-pre-location.sql
ls -lh /tmp/inventory-pre-location.sql
docker build -t inventory-api:1.1 -t inventory-api:1.0 .
docker compose up -d --build api
wuntil 120 "docker compose ps api | grep -q '(healthy)'"
docker compose logs api | grep "Running upgrade"
docker compose exec -T db psql -U inventory -d inventory -c "\d items" | grep location
docker compose exec -T db psql -U inventory -d inventory -tAc "SELECT version_num FROM alembic_version;"
wuntil 60 "curl -s localhost:8080/health | grep -q ok"
curl -s -X POST http://localhost:8080/api/v1/items -H "Authorization: Bearer $TOKEN" \
  -H 'Content-Type: application/json' \
  -d '{"name":"wd-8tb-hdd","quantity":2,"price":150,"location":"rack-A3"}' | jq -c '{id,name,location}'
curl -s http://localhost:8080/api/v1/items/1 -H "Authorization: Bearer $TOKEN" | jq -c '{name,location}'
docker compose stop api
curl -s -o /dev/null -w 'status: %{http_code}\n' -m 15 http://localhost:8080/health
docker compose logs nginx --tail 5 | grep -E "error|upstream"
curl -s http://localhost:8080/nginx-health
docker compose start api
wuntil 120 "docker compose ps api | grep -q '(healthy)'"
docker compose ps api
curl -s -o /dev/null -w 'status: %{http_code}\n' http://localhost:8080/health
docker compose restart nginx
sleep 3
curl -s -o /dev/null -w 'status: %{http_code}\n' http://localhost:8080/health
python -m pytest | tail -n 1
docker compose exec -T db psql -U inventory -d inventory -tAc "SELECT count(*) FROM items WHERE location IS NOT NULL;"
curl -s -o /dev/null -w '%{http_code}\n' http://localhost:8080/health
git add . && git commit -qm "Task 8: add item location column and migration"
git tag v1.1
git log --oneline | head -n 3

log "Validation"
cat <<'EOF' > validate_lab.sh
#!/usr/bin/env bash
# Validates the Flask Inventory API lab
cd ~/inventory-api || exit 1
source .venv/bin/activate
export FLASK_APP=wsgi:app
BASE=http://localhost:8080
PASS=0; FAIL=0
check() {  # check "description" command...
  local desc="$1"; shift
  if "$@" >/dev/null 2>&1; then echo "[PASS] $desc"; PASS=$((PASS+1));
  else echo "[FAIL] $desc"; FAIL=$((FAIL+1)); fi
}

# Task 1
check "T1 app factory and blueprints present" test -f app/__init__.py -a -f app/health.py -a -f wsgi.py
check "T1 requirements pinned (Flask==3.0.3)" grep -q '^Flask==3.0.3' requirements.txt
# Task 2
check "T2 at least 2 migration revisions"     bash -c '[ $(ls migrations/versions/*.py | wc -l) -ge 2 ]'
check "T2 local DB at head"                   bash -c 'flask db current 2>/dev/null | grep -q "(head)"'
# Task 3 and 4
check "T3 schemas define ItemSchema"          grep -q 'class ItemSchema' app/schemas.py
check "T4 delete restricted to admins"        grep -q '@admin_required' app/items/routes.py
check "T4 create-admin CLI registered"        bash -c 'flask --help | grep -q create-admin'
# Task 5
check "T5 pytest suite passes (>=16 tests)"   bash -c 'python -m pytest 2>&1 | tail -n1 | grep -Eq "^(1[6-9]|[2-9][0-9]) passed"'
check "T5 TODO test implemented"              bash -c '! grep -q "pytest.fail(\"TODO" tests/test_items.py'
# Task 6
check "T6 image exists"                       docker image inspect inventory-api:1.0
check "T6 container runs as non-root"         bash -c '[ "$(docker compose exec -T api id -u)" = "10001" ]'
# Task 7
check "T7 three services running"             bash -c '[ $(docker compose ps --status running -q | wc -l) -eq 3 ]'
check "T7 api reports healthy"                bash -c 'docker compose ps api | grep -q "(healthy)"'
check "T7 health via nginx is 200"            bash -c '[ "$(curl -s -o /dev/null -w "%{http_code}" $BASE/health)" = "200" ]'
check "T7 api port not published on host"     bash -c '! curl -s -m 2 localhost:8000/health'

docker compose exec -T api flask create-admin --username validator-admin --password 'ValidatorPass1!' >/dev/null 2>&1
curl -s -X POST $BASE/api/v1/auth/register -H 'Content-Type: application/json' \
  -d '{"username":"validator","password":"validatorpw1"}' >/dev/null
UT=$(curl -s -X POST $BASE/api/v1/auth/login -H 'Content-Type: application/json' \
  -d '{"username":"validator","password":"validatorpw1"}' | jq -r .access_token)
AT=$(curl -s -X POST $BASE/api/v1/auth/login -H 'Content-Type: application/json' \
  -d '{"username":"validator-admin","password":"ValidatorPass1!"}' | jq -r .access_token)
NAME="val-$(date +%s)"
ID=$(curl -s -X POST $BASE/api/v1/items -H "Authorization: Bearer $UT" -H 'Content-Type: application/json' \
  -d "{\"name\":\"$NAME\",\"quantity\":1,\"price\":1,\"location\":\"rack-Z9\"}" | jq -r .id)

check "T4 unauthenticated list is 401"        bash -c '[ "$(curl -s -o /dev/null -w "%{http_code}" '$BASE'/api/v1/items)" = "401" ]'
check "T8 item created with location"         bash -c '[ "'"$ID"'" != "null" ] && [ -n "'"$ID"'" ]'
check "T4 user delete forbidden (403)"        bash -c '[ "$(curl -s -o /dev/null -w "%{http_code}" -X DELETE -H "Authorization: Bearer '"$UT"'" '$BASE'/api/v1/items/'"$ID"')" = "403" ]'
check "T4 admin delete succeeds (204)"        bash -c '[ "$(curl -s -o /dev/null -w "%{http_code}" -X DELETE -H "Authorization: Bearer '"$AT"'" '$BASE'/api/v1/items/'"$ID"')" = "204" ]'
# Task 8
check "T8 location column in PostgreSQL"      bash -c 'docker compose exec -T db psql -U inventory -d inventory -c "\d items" | grep -q location'
check "T8 Postgres alembic version == head"   bash -c '[ "$(docker compose exec -T db psql -U inventory -d inventory -tAc "SELECT version_num FROM alembic_version")" = "$(flask db heads 2>/dev/null | awk "{print \$1}")" ]'
check "T8 git tag v1.1 exists"                git rev-parse -q --verify refs/tags/v1.1

echo "----------------------------------------"
echo "Passed: $PASS   Failed: $FAIL"
[ "$FAIL" -eq 0 ]
EOF
chmod +x validate_lab.sh
./validate_lab.sh
echo "LAB49 DONE"
# END_OF_LAB49

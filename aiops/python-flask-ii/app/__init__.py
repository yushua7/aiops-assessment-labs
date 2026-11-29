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

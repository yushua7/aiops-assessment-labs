from flask_jwt_extended import JWTManager
from flask_migrate import Migrate
from flask_sqlalchemy import SQLAlchemy

# Created unbound here, bound to an app inside create_app()
db = SQLAlchemy()
migrate = Migrate()
jwt = JWTManager()

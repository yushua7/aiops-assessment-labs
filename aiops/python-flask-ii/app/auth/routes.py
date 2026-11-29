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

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

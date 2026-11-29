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

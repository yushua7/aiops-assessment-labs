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

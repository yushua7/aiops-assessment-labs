from marshmallow import Schema, fields, validate


class ItemSchema(Schema):
    id = fields.Int(dump_only=True)
    name = fields.Str(required=True, validate=validate.Length(min=1, max=80))
    quantity = fields.Int(required=True, validate=validate.Range(min=0))
    price = fields.Float(required=True, validate=validate.Range(min=0))
    location = fields.Str(allow_none=True, validate=validate.Length(max=64))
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

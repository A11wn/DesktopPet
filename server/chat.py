"""Reserved Lv.7 chat endpoint. Model integration is deferred."""

from flask import Blueprint

from .common import body, device_id, problem, text_field
from .pet import unlocked_level


bp = Blueprint("chat", __name__)


@bp.post("/api/pet/chat")
def chat():
    owner = device_id()
    if unlocked_level(owner) < 7:
        problem(403, "chat_locked")
    text_field(body().get("message"), "message", 2000)
    problem(503, "chat_not_enabled")

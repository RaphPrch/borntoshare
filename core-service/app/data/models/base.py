# app/data/models/base.py
import json
from datetime import datetime

from sqlalchemy.orm import DeclarativeBase, Mapped, mapped_column
from sqlalchemy import DateTime, SmallInteger, Text, func
from sqlalchemy.types import TypeDecorator


class Base(DeclarativeBase):
    pass


class IntBool(TypeDecorator):
    """A flag stored as SMALLINT 0/1 (the SQL of the services compares it with 1 / 0), read back as a bool."""

    impl = SmallInteger
    cache_ok = True

    def process_bind_param(self, value, dialect):
        return None if value is None else int(bool(value))

    def process_result_value(self, value, dialect):
        return None if value is None else bool(value)


class JSONText(TypeDecorator):
    """JSON stored as TEXT (the SQL of the services reads it with CAST(… AS JSONB)), read back as Python objects."""

    impl = Text
    cache_ok = True

    def process_bind_param(self, value, dialect):
        return None if value is None else json.dumps(value, ensure_ascii=False, separators=(",", ":"))

    def process_result_value(self, value, dialect):
        if value is None or not isinstance(value, str):
            return value
        try:
            return json.loads(value)
        except ValueError:
            return None


class TimestampMixin:
    """
    Standard timestamp mixin.

    - created_at: set by DB on INSERT
    - updated_at: set by DB on INSERT and UPDATE
    - TIMESTAMP in PostgreSQL (timezone-naive, UTC by convention)
    """

    created_at: Mapped[datetime] = mapped_column(
        DateTime(timezone=False),
        nullable=False,
        server_default=func.now(),
    )

    updated_at: Mapped[datetime] = mapped_column(
        DateTime(timezone=False),
        nullable=False,
        server_default=func.now(),
        onupdate=func.now(),
    )

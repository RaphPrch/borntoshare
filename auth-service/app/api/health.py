import logging

from fastapi import APIRouter
from fastapi.responses import JSONResponse

from app.services.session_store import ValkeySessionStore, get_session_store

logger = logging.getLogger("auth-service.health")

router = APIRouter(tags=["health"])


@router.get("/health/live")
def health_live():
    """Liveness: the process answers, whatever its dependencies."""
    return {"status": "ok", "service": "auth-service"}


@router.get("/health")
def health():
    """Container healthcheck: answers 503 when the session store (Valkey) cannot be reached."""
    checks: dict[str, str] = {}
    store = get_session_store()
    if isinstance(store, ValkeySessionStore):
        try:
            store.ping()
            checks["sessions"] = "ok"
        except Exception as exc:
            logger.warning("Health: session store unavailable | err=%s", str(exc)[:300])
            checks["sessions"] = "unavailable (see the service log)"
    healthy = all(value == "ok" for value in checks.values())
    body = {"status": "ok" if healthy else "down", "service": "auth-service", "checks": checks}
    return body if healthy else JSONResponse(status_code=503, content=body)

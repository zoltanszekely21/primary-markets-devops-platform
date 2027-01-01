"""
Primary Markets – Issuance Service
Manages bond/equity issuance lifecycle: PENDING -> BOOK_BUILDING -> PRICED -> SETTLED.
Instrumented with Datadog APM via ddtrace.
"""

from __future__ import annotations

import logging
import os
import sys
import uuid
from datetime import datetime, timezone
from typing import Any

from fastapi import FastAPI, HTTPException, status
from fastapi.responses import JSONResponse
from fastapi.requests import Request
from pydantic import BaseModel, Field
from pythonjsonlogger import jsonlogger

# ---------------------------------------------------------------------------
# Datadog APM
# ---------------------------------------------------------------------------
try:
    import ddtrace
    from ddtrace.contrib.fastapi import TraceMiddleware  # type: ignore[import]

    ddtrace.patch_all()
    _DD_ENABLED = True
except Exception:
    _DD_ENABLED = False
    TraceMiddleware = None  # type: ignore[assignment,misc]


# ---------------------------------------------------------------------------
# Structured JSON logging
# ---------------------------------------------------------------------------

def _configure_logging() -> logging.Logger:
    log_level = os.environ.get("LOG_LEVEL", "INFO").upper()
    handler = logging.StreamHandler(sys.stdout)
    formatter = jsonlogger.JsonFormatter(
        fmt="%(asctime)s %(name)s %(levelname)s %(message)s",
        datefmt="%Y-%m-%dT%H:%M:%S",
        rename_fields={"asctime": "timestamp", "levelname": "level"},
    )
    handler.setFormatter(formatter)
    root = logging.getLogger()
    root.handlers.clear()
    root.addHandler(handler)
    root.setLevel(log_level)
    return logging.getLogger("issuance-service")


logger = _configure_logging()

# ---------------------------------------------------------------------------
# Config
# ---------------------------------------------------------------------------

ENV: str = os.environ.get("ENV", "dev")
SERVICE_NAME: str = os.environ.get("SERVICE_NAME", "issuance-service")

# ---------------------------------------------------------------------------
# Domain models
# ---------------------------------------------------------------------------

# Valid lifecycle states and allowed transitions
_LIFECYCLE: dict[str, str | None] = {
    "PENDING": "BOOK_BUILDING",
    "BOOK_BUILDING": "PRICED",
    "PRICED": "SETTLED",
    "SETTLED": None,  # terminal state
}


class IssuanceRequest(BaseModel):
    issuer: str = Field(..., description="Legal name of the issuing entity")
    isin: str = Field(..., min_length=12, max_length=12, description="ISIN (12 chars)")
    amount: float = Field(..., gt=0, description="Nominal amount in the given currency")
    currency: str = Field(..., min_length=3, max_length=3, description="ISO 4217 currency")
    maturity_date: str = Field(..., description="Maturity date ISO-8601 (YYYY-MM-DD)")


class IssuanceResponse(BaseModel):
    id: str
    issuer: str
    isin: str
    amount: float
    currency: str
    maturity_date: str
    status: str
    created_at: str
    updated_at: str


class StatusUpdateRequest(BaseModel):
    action: str = Field(
        ...,
        description="Must be 'advance' to move issuance to the next lifecycle state",
    )


# ---------------------------------------------------------------------------
# In-memory store  (replace with SQLAlchemy + RDS in production)
# ---------------------------------------------------------------------------

_store: dict[str, dict[str, Any]] = {}


def _now_iso() -> str:
    return datetime.now(tz=timezone.utc).isoformat()


def _audit_log(issuance_id: str, from_state: str, to_state: str) -> None:
    """Emit a structured audit event for every state transition."""
    logger.info(
        "Issuance state transition",
        extra={
            "event": "issuance.state_transition",
            "issuance_id": issuance_id,
            "from_state": from_state,
            "to_state": to_state,
            "timestamp": _now_iso(),
        },
    )


# ---------------------------------------------------------------------------
# FastAPI app
# ---------------------------------------------------------------------------

app = FastAPI(
    title="Primary Markets – Issuance Service",
    description="Manages bond and equity issuance lifecycle.",
    version="1.0.0",
    docs_url="/docs" if ENV != "prod" else None,
    redoc_url=None,
)

if _DD_ENABLED and TraceMiddleware is not None:
    app.add_middleware(TraceMiddleware, service=SERVICE_NAME)


# ---------------------------------------------------------------------------
# Health / readiness
# ---------------------------------------------------------------------------

@app.get("/health", tags=["ops"])
async def health() -> dict[str, str]:
    return {"status": "ok", "service": SERVICE_NAME}


@app.get("/ready", tags=["ops"])
async def ready() -> dict[str, str]:
    return {"status": "ready", "service": SERVICE_NAME}


# ---------------------------------------------------------------------------
# Issuance CRUD + lifecycle
# ---------------------------------------------------------------------------

@app.get("/issuances", response_model=list[IssuanceResponse], tags=["issuances"])
async def list_issuances() -> list[dict[str, Any]]:
    """Return all issuances."""
    return list(_store.values())


@app.post(
    "/issuances",
    response_model=IssuanceResponse,
    status_code=status.HTTP_201_CREATED,
    tags=["issuances"],
)
async def create_issuance(req: IssuanceRequest) -> dict[str, Any]:
    """Create a new issuance in PENDING state."""
    issuance_id = str(uuid.uuid4())
    now = _now_iso()
    record: dict[str, Any] = {
        "id": issuance_id,
        "issuer": req.issuer,
        "isin": req.isin,
        "amount": req.amount,
        "currency": req.currency.upper(),
        "maturity_date": req.maturity_date,
        "status": "PENDING",
        "created_at": now,
        "updated_at": now,
    }
    _store[issuance_id] = record
    logger.info(
        "Issuance created",
        extra={
            "event": "issuance.created",
            "issuance_id": issuance_id,
            "isin": req.isin,
            "issuer": req.issuer,
        },
    )
    return record


@app.get(
    "/issuances/{issuance_id}",
    response_model=IssuanceResponse,
    tags=["issuances"],
)
async def get_issuance(issuance_id: str) -> dict[str, Any]:
    """Fetch a single issuance by ID."""
    record = _store.get(issuance_id)
    if record is None:
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND,
            detail=f"Issuance '{issuance_id}' not found",
        )
    return record


@app.patch(
    "/issuances/{issuance_id}/status",
    response_model=IssuanceResponse,
    tags=["issuances"],
)
async def advance_issuance_status(
    issuance_id: str,
    body: StatusUpdateRequest,
) -> dict[str, Any]:
    """
    Advance issuance lifecycle to the next state.
    State machine: PENDING -> BOOK_BUILDING -> PRICED -> SETTLED.
    Body must contain {"action": "advance"}.
    """
    if body.action.lower() != "advance":
        raise HTTPException(
            status_code=status.HTTP_422_UNPROCESSABLE_ENTITY,
            detail="Only 'advance' action is supported",
        )

    record = _store.get(issuance_id)
    if record is None:
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND,
            detail=f"Issuance '{issuance_id}' not found",
        )

    current_state: str = record["status"]
    next_state = _LIFECYCLE.get(current_state)

    if next_state is None:
        raise HTTPException(
            status_code=status.HTTP_409_CONFLICT,
            detail=f"Issuance is already in terminal state '{current_state}'",
        )

    record["status"] = next_state
    record["updated_at"] = _now_iso()

    _audit_log(issuance_id, from_state=current_state, to_state=next_state)

    return record


# ---------------------------------------------------------------------------
# Global exception handler
# ---------------------------------------------------------------------------

@app.exception_handler(Exception)
async def unhandled_exception_handler(request: Request, exc: Exception) -> JSONResponse:
    logger.exception("Unhandled exception", extra={"path": request.url.path})
    return JSONResponse(
        status_code=status.HTTP_500_INTERNAL_SERVER_ERROR,
        content={"detail": "An unexpected error occurred."},
    )


# ---------------------------------------------------------------------------
# Entrypoint
# ---------------------------------------------------------------------------

if __name__ == "__main__":
    import uvicorn

    uvicorn.run(
        "app:app",
        host="0.0.0.0",
        port=8080,
        workers=2,
        log_config=None,
        access_log=False,
    )

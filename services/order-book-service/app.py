"""
Primary Markets – Order Book Service
Manages investor order books for active issuances.
Tracks demand, prices, and computes oversubscription ratios.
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
    return logging.getLogger("order-book-service")


logger = _configure_logging()

# ---------------------------------------------------------------------------
# Config
# ---------------------------------------------------------------------------

ENV: str = os.environ.get("ENV", "dev")
SERVICE_NAME: str = os.environ.get("SERVICE_NAME", "order-book-service")

# ---------------------------------------------------------------------------
# Domain models
# ---------------------------------------------------------------------------


class OrderEntry(BaseModel):
    """A single investor order placed against an issuance."""

    investor_id: str = Field(..., description="Unique identifier for the investor")
    amount: float = Field(..., gt=0, description="Requested nominal amount")
    price: float = Field(..., gt=0, description="Limit price offered by the investor")


class OrderEntryResponse(OrderEntry):
    """OrderEntry enriched with server-generated fields."""

    order_id: str
    submitted_at: str


class OrderBook(BaseModel):
    """Aggregate order book for a single issuance."""

    issuance_id: str
    status: str  # OPEN | CLOSED
    entries: list[OrderEntryResponse]
    created_at: str
    updated_at: str


class OrderBookSummary(BaseModel):
    """High-level demand statistics for an issuance's order book."""

    issuance_id: str
    total_orders: int
    total_demand: float
    average_price: float
    # If the issuance has a target_size set, we calculate oversubscription.
    # Otherwise, None.
    target_size: float | None
    oversubscription_ratio: float | None
    status: str


class CreateOrderBookRequest(BaseModel):
    """Optional body when explicitly initialising a book (target_size helps maths)."""

    target_size: float | None = Field(
        default=None,
        gt=0,
        description="Nominal target size of the issuance (used for oversubscription calc)",
    )


# ---------------------------------------------------------------------------
# In-memory store
# ---------------------------------------------------------------------------

# key: issuance_id -> {"status": str, "entries": [...], "target_size": float|None, ...}
_books: dict[str, dict[str, Any]] = {}


def _now_iso() -> str:
    return datetime.now(tz=timezone.utc).isoformat()


def _get_or_create_book(issuance_id: str) -> dict[str, Any]:
    """Return the order book, creating an empty OPEN one if it does not exist."""
    if issuance_id not in _books:
        now = _now_iso()
        _books[issuance_id] = {
            "issuance_id": issuance_id,
            "status": "OPEN",
            "entries": [],
            "target_size": None,
            "created_at": now,
            "updated_at": now,
        }
        logger.info(
            "Order book created",
            extra={"event": "orderbook.created", "issuance_id": issuance_id},
        )
    return _books[issuance_id]


# ---------------------------------------------------------------------------
# FastAPI app
# ---------------------------------------------------------------------------

app = FastAPI(
    title="Primary Markets – Order Book Service",
    description="Manages investor demand for primary-market issuances.",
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
# Order book routes
# ---------------------------------------------------------------------------

@app.get(
    "/orderbook/{issuance_id}",
    response_model=OrderBook,
    tags=["orderbook"],
)
async def get_order_book(issuance_id: str) -> dict[str, Any]:
    """
    Retrieve the full order book for the given issuance.
    An empty OPEN book is created on first access (lazy initialisation).
    """
    book = _get_or_create_book(issuance_id)
    return book


@app.post(
    "/orderbook/{issuance_id}/orders",
    response_model=OrderEntryResponse,
    status_code=status.HTTP_201_CREATED,
    tags=["orderbook"],
)
async def submit_order(issuance_id: str, order: OrderEntry) -> dict[str, Any]:
    """
    Submit an investor order against an issuance order book.
    Returns 409 if the book is closed.
    """
    book = _get_or_create_book(issuance_id)

    if book["status"] != "OPEN":
        raise HTTPException(
            status_code=status.HTTP_409_CONFLICT,
            detail=f"Order book for issuance '{issuance_id}' is not open (status={book['status']})",
        )

    entry: dict[str, Any] = {
        "order_id": str(uuid.uuid4()),
        "investor_id": order.investor_id,
        "amount": order.amount,
        "price": order.price,
        "submitted_at": _now_iso(),
    }
    book["entries"].append(entry)
    book["updated_at"] = _now_iso()

    logger.info(
        "Order submitted",
        extra={
            "event": "orderbook.order_submitted",
            "issuance_id": issuance_id,
            "order_id": entry["order_id"],
            "investor_id": order.investor_id,
            "amount": order.amount,
            "price": order.price,
        },
    )
    return entry


@app.get(
    "/orderbook/{issuance_id}/summary",
    response_model=OrderBookSummary,
    tags=["orderbook"],
)
async def get_order_book_summary(issuance_id: str) -> dict[str, Any]:
    """
    Return aggregated demand statistics for an issuance:
    - Total number of orders
    - Total nominal demand
    - Weighted average price
    - Oversubscription ratio (if target_size is known)
    """
    book = _get_or_create_book(issuance_id)
    entries: list[dict[str, Any]] = book["entries"]

    total_orders = len(entries)
    total_demand = sum(e["amount"] for e in entries)

    if total_demand > 0:
        average_price = sum(e["amount"] * e["price"] for e in entries) / total_demand
    else:
        average_price = 0.0

    target_size: float | None = book.get("target_size")
    oversubscription_ratio: float | None = None
    if target_size is not None and target_size > 0 and total_demand > 0:
        oversubscription_ratio = round(total_demand / target_size, 4)

    logger.info(
        "Order book summary requested",
        extra={
            "event": "orderbook.summary_requested",
            "issuance_id": issuance_id,
            "total_orders": total_orders,
            "total_demand": total_demand,
            "oversubscription_ratio": oversubscription_ratio,
        },
    )

    return {
        "issuance_id": issuance_id,
        "total_orders": total_orders,
        "total_demand": total_demand,
        "average_price": round(average_price, 6),
        "target_size": target_size,
        "oversubscription_ratio": oversubscription_ratio,
        "status": book["status"],
    }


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

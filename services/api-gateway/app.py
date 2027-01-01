"""
Primary Markets – API Gateway
Proxies requests to issuance-service and order-book-service.
Instrumented with Datadog APM via ddtrace.
"""

from __future__ import annotations

import logging
import os
import sys
from contextlib import asynccontextmanager
from typing import Any

import httpx
from fastapi import FastAPI, HTTPException, Request, status
from fastapi.responses import JSONResponse
from pythonjsonlogger import jsonlogger

# ---------------------------------------------------------------------------
# Datadog APM – patch_all() must be called before any framework import so
# that auto-instrumentation hooks are installed.  TraceMiddleware is added
# after the app is created.
# ---------------------------------------------------------------------------
try:
    import ddtrace
    from ddtrace.contrib.fastapi import TraceMiddleware  # type: ignore[import]

    ddtrace.patch_all()
    _DD_ENABLED = True
except Exception:  # ddtrace unavailable in pure unit-test environments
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
    return logging.getLogger("api-gateway")


logger = _configure_logging()


# ---------------------------------------------------------------------------
# Configuration
# ---------------------------------------------------------------------------

ISSUANCE_SERVICE_URL: str = os.environ.get(
    "ISSUANCE_SERVICE_URL", "http://issuance-service:8080"
).rstrip("/")

ORDER_BOOK_SERVICE_URL: str = os.environ.get(
    "ORDER_BOOK_SERVICE_URL", "http://order-book-service:8080"
).rstrip("/")

ENV: str = os.environ.get("ENV", "dev")
SERVICE_NAME: str = os.environ.get("SERVICE_NAME", "api-gateway")

# ---------------------------------------------------------------------------
# HTTP client lifecycle – single shared AsyncClient per process
# ---------------------------------------------------------------------------

_http_client: httpx.AsyncClient | None = None


@asynccontextmanager
async def lifespan(app: FastAPI):  # noqa: D401
    global _http_client
    _http_client = httpx.AsyncClient(
        timeout=httpx.Timeout(connect=5.0, read=30.0, write=10.0, pool=5.0),
        limits=httpx.Limits(max_connections=100, max_keepalive_connections=20),
    )
    logger.info(
        "API Gateway started",
        extra={"env": ENV, "issuance_url": ISSUANCE_SERVICE_URL,
               "order_book_url": ORDER_BOOK_SERVICE_URL},
    )
    yield
    await _http_client.aclose()
    logger.info("API Gateway shut down")


# ---------------------------------------------------------------------------
# FastAPI application
# ---------------------------------------------------------------------------

app = FastAPI(
    title="Primary Markets – API Gateway",
    description="Entry point for the primary markets issuance platform.",
    version="1.0.0",
    lifespan=lifespan,
    docs_url="/docs" if ENV != "prod" else None,
    redoc_url=None,
)

if _DD_ENABLED and TraceMiddleware is not None:
    app.add_middleware(TraceMiddleware, service=SERVICE_NAME)


# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------

async def _proxy_get(url: str, params: dict[str, Any] | None = None) -> dict[str, Any]:
    """Forward a GET to an upstream service and return parsed JSON."""
    assert _http_client is not None, "HTTP client not initialised"
    try:
        resp = await _http_client.get(url, params=params)
        resp.raise_for_status()
        return resp.json()
    except httpx.TimeoutException as exc:
        logger.error("Upstream timeout", extra={"url": url, "error": str(exc)})
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail=f"Upstream service timed out: {url}",
        ) from exc
    except httpx.HTTPStatusError as exc:
        logger.error(
            "Upstream HTTP error",
            extra={"url": url, "status": exc.response.status_code},
        )
        raise HTTPException(
            status_code=exc.response.status_code,
            detail=exc.response.text,
        ) from exc
    except httpx.RequestError as exc:
        logger.error("Upstream request error", extra={"url": url, "error": str(exc)})
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail=f"Could not reach upstream service: {url}",
        ) from exc


async def _proxy_post(url: str, body: dict[str, Any]) -> dict[str, Any]:
    """Forward a POST with a JSON body to an upstream service."""
    assert _http_client is not None, "HTTP client not initialised"
    try:
        resp = await _http_client.post(url, json=body)
        resp.raise_for_status()
        return resp.json()
    except httpx.TimeoutException as exc:
        logger.error("Upstream timeout", extra={"url": url, "error": str(exc)})
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail=f"Upstream service timed out: {url}",
        ) from exc
    except httpx.HTTPStatusError as exc:
        logger.error(
            "Upstream HTTP error",
            extra={"url": url, "status": exc.response.status_code},
        )
        raise HTTPException(
            status_code=exc.response.status_code,
            detail=exc.response.text,
        ) from exc
    except httpx.RequestError as exc:
        logger.error("Upstream request error", extra={"url": url, "error": str(exc)})
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail=f"Could not reach upstream service: {url}",
        ) from exc


# ---------------------------------------------------------------------------
# Health / readiness endpoints
# ---------------------------------------------------------------------------

@app.get("/health", tags=["ops"])
async def health() -> dict[str, str]:
    """Kubernetes liveness probe."""
    return {"status": "ok", "service": SERVICE_NAME}


@app.get("/ready", tags=["ops"])
async def ready() -> dict[str, str]:
    """Kubernetes readiness probe – verifies the HTTP client is initialised."""
    if _http_client is None:
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail="HTTP client not ready",
        )
    return {"status": "ready", "service": SERVICE_NAME}


# ---------------------------------------------------------------------------
# Issuance routes (proxy to issuance-service)
# ---------------------------------------------------------------------------

@app.get("/issuances", tags=["issuances"])
async def list_issuances(request: Request) -> Any:
    """List all issuances from the issuance-service."""
    logger.info("Listing issuances", extra={"client": request.client})
    return await _proxy_get(f"{ISSUANCE_SERVICE_URL}/issuances")


@app.post("/issuances", status_code=status.HTTP_201_CREATED, tags=["issuances"])
async def create_issuance(request: Request) -> Any:
    """Create a new issuance – proxies the request body to issuance-service."""
    body = await request.json()
    logger.info(
        "Creating issuance",
        extra={"isin": body.get("isin"), "issuer": body.get("issuer")},
    )
    return await _proxy_post(f"{ISSUANCE_SERVICE_URL}/issuances", body)


# ---------------------------------------------------------------------------
# Order-book routes (proxy to order-book-service)
# ---------------------------------------------------------------------------

@app.get("/orderbook", tags=["orderbook"])
async def get_orderbook(issuance_id: str) -> Any:
    """Retrieve the order book for a given issuance_id."""
    logger.info("Fetching order book", extra={"issuance_id": issuance_id})
    return await _proxy_get(
        f"{ORDER_BOOK_SERVICE_URL}/orderbook/{issuance_id}"
    )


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
        log_config=None,  # use our own JSON logger; suppress uvicorn's default
        access_log=False,
    )

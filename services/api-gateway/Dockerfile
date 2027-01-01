# ---------------------------------------------------------------------------
# Stage 1 – builder: install Python dependencies into an isolated prefix
# ---------------------------------------------------------------------------
FROM python:3.12-slim AS builder

WORKDIR /build

# Install build-time system dependencies
RUN apt-get update \
    && apt-get install -y --no-install-recommends gcc libffi-dev \
    && rm -rf /var/lib/apt/lists/*

COPY requirements.txt .

# Install all packages into /install so we can copy them cleanly to runtime
RUN pip install --no-cache-dir --upgrade pip \
    && pip install --no-cache-dir --prefix=/install -r requirements.txt

# ---------------------------------------------------------------------------
# Stage 2 – runtime: minimal image with no build tooling
# ---------------------------------------------------------------------------
FROM python:3.12-slim AS runtime

# Security: never run as root
ARG UID=1000
ARG GID=1000
RUN groupadd --gid "${GID}" appgroup \
    && useradd --uid "${UID}" --gid appgroup --no-create-home --shell /bin/false appuser

# Copy installed packages from builder stage
COPY --from=builder /install /usr/local

# Copy application source
WORKDIR /app
COPY app.py .

# Ensure the process has no write access outside /tmp (readOnlyRootFilesystem)
RUN chown -R appuser:appgroup /app

USER appuser

EXPOSE 8080

HEALTHCHECK --interval=30s --timeout=5s --start-period=15s --retries=3 \
    CMD python -c "import urllib.request; urllib.request.urlopen('http://localhost:8080/health')" || exit 1

CMD ["uvicorn", "app:app", "--host", "0.0.0.0", "--port", "8080", "--workers", "2"]

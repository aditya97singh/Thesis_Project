"""payment-lite: a minimal payment API for the chaos experiment.

It re-implements the part of Apache Fineract's savings-deposit path that the
experiment measures: a deposit posted with an Idempotency-Key, the key stored
in the same database transaction as the payment, and the account balance
updated in that transaction. Everything else in Fineract is left out.

Endpoints
  GET  /health              200 if the app can run a query on its database
  GET  /metrics             Prometheus metrics (requests, latency, payments, connection pool)
  POST /accounts/seed?n=50  creates accounts up to n (safe to call again), returns their ids
  GET  /accounts/{id}       balance of one account
  POST /payments            body {"account_id": int, "amount": number, "receipt": str}
                            header Idempotency-Key (required)

Every payment is one database transaction: the idempotency key (when enabled),
the payment row and the balance update commit together or not at all.

Environment
  DB_HOST, DB_PORT, DB_NAME, DB_USER, DB_PASSWORD   database connection
  IDEMPOTENCY   "on" (default) or "off"; off stores every request, even a retry
"""
import os
import time
from decimal import Decimal

from fastapi import FastAPI, Header, HTTPException, Request, Response
from fastapi.responses import JSONResponse
from prometheus_client import CONTENT_TYPE_LATEST, Counter, Gauge, Histogram, generate_latest
from psycopg_pool import ConnectionPool, PoolTimeout
from pydantic import BaseModel, Field

DSN = (
    f"host={os.environ.get('DB_HOST', 'bank-db')} "
    f"port={os.environ.get('DB_PORT', '5432')} "
    f"dbname={os.environ.get('DB_NAME', 'payments')} "
    f"user={os.environ['DB_USER']} password={os.environ['DB_PASSWORD']} "
    "connect_timeout=2 options='-c statement_timeout=5000'"
)
IDEMPOTENCY = os.environ.get("IDEMPOTENCY", "on").lower() == "on"

SCHEMA = """
CREATE TABLE IF NOT EXISTS accounts (
  id      SERIAL PRIMARY KEY,
  balance NUMERIC(14,2) NOT NULL DEFAULT 0
);
CREATE TABLE IF NOT EXISTS payments (
  id              BIGSERIAL PRIMARY KEY,
  idempotency_key TEXT NOT NULL,
  receipt         TEXT NOT NULL,
  account_id      INT NOT NULL REFERENCES accounts(id),
  amount          NUMERIC(14,2) NOT NULL CHECK (amount > 0),
  created_at      TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS payments_receipt_idx ON payments (receipt);
CREATE TABLE IF NOT EXISTS idempotency_keys (
  key        TEXT PRIMARY KEY,
  payment_id BIGINT NOT NULL REFERENCES payments(id)
);
"""

POOL_MAX = 20
pool = ConnectionPool(DSN, min_size=2, max_size=POOL_MAX, timeout=3, open=False)
app = FastAPI(title="payment-lite")

# --- Prometheus metrics: the service's own view (k6 gives the clients' view) ---------
REQUESTS = Counter("payment_http_requests_total", "HTTP requests handled",
                   ["path", "method", "code"])
LATENCY = Histogram("payment_http_request_duration_seconds", "Time to handle a request",
                    ["path"],
                    buckets=(.005, .01, .025, .05, .1, .2, .3, .5, 1, 2, 3, 5, 10))
PAYMENTS = Counter("payment_payments_total",
                   "Payment requests by outcome: created, replayed, rejected (4xx), failed (5xx)",
                   ["result"])
POOL_TIMEOUTS = Counter("payment_db_pool_timeouts_total",
                        "Requests that waited too long for a database connection")
Gauge("payment_db_pool_max", "Maximum connections in the pool").set(POOL_MAX)
Gauge("payment_db_pool_in_use", "Connections currently lent out").set_function(
    lambda: _pool_stat("pool_size") - _pool_stat("pool_available"))
Gauge("payment_db_pool_waiting", "Requests waiting for a connection").set_function(
    lambda: _pool_stat("requests_waiting"))


def _pool_stat(key: str) -> float:
    # psycopg_pool leaves out keys whose value is 0
    try:
        return float(pool.get_stats().get(key, 0))
    except Exception:
        return 0.0


@app.middleware("http")
async def measure(request: Request, call_next):
    start = time.perf_counter()
    code = 500
    try:
        response = await call_next(request)
        code = response.status_code
        return response
    finally:
        route = request.scope.get("route")
        path = getattr(route, "path", "other")  # route template keeps label values few
        if path != "/metrics":
            LATENCY.labels(path).observe(time.perf_counter() - start)
            REQUESTS.labels(path, request.method, str(code)).inc()
        if path == "/payments":
            result = {201: "created", 200: "replayed"}.get(code)
            PAYMENTS.labels(result or ("failed" if code >= 500 else "rejected")).inc()


@app.exception_handler(PoolTimeout)
def pool_timeout(request: Request, exc: PoolTimeout):
    # Every connection is busy (for example, all waiting for synchronous replication)
    POOL_TIMEOUTS.inc()
    return JSONResponse(status_code=503, content={"detail": "database busy: no free connection"})


@app.get("/metrics")
def metrics():
    return Response(generate_latest(), media_type=CONTENT_TYPE_LATEST)


@app.on_event("startup")
def startup() -> None:
    pool.open(wait=False)
    # The schema is created on the primary only. A standby is started only after
    # its database is promoted, so this never runs against a read-only replica.
    with pool.connection(timeout=30) as conn:
        conn.execute(SCHEMA)


@app.on_event("shutdown")
def shutdown() -> None:
    pool.close()


class Payment(BaseModel):
    account_id: int
    amount: Decimal = Field(gt=0, max_digits=14, decimal_places=2)
    receipt: str = Field(min_length=1, max_length=200)


@app.get("/health")
def health():
    try:
        with pool.connection(timeout=2) as conn:
            conn.execute("SELECT 1")
    except Exception as exc:  # any database problem means unhealthy
        raise HTTPException(status_code=503, detail=f"database unavailable: {type(exc).__name__}")
    return {"status": "ok"}


@app.post("/accounts/seed")
def seed(n: int = 50):
    with pool.connection() as conn:
        have = conn.execute("SELECT count(*) FROM accounts").fetchone()[0]
        for _ in range(max(0, n - have)):
            conn.execute("INSERT INTO accounts DEFAULT VALUES")
        ids = [r[0] for r in conn.execute("SELECT id FROM accounts ORDER BY id LIMIT %s", (n,))]
    return {"account_ids": ids}


@app.get("/accounts/{account_id}")
def account(account_id: int):
    with pool.connection() as conn:
        row = conn.execute("SELECT id, balance FROM accounts WHERE id = %s", (account_id,)).fetchone()
    if row is None:
        raise HTTPException(status_code=404, detail="no such account")
    return {"id": row[0], "balance": str(row[1])}


@app.post("/payments", status_code=201)
def create_payment(p: Payment, response: Response, idempotency_key: str = Header(...)):
    with pool.connection() as conn:
        with conn.transaction():
            if IDEMPOTENCY:
                # Take the key first; a concurrent request with the same key waits here.
                existing = conn.execute(
                    "SELECT payment_id FROM idempotency_keys WHERE key = %s", (idempotency_key,)
                ).fetchone()
                if existing:
                    response.status_code = 200
                    return {"payment_id": existing[0], "status": "replayed"}
            found = conn.execute("SELECT 1 FROM accounts WHERE id = %s", (p.account_id,)).fetchone()
            if found is None:
                raise HTTPException(status_code=404, detail="no such account")
            payment_id = conn.execute(
                "INSERT INTO payments (idempotency_key, receipt, account_id, amount) "
                "VALUES (%s, %s, %s, %s) RETURNING id",
                (idempotency_key, p.receipt, p.account_id, p.amount),
            ).fetchone()[0]
            if IDEMPOTENCY:
                # The primary key makes a racing duplicate fail here, which rolls back
                # the whole transaction (the client then retries and gets "replayed").
                conn.execute(
                    "INSERT INTO idempotency_keys (key, payment_id) VALUES (%s, %s)",
                    (idempotency_key, payment_id),
                )
            conn.execute(
                "UPDATE accounts SET balance = balance + %s WHERE id = %s", (p.amount, p.account_id)
            )
    return {"payment_id": payment_id, "status": "created"}

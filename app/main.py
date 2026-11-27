import os
import time

from fastapi import FastAPI, Request, Response
from fastapi.responses import JSONResponse
from prometheus_client import CONTENT_TYPE_LATEST, Counter, Histogram, generate_latest

# Config comes from the environment (12-factor): Docker/Helm set it, the code never changes.
APP_VERSION = os.getenv("APP_VERSION", "0.1.0")

app = FastAPI(title="aws-k8s demo app", version=APP_VERSION)

# Counter: only goes up; queried with rate(). One series per (method, path, status).
REQUESTS = Counter(
    "http_requests_total", "Total HTTP requests", ["method", "path", "status"]
)
# Histogram: counts durations into buckets; queried with histogram_quantile() for p95.
LATENCY = Histogram(
    "http_request_duration_seconds", "HTTP request duration in seconds", ["method", "path"]
)


# Measures every request in one place, so endpoints stay free of metrics code.
@app.middleware("http")
async def metrics_middleware(request: Request, call_next):
    start = time.perf_counter()
    response = await call_next(request)
    route = request.scope.get("route")
    path = route.path if route else "unmatched"
    LATENCY.labels(request.method, path).observe(time.perf_counter() - start)
    REQUESTS.labels(request.method, path, str(response.status_code)).inc()
    return response


# The real endpoint; returning the version lets me see upgrades/rollbacks from outside.
@app.get("/")
async def root():
    return {"message": "Hello from EKS", "version": APP_VERSION}


# Called by Kubernetes probes: must stay cheap and only fail if the process is broken.
@app.get("/healthz")
async def healthz():
    return {"status": "ok"}


# Scraped by Prometheus: my request metrics plus the default process/Python ones.
# A plain route rather than app.mount(), which answers /metrics with a 307 redirect to /metrics/.
@app.get("/metrics")
def metrics():
    return Response(generate_latest(), media_type=CONTENT_TYPE_LATEST)


# Demo-only "chaos" endpoint: always fails, to trigger the AppHighErrorRate alert on purpose.
@app.get("/error")
async def error():
    return JSONResponse({"error": "simulated failure"}, status_code=500)

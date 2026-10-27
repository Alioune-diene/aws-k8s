import os

from fastapi import FastAPI, Response
from prometheus_client import CONTENT_TYPE_LATEST, generate_latest

# Config comes from the environment (12-factor): Docker/Helm set it, the code never changes.
APP_VERSION = os.getenv("APP_VERSION", "0.1.0")

app = FastAPI(title="aws-k8s demo app", version=APP_VERSION)


# The real endpoint; returning the version lets me see upgrades/rollbacks from outside.
@app.get("/")
async def root():
    return {"message": "Hello from EKS", "version": APP_VERSION}


# Called by Kubernetes probes: must stay cheap and only fail if the process is broken.
@app.get("/healthz")
async def healthz():
    return {"status": "ok"}


# Scraped by Prometheus (Phase 5): default process/Python metrics for now.
# A plain route rather than app.mount(), which answers /metrics with a 307 redirect to /metrics/.
@app.get("/metrics")
def metrics():
    return Response(generate_latest(), media_type=CONTENT_TYPE_LATEST)

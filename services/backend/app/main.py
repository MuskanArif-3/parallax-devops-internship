import os
import random
import socket
import time

from fastapi import FastAPI, HTTPException

app = FastAPI(title="backend")

start_time = time.time()


@app.get("/health")
def health():
    return {"status": "ok"}


@app.get("/info")
def info():
    # FAIL_RATE (0 to 1) simulates a bad release for the rollback test
    if random.random() < float(os.getenv("FAIL_RATE", "0")):
        raise HTTPException(status_code=500, detail="simulated failure")
    return {
        "service": "backend",
        "version": "1.0.0",
        "hostname": socket.gethostname(),
        "uptime_seconds": round(time.time() - start_time),
    }


@app.get("/api/items")
def items():
    return {"items": ["apple", "banana", "mango"]}

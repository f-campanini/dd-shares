import logging
import os
import random
import time

from ddtrace import tracer
from flask import Flask, jsonify

logging.basicConfig(
    level=logging.INFO,
    format="%(asctime)s %(levelname)s [dd.trace_id=%(dd.trace_id)s dd.span_id=%(dd.span_id)s] %(message)s",
)
log = logging.getLogger("apm-demo-app")

ERROR_RATE = float(os.getenv("ERROR_RATE", "0.1"))
app = Flask(__name__)


@app.route("/")
def index():
    return jsonify(status="ok")


@app.route("/api/orders")
def orders():
    with tracer.trace("orders.lookup", resource="SELECT orders") as span:
        time.sleep(random.uniform(0.01, 0.08))
        count = random.randint(1, 20)
        span.set_tag("orders.count", count)
    if random.random() < ERROR_RATE:
        log.error("Failed to process orders")
        raise RuntimeError("Simulated order processing failure")
    log.info("Returned %d orders", count)
    return jsonify(orders=count)


@app.route("/api/slow")
def slow():
    time.sleep(random.uniform(0.3, 1.2))
    return jsonify(status="slow but ok")

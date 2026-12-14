import os, sys, json, time, uuid, logging, threading, hmac, functools
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
from concurrent.futures import ThreadPoolExecutor
import requests
from flask import Flask, request, jsonify
from waitress import serve
from common.db import conn, init_database

logging.basicConfig(level=logging.INFO, format="%(asctime)s shop %(message)s")
log = logging.getLogger("shop")

#основні налаштування
DB = "shop"
WH = os.environ["WAREHOUSE_URL"]
BANK = os.environ["BANK_URL"]
MODE = os.getenv("MODE", "2pc")
BUCKET = os.getenv("S3_BUCKET")
TIMEOUT = float(os.getenv("HTTP_TIMEOUT", "3"))
PRICES = {"p1": 1000}
#токен для адміністративних/службових маршрутів (/admin/reset, /state); без нього вони вимкнені (fail-closed)
ADMIN_TOKEN = os.getenv("ADMIN_TOKEN", "")

DDL = [
    "CREATE TABLE IF NOT EXISTS orders (order_id VARCHAR(64) PRIMARY KEY, user_id VARCHAR(32), product VARCHAR(32), "
    "qty INT, status VARCHAR(16), receipt_written TINYINT NOT NULL DEFAULT 0, "
    "created TIMESTAMP DEFAULT CURRENT_TIMESTAMP)",

    "CREATE TABLE IF NOT EXISTS tx_log (tx_id VARCHAR(64) PRIMARY KEY, state VARCHAR(16) NOT NULL, "
    "wh_ack TINYINT DEFAULT 0, bank_ack TINYINT DEFAULT 0, created TIMESTAMP DEFAULT CURRENT_TIMESTAMP)",
]
app = Flask(__name__)
_s3 = None

#допоміжна функція
def run(sql, args=(), fetch=False):
    c = conn(DB)
    try:
        with c.cursor() as cur:
            cur.execute(sql, args)
            res = cur.fetchall() if fetch else cur.rowcount
        c.commit()
        return res
    finally:
        c.close()

#замовлення зі статусом
def create_order_record(oid, user, product, qty, with_tx=False):
    """Створює замовлення і, для 2PC, STARTED у tx_log однією транзакцією БД."""
    c = conn(DB)
    try:
        with c.cursor() as cur:
            cur.execute(
                "INSERT INTO orders(order_id,user_id,product,qty,status) VALUES(%s,%s,%s,%s,'PENDING')",
                (oid, user, product, qty),
            )
            if with_tx:
                cur.execute("INSERT INTO tx_log(tx_id,state) VALUES(%s,'STARTED')", (oid,))
        c.commit()
    except Exception:
        c.rollback()
        raise
    finally:
        c.close()

def ensure_schema_compatibility():
    """Міграція для БД, створених попередньою версією скрипту."""
    try:
        run("ALTER TABLE orders ADD COLUMN receipt_written TINYINT NOT NULL DEFAULT 0")
        log.info("Added orders.receipt_written")
    except Exception as e:
        # MySQL 1060 = Duplicate column name; усі інші помилки мають бути помітні.
        if not getattr(e, "args", None) or e.args[0] != 1060:
            raise

#захист адмінських маршрутів
def admin_required(f):
    """Захист адміністративних маршрутів заголовком X-Admin-Token (порівняння за сталий час)."""
    @functools.wraps(f)
    def wrapper(*args, **kwargs):
        if not ADMIN_TOKEN:
            return jsonify(error="admin_disabled"), 503
        supplied = request.headers.get("X-Admin-Token", "")
        if not hmac.compare_digest(supplied.encode(), ADMIN_TOKEN.encode()):
            return jsonify(error="unauthorized"), 401
        return f(*args, **kwargs)
    return wrapper

#універсальна функція для надсилання POST-запитів до інших сервісів
def post(url, body=None):
    r = requests.post(url, json=body, timeout=TIMEOUT)
    r.raise_for_status()
    return r.json()


def s3():
    global _s3
    if _s3 is None:
        import boto3
        _s3 = boto3.client("s3", region_name="us-east-1")
    return _s3


def write_receipt(o):
    if not BUCKET:
        log.info("S3_BUCKET not set, receipt skipped"); return
    body = dict(order_id=o["order_id"], user=o["user_id"], product=o["product"], qty=o["qty"],
                amount=PRICES[o["product"]] * o["qty"], status="CONFIRMED", time=time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()))
    s3().put_object(Bucket=BUCKET, Key=f"receipts/{o['order_id']}.json", Body=json.dumps(body).encode(),
                    ContentType="application/json")


#рівень 1
def order_simple(oid, user, product, qty):
    amount = PRICES[product] * qty
    try:
        r = post(f"{WH}/reserve", {"product": product, "qty": qty})
    except requests.RequestException:
        run("UPDATE orders SET status='FAILED' WHERE order_id=%s", (oid,))
        return jsonify(error="service_unavailable"), 503
    if not r["ok"]:
        run("UPDATE orders SET status='FAILED' WHERE order_id=%s", (oid,))
        return jsonify(error="out_of_stock"), 409
    try:
        b = post(f"{BANK}/debit", {"user": user, "amount": amount})
    except requests.RequestException:
        _release(product, qty)
        run("UPDATE orders SET status='FAILED' WHERE order_id=%s", (oid,))
        return jsonify(error="service_unavailable"), 503
    if not b["ok"]:
        _release(product, qty)
        run("UPDATE orders SET status='FAILED' WHERE order_id=%s", (oid,))
        return jsonify(error="insufficient_funds"), 402
    finalize_order(oid, "COMMIT")
    return jsonify(order_id=oid, status="CONFIRMED"), 201

#повертає на склад
def _release(product, qty):
    try:
        post(f"{WH}/release", {"product": product, "qty": qty})
    except requests.RequestException:
        log.error("release failed (потрібне ручне втручання - слабке місце рівня 1)")


#рівень 2: 2PC
def send_prepare(base, tx_id, payload):
    try:
        return post(f"{base}/tx/{tx_id}/prepare", payload)
    except Exception as e:
        log.info("prepare to %s failed: %s", base, e)
        return {"vote": "ERROR", "reason": str(e)}

#завершення покупки
def finalize_order(oid, decision):
    """Фіксує результат замовлення незалежно від доступності S3.

    Рішення COMMIT уже незворотне: збій S3 не повинен перетворювати успішну
    покупку на HTTP-помилку. Чек має окремий прапорець і повторюється finisher-ом.
    """
    if decision != "COMMIT":
        run("UPDATE orders SET status='FAILED' WHERE order_id=%s AND status='PENDING'", (oid,))
        return

    run("UPDATE orders SET status='CONFIRMED' WHERE order_id=%s AND status='PENDING'", (oid,))
    if not BUCKET:
        log.warning("S3_BUCKET is not set; receipt for order %s was not written", oid)
        return

    rows = run("SELECT * FROM orders WHERE order_id=%s", (oid,), True)
    if not rows:
        log.error("Cannot write receipt: order %s does not exist", oid)
        return
    try:
        write_receipt(rows[0])
        run("UPDATE orders SET receipt_written=1 WHERE order_id=%s", (oid,))
    except Exception:
        # Не відкочуємо COMMIT; finisher повторить запис чека.
        log.exception("Receipt upload failed for order %s; will retry", oid)


def deliver(tx_id, decision, wh_ack=0, bank_ack=0):
    """Фаза 2: надіслати рішення тим учасникам, які ще не підтвердили. Невдачі повторює finisher."""
    verb = "commit" if decision == "COMMIT" else "abort"
    want = "COMMITTED" if decision == "COMMIT" else "ABORTED"
    for name, base, acked, col in (("warehouse", WH, wh_ack, "wh_ack"), ("bank", BANK, bank_ack, "bank_ack")):
        if acked:
            continue
        try:
            r = post(f"{base}/tx/{tx_id}/{verb}")
            if r.get("state") == want:
                run(f"UPDATE tx_log SET {col}=1 WHERE tx_id=%s", (tx_id,))
                log.info("tx %s: %s acknowledged %s", tx_id, name, decision)
        except Exception as e:
            log.info("tx %s: %s unreachable for %s (%s), will retry", tx_id, name, decision, e)

#реалізація 2pc
def order_2pc(oid, user, product, qty):
    amount = PRICES[product] * qty
    log.info("tx %s STARTED", oid)
    with ThreadPoolExecutor(2) as ex:     
        #2 запити                                          #ФАЗА 1
        fw = ex.submit(send_prepare, WH, oid, {"product": product, "qty": qty})
        fb = ex.submit(send_prepare, BANK, oid, {"user": user, "amount": amount})
        vw, vb = fw.result(), fb.result()
    log.info("tx %s votes: warehouse=%s bank=%s", oid, vw, vb)

    time.sleep(int(os.getenv("DECISION_DELAY", "0")))                               #вікно для імітації збою

    decision = "COMMIT" if vw.get("vote") == "YES" and vb.get("vote") == "YES" else "ABORT"
    run("UPDATE tx_log SET state=%s WHERE tx_id=%s AND state='STARTED'", (decision, oid))  #РІШЕННЯ ЗАПИСАНО
    log.info("tx %s DECISION %s", oid, decision)
    #оновлення стану
    finalize_order(oid, decision)
    deliver(oid, decision)                                                          # ФАЗА 2 (перша спроба)

    if decision == "COMMIT":
        return jsonify(order_id=oid, status="CONFIRMED"), 201
    if vw.get("vote") == "NO":
        return jsonify(error="out_of_stock"), 409
    if vb.get("vote") == "NO":
        return jsonify(error="insufficient_funds"), 402
    return jsonify(error="service_unavailable"), 503

#після запуску Shop у режимі 2PC
def recover():
    """Після перезапуску: транзакції без рішення (STARTED) -> ABORT. COMMIT-и дотисне finisher."""
    n = run("UPDATE tx_log SET state='ABORT' WHERE state='STARTED'")
    log.info("RECOVERY: %d transactions without decision -> ABORT", n)

#фоновий потік
def finisher():
    receipt_condition = " OR (t.state='COMMIT' AND o.receipt_written=0)" if BUCKET else ""
    sql = ("SELECT t.tx_id,t.state,t.wh_ack,t.bank_ack FROM tx_log t JOIN orders o ON o.order_id=t.tx_id "
           "WHERE t.state IN ('COMMIT','ABORT') AND "
           "(t.wh_ack=0 OR t.bank_ack=0 OR o.status='PENDING'" + receipt_condition + ")")
    while True:
        time.sleep(5)
        try:
            for t in run(sql, fetch=True):
                finalize_order(t["tx_id"], t["state"])
                deliver(t["tx_id"], t["state"], t["wh_ack"], t["bank_ack"])
        except Exception:
            log.exception("finisher error")


#API
@app.post("/orders")
def create_order():
    d = request.get_json(silent=True) or {}
    user, product, qty = d.get("user"), d.get("product"), d.get("qty")
    if not user or product not in PRICES or not isinstance(qty, int) or qty < 1:
        return jsonify(error="bad_request"), 400
    oid = str(uuid.uuid4())
    create_order_record(oid, user, product, qty, with_tx=(MODE == "2pc"))
    if MODE == "2pc":
        log.info("tx %s STARTED", oid)
        return order_2pc(oid, user, product, qty)
    return order_simple(oid, user, product, qty)


@app.get("/orders/<oid>")
def get_order(oid):
    rows = run("SELECT * FROM orders WHERE order_id=%s", (oid,), True)
    if not rows:
        return jsonify(error="not_found"), 404
    o = rows[0]
    return jsonify(order_id=oid, user=o["user_id"], product=o["product"], qty=o["qty"], status=o["status"])


@app.get("/state")
@admin_required
def state():
    try:
        w = requests.get(f"{WH}/state", timeout=TIMEOUT).json()
        b = requests.get(f"{BANK}/state", timeout=TIMEOUT).json()
    except requests.RequestException:
        return jsonify(error="service_unavailable"), 503
    orders = {"CONFIRMED": 0, "FAILED": 0, "PENDING": 0}
    for r in run("SELECT status, COUNT(*) AS n FROM orders GROUP BY status", fetch=True):
        orders[r["status"]] = r["n"]
    #mode/naive потрібні, щоб loadtest міг попередити про неправильну конфігурацію стенду
    return jsonify(stock=w["stock"], balances=b["balances"], orders=orders,
                   prepared_tx={"warehouse": w["prepared"], "bank": b["prepared"]},
                   mode=MODE, naive=w.get("naive", False))


@app.post("/admin/reset")
@admin_required
def reset():
    try:
        post(f"{WH}/reset"); post(f"{BANK}/reset")
    except requests.RequestException:
        return jsonify(error="service_unavailable"), 503
    run("DELETE FROM tx_log"); run("DELETE FROM orders")
    if BUCKET:
        try:
            for page in s3().get_paginator("list_objects_v2").paginate(Bucket=BUCKET, Prefix="receipts/"):
                objs = [{"Key": o["Key"]} for o in page.get("Contents", [])]
                if objs:
                    s3().delete_objects(Bucket=BUCKET, Delete={"Objects": objs})
        except Exception as e:
            log.info("receipt cleanup skipped: %s", e)
    return jsonify(status="ok")


init_database(DB, DDL)
ensure_schema_compatibility()
if MODE == "2pc":
    recover()
    threading.Thread(target=finisher, daemon=True).start()
if not ADMIN_TOKEN:
    log.warning("ADMIN_TOKEN is not set: /admin/reset and /state are disabled")
log.info("shop started, MODE=%s", MODE)
serve(app, host="0.0.0.0", port=int(os.getenv("PORT", "8080")), threads=64)

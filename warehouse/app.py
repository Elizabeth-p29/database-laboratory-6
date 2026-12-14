import os, sys, time
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
from flask import Flask, request, jsonify
from waitress import serve
from common.db import conn, init_database
from common import participant

DB = "warehouse"
NAIVE = os.getenv("NAIVE", "0") == "1"   #НАЇВНИЙ режим для сценарію 1.2 (SELECT, пауза, UPDATE)
SEED = "INSERT IGNORE INTO stock VALUES ('p1', 10)"
DDL = ["CREATE TABLE IF NOT EXISTS stock (product VARCHAR(32) PRIMARY KEY, qty INT NOT NULL, CHECK (qty >= 0))",
       participant.TX_DDL, SEED]

app = Flask(__name__)

#резервація товару
def take(cur, p):
    cur.execute("UPDATE stock SET qty=qty-%s WHERE product=%s AND qty>=%s", (p["qty"], p["product"], p["qty"]))
    return cur.rowcount == 1, "out_of_stock"

#повернення товару
def give(cur, p):
    cur.execute("UPDATE stock SET qty=qty+%s WHERE product=%s", (p["qty"], p["product"]))


participant.register(app, DB, take, give)


#рівень 1
@app.post("/reserve")
def reserve():
    d = request.get_json(); p, q = d["product"], int(d["qty"])
    c = conn(DB)
    try:
        with c.cursor() as cur:
            if NAIVE:  #check-then-act: між SELECT і UPDATE встигають інші покупці
                cur.execute("SELECT qty FROM stock WHERE product=%s", (p,))
                row = cur.fetchone()
                if not row or row["qty"] < q:
                    c.rollback(); return jsonify(ok=False, reason="out_of_stock")
                time.sleep(0.2)
                cur.execute("UPDATE stock SET qty=%s WHERE product=%s", (row["qty"] - q, p))
                ok = True
            else:
                ok, _ = take(cur, {"product": p, "qty": q})
        c.commit()
        return jsonify(ok=ok, reason=None if ok else "out_of_stock")
    finally:
        c.close()

#повернення товару
@app.post("/release")
def release():
    d = request.get_json()
    c = conn(DB)
    try:
        with c.cursor() as cur:
            give(cur, {"product": d["product"], "qty": int(d["qty"])})
        c.commit()
        return jsonify(ok=True)
    finally:
        c.close()


@app.get("/state")
def state():
    c = conn(DB)
    try:
        with c.cursor() as cur:
            cur.execute("SELECT product, qty FROM stock")
            stock = {r["product"]: r["qty"] for r in cur.fetchall()}
        c.commit()
    finally:
        c.close()
    return jsonify(stock=stock, prepared=participant.count_prepared(DB), naive=NAIVE)


@app.post("/reset")
def reset():
    c = conn(DB)
    try:
        with c.cursor() as cur:
            cur.execute("DELETE FROM tx"); cur.execute("DELETE FROM stock"); cur.execute(SEED)
        c.commit()
    finally:
        c.close()
    return jsonify(status="ok")


if __name__ == "__main__":
    init_database(DB, DDL)
    serve(app, host="0.0.0.0", port=int(os.getenv("PORT", "8081")), threads=64)

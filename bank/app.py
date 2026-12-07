import os, sys
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
from flask import Flask, request, jsonify
from waitress import serve
from common.db import conn, init_database
from common import participant

DB = "bank"
SEED = "INSERT IGNORE INTO balances VALUES " + ",".join(f"('u{i}',1500)" for i in range(1, 21))
DDL = ["CREATE TABLE IF NOT EXISTS balances (user_id VARCHAR(32) PRIMARY KEY, balance INT NOT NULL, CHECK (balance >= 0))",
       participant.TX_DDL, SEED]

app = Flask(__name__)


def take(cur, p):  #АТОМАРНО: баланс перевіряється і зменшується одним UPDATE (рядок блокується до COMMIT)
    cur.execute("UPDATE balances SET balance=balance-%s WHERE user_id=%s AND balance>=%s",
                (p["amount"], p["user"], p["amount"]))
    return cur.rowcount == 1, "insufficient_funds"


def give(cur, p):
    cur.execute("UPDATE balances SET balance=balance+%s WHERE user_id=%s", (p["amount"], p["user"]))


participant.register(app, DB, take, give)


#Рівень 1
@app.post("/debit")
def debit():
    d = request.get_json()
    c = conn(DB)
    try:
        with c.cursor() as cur:
            ok, _ = take(cur, {"user": d["user"], "amount": int(d["amount"])})
        c.commit()
        return jsonify(ok=ok, reason=None if ok else "insufficient_funds")
    finally:
        c.close()


@app.get("/state")
def state():
    c = conn(DB)
    try:
        with c.cursor() as cur:
            cur.execute("SELECT user_id, balance FROM balances")
            b = {r["user_id"]: r["balance"] for r in cur.fetchall()}
        c.commit()
    finally:
        c.close()
    return jsonify(balances=b, prepared=participant.count_prepared(DB))


@app.post("/reset")
def reset():
    c = conn(DB)
    try:
        with c.cursor() as cur:
            cur.execute("DELETE FROM tx"); cur.execute("DELETE FROM balances"); cur.execute(SEED)
        c.commit()
    finally:
        c.close()
    return jsonify(status="ok")


if __name__ == "__main__":
    init_database(DB, DDL)
    serve(app, host="0.0.0.0", port=int(os.getenv("PORT", "8082")), threads=64)

"""Учасник 2PC (спільний для Складу і Банку).
Стан PREPARED + утриманий ресурс лежать у БД (запис-резерв), а не в пам'яті процесу.
take(cur, payload) -> (ok, reason): атомарно утримує ресурс; give(cur, payload): повертає його."""
import json
import pymysql
from flask import request, jsonify
from common.db import conn

TX_DDL = ("CREATE TABLE IF NOT EXISTS tx (tx_id VARCHAR(64) PRIMARY KEY, state VARCHAR(16) NOT NULL, "
          "payload TEXT, reason VARCHAR(32), updated TIMESTAMP DEFAULT CURRENT_TIMESTAMP "
          "ON UPDATE CURRENT_TIMESTAMP)")


def _vote(yes, reason=None):
    return jsonify(vote="YES") if yes else jsonify(vote="NO", reason=reason or "aborted")


def register(app, db, take, give):
    @app.post("/tx/<tx_id>/prepare")
    def prepare(tx_id):
        payload = request.get_json()
        for _ in range(5):
            c = conn(db)
            try:
                with c.cursor() as cur:
                    try:
                        # Спершу вставляємо рядок транзакції: дублікат tx_id => повторний prepare (ідемпотентність)
                        cur.execute("INSERT INTO tx(tx_id,state,payload) VALUES(%s,'PREPARED',%s)",
                                    (tx_id, json.dumps(payload)))
                    except pymysql.err.IntegrityError:
                        c.rollback()
                        cur.execute("SELECT state,reason FROM tx WHERE tx_id=%s", (tx_id,))
                        row = cur.fetchone()
                        c.commit()
                        return _vote(row["state"] in ("PREPARED", "COMMITTED"), row["reason"])
                    # Атомарне утримання ресурсу в тій самій транзакції БД
                    ok, reason = take(cur, payload)
                    if not ok:
                        cur.execute("UPDATE tx SET state='ABORTED', reason=%s WHERE tx_id=%s", (reason, tx_id))
                c.commit()
                return _vote(ok, reason)
            except pymysql.err.OperationalError:  # deadlock / lock wait -> повторити
                c.rollback()
            finally:
                c.close()
        return jsonify(error="busy"), 500

    @app.post("/tx/<tx_id>/commit")
    def commit(tx_id):
        c = conn(db)
        try:
            with c.cursor() as cur:
                cur.execute("UPDATE tx SET state='COMMITTED' WHERE tx_id=%s AND state='PREPARED'", (tx_id,))
                cur.execute("SELECT state FROM tx WHERE tx_id=%s", (tx_id,))
                row = cur.fetchone()
            c.commit()
            if not row:
                return jsonify(error="unknown_tx"), 404
            return jsonify(state=row["state"])
        finally:
            c.close()

    @app.post("/tx/<tx_id>/abort")
    def abort(tx_id):
        c = conn(db)
        try:
            with c.cursor() as cur:
                # Невідома транзакція теж позначається ABORTED: запізнілий prepare отримає NO
                cur.execute("INSERT IGNORE INTO tx(tx_id,state,reason) VALUES(%s,'ABORTED','aborted_early')", (tx_id,))
                cur.execute("UPDATE tx SET state='ABORTED' WHERE tx_id=%s AND state='PREPARED'", (tx_id,))
                if cur.rowcount == 1:  # лише перший abort повертає ресурс; повторний нічого не змінює
                    cur.execute("SELECT payload FROM tx WHERE tx_id=%s", (tx_id,))
                    give(cur, json.loads(cur.fetchone()["payload"]))
                cur.execute("SELECT state FROM tx WHERE tx_id=%s", (tx_id,))
                st = cur.fetchone()["state"]
            c.commit()
            return jsonify(state=st)
        finally:
            c.close()

    @app.get("/tx/<tx_id>")
    def tx_state(tx_id):
        c = conn(db)
        try:
            with c.cursor() as cur:
                cur.execute("SELECT state FROM tx WHERE tx_id=%s", (tx_id,))
                row = cur.fetchone()
            c.commit()
            return (jsonify(state=row["state"]) if row else (jsonify(error="unknown_tx"), 404))
        finally:
            c.close()


def count_prepared(db):
    c = conn(db)
    try:
        with c.cursor() as cur:
            cur.execute("SELECT COUNT(*) AS n FROM tx WHERE state='PREPARED'")
            n = cur.fetchone()["n"]
        c.commit()
        return n
    finally:
        c.close()

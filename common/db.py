"""Спільний хелпер підключення до MySQL (RDS). Секрети - тільки зі змінних середовища."""
import os, time
import pymysql
from pymysql.cursors import DictCursor


def _params(db):
    return dict(host=os.environ["DB_HOST"], port=int(os.getenv("DB_PORT", "3306")),
                user=os.environ["DB_USER"], password=os.environ["DB_PASSWORD"],
                database=db, cursorclass=DictCursor, autocommit=False, connect_timeout=5)


def conn(db):
    return pymysql.connect(**_params(db))


def init_database(name, statements, retries=40):
    """CREATE DATABASE + CREATE TABLE IF NOT EXISTS + початкові дані. Повторює спроби, поки RDS не підніметься."""
    last = None
    for _ in range(retries):
        try:
            c = pymysql.connect(**_params(None))
            with c.cursor() as cur:
                cur.execute(f"CREATE DATABASE IF NOT EXISTS `{name}`")
            c.commit(); c.close()
            c = conn(name)
            with c.cursor() as cur:
                for s in statements:
                    cur.execute(s)
            c.commit(); c.close()
            return
        except Exception as e:
            last = e
            print(f"DB not ready ({e}), retry in 5s", flush=True)
            time.sleep(5)
    raise last

"""Спільний хелпер підключення до MySQL (RDS). Секрети беруться зі змінних середовища."""
import os
import time

import pymysql
from pymysql.cursors import DictCursor

#параметри змінних середовища для п
def _params(db):
    return dict(
        host=os.environ["DB_HOST"],
        port=int(os.getenv("DB_PORT", "3306")),
        user=os.environ["DB_USER"],
        password=os.environ["DB_PASSWORD"],
        database=db,
        cursorclass=DictCursor,
        autocommit=False,
        connect_timeout=5,
    )


def conn(db):
    return pymysql.connect(**_params(db))


def init_database(name, statements, retries=120):
    """Створює таблиці та початкові дані в заздалегідь створеній базі.

    Самі бази створює scripts/create_db_users.py під майстер-користувачем RDS.
    Сервісний користувач має доступ лише до своєї бази й не створює бази глобально.
    Повторює підключення, поки RDS і користувачі не будуть готові (до 10 хвилин).
    """
    last = None
    for _ in range(retries):
        connection = None
        try:
            #підключається одразу до конкретної бази: вона вже створена bootstrap-скриптом.
            connection = conn(name)
            with connection.cursor() as cursor:
                for statement in statements:
                    cursor.execute(statement)
            connection.commit()
            return
        except Exception as exc:
            if connection is not None:
                connection.rollback()
            last = exc
            print(f"DB not ready ({exc}), retry in 5s", flush=True)
            time.sleep(5)
        finally:
            if connection is not None:
                connection.close()

    raise last

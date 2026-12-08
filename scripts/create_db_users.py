#!/usr/bin/env python3
"""Одноразове створення баз даних і окремих користувачів MySQL.

Запускається на інстансі Магазину під обліковим записом admin (майстер-користувач RDS).
Спочатку створює бази shop, warehouse, bank, потім налаштовує обмежені облікові записи:
  shop      -> доступ лише до shop
  warehouse -> доступ лише до warehouse
  bank      -> доступ лише до bank
  backup    -> читання всіх трьох баз

Скрипт ідемпотентний: повторний запуск оновлює паролі та права.
Змінні середовища: DB_HOST, DB_ADMIN_USER, DB_ADMIN_PASSWORD,
                   DB_PASSWORD_SHOP, DB_PASSWORD_WAREHOUSE, DB_PASSWORD_BANK,
                   DB_PASSWORD_BACKUP
"""
import os
import sys
import time

import pymysql

SERVICE_PRIVS = "SELECT, INSERT, UPDATE, DELETE, CREATE, ALTER, INDEX"
BACKUP_PRIVS = "SELECT, SHOW VIEW, TRIGGER, LOCK TABLES, EVENT"
DBS = ("shop", "warehouse", "bank")

ACCOUNTS = [
    ("shop", "DB_PASSWORD_SHOP", SERVICE_PRIVS, ("shop",)),
    ("warehouse", "DB_PASSWORD_WAREHOUSE", SERVICE_PRIVS, ("warehouse",)),
    ("bank", "DB_PASSWORD_BANK", SERVICE_PRIVS, ("bank",)),
    ("backup", "DB_PASSWORD_BACKUP", BACKUP_PRIVS, DBS),
]


def connect(retries=120):
    """Підключається до RDS з повторними спробами (до 10 хвилин)."""
    last = None
    for _ in range(retries):
        try:
            return pymysql.connect(
                host=os.environ["DB_HOST"],
                user=os.environ["DB_ADMIN_USER"],
                password=os.environ["DB_ADMIN_PASSWORD"],
                connect_timeout=5,
                autocommit=True,
            )
        except Exception as exc:
            last = exc
            print(f"DB not ready ({exc}), retry in 5s", flush=True)
            time.sleep(5)
    raise last


def main():
    for _, env_name, _, _ in ACCOUNTS:
        if not os.getenv(env_name):
            sys.exit(f"missing env {env_name}")

    connection = connect()
    try:
        with connection.cursor() as cursor:
            # Бази створює майстер-користувач RDS ДО видачі обмежених прав.
            # Сервісні користувачі не мають глобального CREATE DATABASE.
            for database in DBS:
                cursor.execute(
                    f"CREATE DATABASE IF NOT EXISTS `{database}` "
                    "CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci"
                )

            for user, env_name, privileges, databases in ACCOUNTS:
                password = os.environ[env_name]
                # %% перетворюється PyMySQL на буквальний % під час параметризації.
                cursor.execute(
                    f"CREATE USER IF NOT EXISTS '{user}'@'%%' IDENTIFIED BY %s",
                    (password,),
                )
                cursor.execute(
                    f"ALTER USER '{user}'@'%%' IDENTIFIED BY %s",
                    (password,),
                )
                cursor.execute(
                    f"REVOKE ALL PRIVILEGES, GRANT OPTION FROM '{user}'@'%'"
                )
                for database in databases:
                    cursor.execute(
                        f"GRANT {privileges} ON `{database}`.* TO '{user}'@'%'"
                    )
                print(
                    f"user {user}: {privileges} ON {', '.join(databases)}",
                    flush=True,
                )
    finally:
        connection.close()


if __name__ == "__main__":
    main()

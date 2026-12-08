#!/usr/bin/env python3
"""Навантаження + перевірки з розділу 8.
  python3 loadtest.py URL reset | sale | double | buy u1 u2 ... | check | state

/admin/reset і /state захищені токеном: export ADMIN_TOKEN=$(terraform output -raw admin_token)"""
import os, sys, json, time, urllib.request, urllib.error
from concurrent.futures import ThreadPoolExecutor


def call(method, url, body=None):
    data = json.dumps(body).encode() if body is not None else None
    headers = {"Content-Type": "application/json"}
    if os.getenv("ADMIN_TOKEN"):
        headers["X-Admin-Token"] = os.environ["ADMIN_TOKEN"]
    req = urllib.request.Request(url, data=data, method=method, headers=headers)
    t = time.time()
    try:
        with urllib.request.urlopen(req, timeout=120) as r:
            code, txt = r.status, r.read()
    except urllib.error.HTTPError as e:
        code, txt = e.code, e.read()
    except Exception as e:
        return 0, {"error": str(e)}, time.time() - t
    return code, json.loads(txt or b"{}"), time.time() - t


def buy_many(base, users):
    with ThreadPoolExecutor(len(users)) as ex:   # усі запити стартують одночасно
        return list(ex.map(lambda u: call("POST", f"{base}/orders", {"user": u, "product": "p1", "qty": 1}), users))


def summary(results):
    codes = {}
    for c, _, _ in results:
        codes[c] = codes.get(c, 0) + 1
    avg = sum(t for _, _, t in results) / len(results)
    print(f"HTTP codes: {dict(sorted(codes.items()))}   avg latency: {avg:.3f}s")


def get_state(base):
    """GET /state; зрозуміла помилка, якщо токен не заданий/невірний."""
    code, s, _ = call("GET", f"{base}/state")
    if code in (401, 503) and s.get("error") in ("unauthorized", "admin_disabled"):
        sys.exit(f"ERROR: /state відхилено ({s['error']}). Задайте ADMIN_TOKEN: "
                 "export ADMIN_TOKEN=$(terraform output -raw admin_token)")
    if code != 200:
        sys.exit(f"ERROR: /state повернув HTTP {code}: {s}")
    return s


def preflight(base):
    """Показує, у якому режимі працює стенд, і попереджає, якщо тест не продемонструє те, що очікується."""
    s = get_state(base)
    mode, naive = s.get("mode"), s.get("naive")
    print(f"Config: shop MODE={mode}, warehouse NAIVE={naive}")
    if naive and mode != "simple":
        print("WARNING: NAIVE=1 на Складі, але Магазин у режимі 2pc: він викликає /tx/.../prepare, а не /reserve, "
              "тож наївний алгоритм НЕ використовується і гонки не буде.\n"
              "         Для рівня 1 переведіть Магазин на MODE=simple (див. README, сценарій 1.2).")
    elif mode == "simple" and not naive:
        print("Note: рівень 1 з атомарним резервуванням (NAIVE вимкнено) - очікується PASS.")
    elif mode == "simple" and naive:
        print("Note: рівень 1 з наївним резервуванням - очікується FAIL (демонстрація гонки).")


def check(base, wait=30):
    for _ in range(wait):                      # дати час finisher-у довести транзакції до кінця
        s = get_state(base)
        if s.get("orders", {}).get("PENDING") == 0 and sum(s.get("prepared_tx", {}).values()) == 0:
            break
        time.sleep(1)
    print(json.dumps(s, ensure_ascii=False))
    confirmed = s["orders"]["CONFIRMED"]
    spent = sum(1500 - b for b in s["balances"].values())
    stock = s["stock"]["p1"]
    checks = {
        "stock >= 0 and sold + stock == 10": stock >= 0 and confirmed + stock == 10,
        "no negative balances": all(b >= 0 for b in s["balances"].values()),
        f"spent == confirmed*1000 ({spent} vs {confirmed * 1000})": spent == confirmed * 1000,
        "no PENDING orders": s["orders"]["PENDING"] == 0,
        "no PREPARED tx": sum(s["prepared_tx"].values()) == 0,
    }
    for k, v in checks.items():
        print(("PASS  " if v else "FAIL  ") + k)
    return all(checks.values())

base, cmd, args = sys.argv[1].rstrip("/"), sys.argv[2], sys.argv[3:]
if cmd == "reset":
    print(call("POST", f"{base}/admin/reset")[:2])
elif cmd == "state":
    print(json.dumps(get_state(base), ensure_ascii=False, indent=1))
elif cmd == "check":
    sys.exit(0 if check(base) else 1)
elif cmd == "buy":
    for r in buy_many(base, args):
        print(r[0], r[1])
elif cmd in ("sale", "double"):
    preflight(base)
    code, body, _ = call("POST", f"{base}/admin/reset")
    if code != 200:
        sys.exit(f"ERROR: /admin/reset повернув HTTP {code}: {body}")
    users = [f"u{i}" for i in range(1, 21)] if cmd == "sale" else ["u1", "u1"]
    res = buy_many(base, users)
    for r in res[:3 if cmd == "sale" else 2]:
        print(r[0], r[1])
    summary(res)
    sys.exit(0 if check(base) else 1)

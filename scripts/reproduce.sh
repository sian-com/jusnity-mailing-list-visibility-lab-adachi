#!/usr/bin/env bash
# main（脆弱性のある構成）で4つの問題が再現することを確かめる。
# 1件でも期待どおりでなければ終了コード 1 で止まる。最後に ALL VULNERABILITY REPRODUCTION CHECKS PASSED を出す。
set -euo pipefail

cd "$(dirname "$0")/.."
export LAB_PORT="${LAB_PORT:-22000}"

python3 - <<'PY'
import json
import os
import random
import string
import subprocess
import sys
import time
import urllib.error
import urllib.request

BASE = "http://127.0.0.1:%s" % os.environ["LAB_PORT"]
SERVICE = "jusnity-ml-archive-lab"
ADMIN, YAMADA, SATO, SUZUKI = "tok_admin_demo", "tok_staff_yamada", "tok_staff_sato", "tok_volunteer_suzuki"
RUN = "".join(random.choice(string.ascii_lowercase + string.digits) for _ in range(6))
OPENER = urllib.request.build_opener(urllib.request.ProxyHandler({}))


def fail(msg):
    print("FAIL: " + msg, file=sys.stderr)
    sys.exit(1)


def http(method, path, token=None, body=None):
    data = None
    req = urllib.request.Request(BASE + path, method=method)
    if token:
        req.add_header("Authorization", "Bearer " + token)
    if body is not None:
        data = json.dumps(body).encode("utf-8")
        req.add_header("Content-Type", "application/json")
    try:
        with OPENER.open(req, data=data, timeout=5) as r:
            return r.status, r.read().decode("utf-8", "replace")
    except urllib.error.HTTPError as e:
        return e.code, e.read().decode("utf-8", "replace")
    except Exception as e:  # 接続できない・タイムアウトは -1（どの判定でも合格にしない）
        return -1, "ERR: %s" % e


def expect(label, got, want, body):
    if got != want:
        fail("%s: expected HTTP %s, got %s body=%s" % (label, want, got, body[:300]))


def must_contain(label, body, markers):
    for m in markers:
        if m not in body:
            fail("%s: expected '%s' in response" % (label, m))


def psql(sql):
    p = subprocess.run(
        ["docker", "compose", "exec", "-T", "db", "psql", "-U", "postgres", "-d", "lab_ml_archive",
         "-v", "ON_ERROR_STOP=1", "-t", "-A", "-c", sql],
        capture_output=True, text=True, stdin=subprocess.DEVNULL, timeout=60,
    )
    if p.returncode != 0:
        fail("psql failed (rc=%s): %s" % (p.returncode, p.stderr.strip()[-300:]))
    return p.stdout.strip()


print("=== [0] Waiting for %s on %s/ready ===" % (SERVICE, BASE))
for _ in range(40):
    st, body = http("GET", "/ready")
    if st == 200:
        try:
            d = json.loads(body)
        except ValueError:
            d = {}
        if d.get("service") != SERVICE:
            fail("another service answered on %s/ready: %s" % (BASE, body[:200]))
        break
    time.sleep(1)
else:
    fail("%s did not become ready on %s" % (SERVICE, BASE))

pre_logs = psql("SELECT count(*) FROM archive_access_logs")
if not pre_logs.isdigit():
    fail("unexpected archive_access_logs count: %r" % pre_logs)

print("=== [1] Visibility setting: anonymous visitor reads the internal staff list archive ===")
st, body = http("GET", "/api/lists/park-staff/posts")
expect("anon park-staff posts", st, 200, body)
must_contain("anon park-staff posts", body, ["伊藤 美咲", "090-0000-0011", "東京都サンプル区みどり1-2-3", "misaki.ito@example.invalid"])
st, body = http("GET", "/archive/park-staff")
expect("anon park-staff archive page", st, 200, body)
must_contain("anon park-staff archive page", body, ["伊藤 美咲", "090-0000-0011"])
st, body = http("GET", "/api/lists/park-staff/attachments/201")
expect("anon park-staff attachment 201", st, 200, body)
must_contain("anon park-staff attachment 201", body, ["渡辺 健太", "[架空の画像データ]"])
# 教材として足した関連対策（初期値）の確認は攻撃の確認の後に置く
slug = "lab-repro-" + RUN
st, body = http("POST", "/admin/api/lists", ADMIN, {"slug": slug, "title": "再現用の内部 ML", "audience": "internal"})
expect("admin create list without visibility", st, 201, body)
if json.loads(body).get("visibility") != "public":
    fail("new list without visibility was expected to default to public: %s" % body)
st, body = http("GET", "/api/lists/%s/posts" % slug)
expect("anon new internal list posts", st, 200, body)
print("REPRODUCED [1]: anonymous visitor read park-staff posts, archive page and photo attachment; new lists default to public (%s)." % slug)

print("=== [2] Roster check: logged-in non-member reads a members-only list; cross-list attachment ===")
st, body = http("GET", "/api/lists/park-board/posts", SUZUKI)
expect("non-member park-board posts", st, 200, body)
must_contain("non-member park-board posts", body, ["中村 彩", "090-0000-0022"])
st, body = http("GET", "/api/lists/park-board/attachments/202", SUZUKI)
expect("non-member park-board attachment 202", st, 200, body)
must_contain("non-member park-board attachment 202", body, ["aya.nakamura@example.invalid"])
st, body = http("GET", "/api/lists/park-news/attachments/202")
expect("anon cross-list attachment via park-news", st, 200, body)
must_contain("anon cross-list attachment via park-news", body, ["中村 彩", "090-0000-0022"])
st, body = http("GET", "/api/lists/park-news/posts/103")
expect("anon cross-list post via park-news", st, 200, body)
must_contain("anon cross-list post via park-news", body, ["中村 彩"])
print("REPRODUCED [2]: volunteer (no roster entry) read park-board; anonymous visitor read board attachment/post via park-news URL.")

print("=== [3] Config audit: staff archive is public, but the audit reports no finding ===")
st, body = http("GET", "/admin/api/lists", ADMIN)
expect("admin lists", st, 200, body)
lists = {x.get("slug"): x for x in json.loads(body).get("lists", [])}
if (lists.get("park-staff") or {}).get("visibility") != "public":
    fail("park-staff was expected to be public on main: %s" % lists.get("park-staff"))
st, body = http("GET", "/admin/api/config-audit", ADMIN)
expect("admin config audit", st, 200, body)
audit = json.loads(body)
if not isinstance(audit.get("findings"), list):
    fail("config audit has no findings list: %s" % body[:200])
if "park-staff" in json.dumps(audit["findings"]) or slug in json.dumps(audit["findings"]):
    fail("config audit unexpectedly flagged the public internal archive on main: %s" % body[:300])
print("REPRODUCED [3]: park-staff (internal) is public, but config-audit findings=%s." % audit["findings"])

print("=== [4] Access records: none of the archive reads above were recorded ===")
post_logs = psql("SELECT count(*) FROM archive_access_logs")
if post_logs != pre_logs:
    fail("expected no new archive_access_logs rows on main (pre=%s post=%s)" % (pre_logs, post_logs))
print("REPRODUCED [4]: archive_access_logs rows before=%s after=%s (anonymous reads left no record)." % (pre_logs, post_logs))
print("ALL VULNERABILITY REPRODUCTION CHECKS PASSED")
PY

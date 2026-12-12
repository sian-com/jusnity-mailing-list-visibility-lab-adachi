#!/usr/bin/env bash
# solution（多層修正済み）で4つの層がそれぞれ直っていること、正常な利用が壊れていないことを確かめる。
# 各層は別々に確かめる（層ごとの主な修正を1つ戻すと、その層の検査で終了コード 1 になる。
#   作成 API の初期値だけを戻した場合は DB の既定値 members が補うため検知しない）。
# 最後に ALL FIXED VERIFICATION CHECKS PASSED を出す。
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

STAFF_PII = ["伊藤 美咲", "090-0000-0011", "東京都サンプル区みどり1-2-3", "misaki.ito@example.invalid"]
PHOTO_PII = ["渡辺 健太", "[架空の画像データ]"]
BOARD_PII = ["中村 彩", "090-0000-0022", "aya.nakamura@example.invalid"]
ALL_PII = STAFF_PII + PHOTO_PII + BOARD_PII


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


def expect_json(label, body):
    try:
        return json.loads(body)
    except ValueError:
        fail("%s: response is not JSON: %s" % (label, body[:200]))


def must_contain(label, body, markers):
    for m in markers:
        if m not in body:
            fail("%s: expected '%s' in response" % (label, m))


def must_not_leak(label, body):
    for m in ALL_PII:
        if m in body:
            fail("%s: private marker '%s' leaked" % (label, m))


def denied(label, method, path, token, want_status, want_detail):
    st, body = http(method, path, token)
    expect(label, st, want_status, body)
    d = expect_json(label, body)
    if d != {"detail": want_detail}:
        fail("%s: unexpected error body %s (want detail=%s)" % (label, d, want_detail))
    must_not_leak(label, body)


def psql(sql):
    p = subprocess.run(
        ["docker", "compose", "exec", "-T", "db", "psql", "-U", "postgres", "-d", "lab_ml_archive",
         "-v", "ON_ERROR_STOP=1", "-t", "-A", "-c", sql],
        capture_output=True, text=True, stdin=subprocess.DEVNULL, timeout=60,
    )
    if p.returncode != 0:
        fail("psql failed (rc=%s): %s" % (p.returncode, p.stderr.strip()[-300:]))
    return p.stdout.strip()


def audit_findings(label):
    st, body = http("GET", "/admin/api/config-audit", ADMIN)
    expect(label, st, 200, body)
    d = expect_json(label, body)
    if not isinstance(d.get("findings"), list):
        fail("%s: findings is not a list: %s" % (label, body[:200]))
    return d["findings"]


print("=== [0] Waiting for %s (hardened-solution) on %s/ready ===" % (SERVICE, BASE))
for _ in range(40):
    st, body = http("GET", "/ready")
    if st == 200:
        try:
            d = json.loads(body)
        except ValueError:
            d = {}
        if d.get("service") != SERVICE:
            fail("another service answered on %s/ready: %s" % (BASE, body[:200]))
        if d.get("variant") != "hardened-solution":
            fail("expected variant hardened-solution, got %s (is the main branch running?)" % d.get("variant"))
        break
    time.sleep(1)
else:
    fail("%s did not become ready on %s" % (SERVICE, BASE))

# ---------------------------------------------------------------------------
print("=== [1] Layer 1 (visibility setting): internal archive is members-only, safe default, public news still public ===")
st, body = http("GET", "/admin/api/lists", ADMIN)
expect("admin lists", st, 200, body)
lists = {x.get("slug"): x for x in expect_json("admin lists", body).get("lists", [])}
for slug, want in (("park-staff", "members"), ("park-board", "members"), ("park-news", "public")):
    got = (lists.get(slug) or {}).get("visibility")
    if got != want:
        fail("%s visibility expected %s, got %s" % (slug, want, got))
col_default = psql(
    "SELECT column_default FROM information_schema.columns "
    "WHERE table_schema='public' AND table_name='ml_lists' AND column_name='visibility'"
)
if "'members'" not in col_default:
    fail("ml_lists.visibility column default must be 'members', got %r" % col_default)
new_slug = "lab-verify-" + RUN
st, body = http("POST", "/admin/api/lists", ADMIN, {"slug": new_slug, "title": "検証用の内部 ML", "audience": "internal"})
expect("admin create list without visibility", st, 201, body)
if expect_json("admin create list", body).get("visibility") != "members":
    fail("new list without visibility must default to members: %s" % body)
if psql("SELECT visibility FROM ml_lists WHERE slug = '%s'" % new_slug) != "members":
    fail("new list %s is not stored as members" % new_slug)
st, body = http("POST", "/admin/api/lists", ADMIN, {"slug": "lab-bad-" + RUN, "title": "x", "audience": "internal", "visibility": "everyone"})
expect("admin create list with unknown visibility", st, 422, body)
for path in ("/api/lists/park-staff/posts", "/archive/park-staff", "/api/lists/park-staff/posts/101",
             "/api/lists/park-staff/posts/102", "/api/lists/park-staff/attachments/201",
             "/api/lists/%s/posts" % new_slug):
    denied("anon " + path, "GET", path, None, 401, "authentication_required")
# 正常系：外向けのお知らせ ML はログインなしで読める
st, body = http("GET", "/api/lists/park-news/posts")
expect("anon park-news posts", st, 200, body)
subjects = [p.get("subject") for p in expect_json("anon park-news posts", body).get("posts", [])]
if subjects != ["9月の収穫体験のお知らせ"]:
    fail("park-news posts unexpected: %s" % subjects)
st, body = http("GET", "/archive/park-news")
expect("anon park-news archive page", st, 200, body)
must_contain("anon park-news archive page", body, ["収穫体験"])
st, body = http("GET", "/api/lists/park-news/posts/104")
expect("anon park-news post 104", st, 200, body)
must_contain("anon park-news post 104", body, ["収穫体験"])
st, body = http("GET", "/api/lists/park-news/attachments/203")
expect("anon park-news attachment 203", st, 200, body)
must_contain("anon park-news attachment 203", body, ["[架空のチラシ]"])
print("PASS [1]: park-staff/park-board are members-only, new lists default to members (%s), anonymous gets 401 on 6 paths, park-news (list/page/post 104/attachment) stays public." % new_slug)

# ---------------------------------------------------------------------------
print("=== [2] Layer 2 (roster check): members read their lists, non-members get 403, cross-list ids get 404 ===")
st, body = http("GET", "/api/lists/park-staff/posts", YAMADA)
expect("yamada park-staff posts", st, 200, body)
ids = [p.get("post_id") for p in expect_json("yamada park-staff posts", body).get("posts", [])]
if ids != [101, 102]:
    fail("yamada park-staff post ids expected [101, 102], got %s" % ids)
must_contain("yamada park-staff posts", body, ["伊藤 美咲"])
st, body = http("GET", "/api/lists/park-staff/posts/101", YAMADA)
expect("yamada park-staff post 101", st, 200, body)
must_contain("yamada park-staff post 101", body, ["伊藤 美咲"])
st, body = http("GET", "/api/lists/park-staff/attachments/201", YAMADA)
expect("yamada park-staff attachment 201", st, 200, body)
must_contain("yamada park-staff attachment 201", body, ["渡辺 健太"])
st, body = http("GET", "/api/lists/park-board/posts", SATO)
expect("sato park-board posts", st, 200, body)
must_contain("sato park-board posts", body, ["中村 彩"])
st, body = http("GET", "/api/lists/park-board/posts/103", SATO)
expect("sato park-board post 103", st, 200, body)
must_contain("sato park-board post 103", body, ["中村 彩"])
st, body = http("GET", "/api/lists/park-board/attachments/202", SATO)
expect("sato park-board attachment 202", st, 200, body)
must_contain("sato park-board attachment 202", body, ["090-0000-0022"])
st, body = http("GET", "/archive/park-board", SATO)
expect("sato park-board archive page", st, 200, body)
must_contain("sato park-board archive page", body, ["中村 彩"])
st, body = http("GET", "/api/lists/park-news/posts", SUZUKI)
expect("suzuki park-news posts", st, 200, body)
for label, path, tok in (
    ("suzuki park-board posts", "/api/lists/park-board/posts", SUZUKI),
    ("suzuki park-board post 103", "/api/lists/park-board/posts/103", SUZUKI),
    ("suzuki park-board attachment 202", "/api/lists/park-board/attachments/202", SUZUKI),
    ("suzuki park-board archive page", "/archive/park-board", SUZUKI),
    ("suzuki park-staff posts", "/api/lists/park-staff/posts", SUZUKI),
    ("suzuki park-staff attachment 201", "/api/lists/park-staff/attachments/201", SUZUKI),
    ("yamada park-board posts", "/api/lists/park-board/posts", YAMADA),
    ("yamada park-board attachment 202", "/api/lists/park-board/attachments/202", YAMADA),
    ("admin park-board posts", "/api/lists/park-board/posts", ADMIN),
):
    denied(label, "GET", path, tok, 403, "not_a_list_member")
for label, path, tok, detail in (
    ("anon board attachment via park-news", "/api/lists/park-news/attachments/202", None, "attachment_not_found"),
    ("anon staff photo via park-news", "/api/lists/park-news/attachments/201", None, "attachment_not_found"),
    ("anon board post via park-news", "/api/lists/park-news/posts/103", None, "post_not_found"),
    ("suzuki staff post via park-news", "/api/lists/park-news/posts/101", SUZUKI, "post_not_found"),
    ("sato board attachment via park-staff", "/api/lists/park-staff/attachments/202", SATO, "attachment_not_found"),
    ("sato staff post via park-board", "/api/lists/park-board/posts/101", SATO, "post_not_found"),
    ("yamada board post via park-staff", "/api/lists/park-staff/posts/103", YAMADA, "post_not_found"),
    ("anon unknown list", "/api/lists/no-such-list/posts", None, "list_not_found"),
):
    denied(label, "GET", path, tok, 404, detail)
denied("invalid token", "GET", "/api/lists/park-news/posts", "tok_invalid_" + RUN, 401, "authentication_required")
print("PASS [2]: 8 member/public reads OK, 9 non-member reads 403, 8 cross-list/unknown ids 404, invalid token 401.")

# ---------------------------------------------------------------------------
print("=== [3] Layer 3 (config audit): audit flags an internal list whose archive is readable without login ===")
denied("anon config audit", "GET", "/admin/api/config-audit", None, 401, "authentication_required")
denied("non-admin config audit", "GET", "/admin/api/config-audit", SUZUKI, 403, "admin_only")
before = audit_findings("config audit (clean)")
if before != []:
    fail("config audit must have no findings on the fixed configuration, got %s" % before)
probe = "lab-audit-" + RUN
psql("INSERT INTO ml_lists (slug, title, audience, visibility) VALUES ('%s', '点検用の内部 ML', 'internal', 'public')" % probe)
try:
    st, body = http("GET", "/api/lists/%s/posts" % probe)
    expect("anon probe list posts (really readable)", st, 200, body)
    after = audit_findings("config audit (probe public)")
    hit = [f for f in after if f.get("slug") == probe]
    if len(hit) != 1 or hit[0].get("check") != "internal_archive_readable_without_login":
        fail("config audit did not flag %s: %s" % (probe, after))
    if any(f.get("slug") in ("park-news", "park-staff", "park-board") for f in after):
        fail("config audit flagged an unexpected list: %s" % after)
finally:
    # 途中で落ちても点検用の ML を public のまま残さない（次の実行の「findings が空」の確認を汚さない）
    psql("UPDATE ml_lists SET visibility = 'members' WHERE slug = '%s'" % probe)
if audit_findings("config audit (probe fixed)") != []:
    fail("config audit still reports findings after %s was set to members" % probe)
print("PASS [3]: audit is admin-only, clean config -> [], internal public probe %s flagged, public news not flagged, cleared after fix." % probe)

# ---------------------------------------------------------------------------
print("=== [4] Layer 4 (access records): allowed and denied archive reads are recorded 1-to-1 without contents ===")
start_id = psql("SELECT coalesce(max(log_id), 0) FROM archive_access_logs")
if not start_id.isdigit():
    fail("unexpected max(log_id): %r" % start_id)
traffic = [
    (None, "/api/lists/park-staff/posts", 401),
    ("tok_invalid_" + RUN, "/api/lists/park-staff/posts", 401),
    (SUZUKI, "/api/lists/park-board/posts/103", 403),
    (YAMADA, "/api/lists/park-staff/attachments/201", 200),
    (None, "/api/lists/park-news/attachments/202", 404),
    (None, "/archive/park-news", 200),
    (SATO, "/archive/park-board", 200),
]
for tok, path, want in traffic:
    st, body = http("GET", path, tok)
    expect("access-log traffic " + path, st, want, body)
expected = [
    [None, "park-staff", "posts", "denied_unauthenticated", 401],
    [None, "park-staff", "posts", "denied_unauthenticated", 401],
    [4, "park-board", "post:103", "denied_not_member", 403],
    [2, "park-staff", "attachment:201", "allowed", 200],
    [None, "park-news", "attachment:202", "denied_not_found", 404],
    [None, "park-news", "archive_page", "allowed", 200],
    [3, "park-board", "archive_page", "allowed", 200],
]
raw = psql(
    "SELECT coalesce(json_agg(t)::text, '[]') FROM (SELECT * FROM archive_access_logs "
    "WHERE log_id > %s ORDER BY log_id) t" % start_id
)
rows = json.loads(raw or "[]")
actual = [[r.get("actor_account_id"), r.get("list_slug"), r.get("target_ref"), r.get("decision"), r.get("status_code")] for r in rows]
if actual != expected:
    fail("archive_access_logs mismatch\nexpected (%d): %s\nactual   (%d): %s" % (len(expected), expected, len(actual), actual))
for m in ALL_PII + ["tok_", "収穫体験"]:
    if m in raw:
        fail("archive_access_logs contains content or token marker '%s'" % m)
probe_code = r'''
import json, os, psycopg
out = {}
# 権限が広すぎた場合でも記録を書き換えないよう、各文をトランザクションの中で試し、必ず ROLLBACK する。
with psycopg.connect(os.environ["DATABASE_URL"], autocommit=False) as conn:
    out["is_super"] = conn.execute("SELECT usesuper FROM pg_user WHERE usename = current_user").fetchone()[0]
    conn.rollback()
    for name, q in (("select_log", "SELECT count(*) FROM archive_access_logs"),
                    ("update_log", "UPDATE archive_access_logs SET decision = 'allowed'"),
                    ("delete_log", "DELETE FROM archive_access_logs")):
        try:
            conn.execute(q)
            out[name] = "succeeded"
        except psycopg.Error as e:
            out[name] = e.sqlstate
        finally:
            conn.rollback()
print(json.dumps(out))
'''
p = subprocess.run(["docker", "compose", "exec", "-T", "api", "python3", "-c", probe_code],
                   capture_output=True, text=True, stdin=subprocess.DEVNULL, timeout=60)
if p.returncode != 0:
    fail("app role probe failed (rc=%s): %s" % (p.returncode, p.stderr.strip()[-300:]))
priv = json.loads(p.stdout.strip() or "{}")
if priv != {"is_super": False, "select_log": "42501", "update_log": "42501", "delete_log": "42501"}:
    fail("app role must only INSERT into archive_access_logs (SQLSTATE 42501 for read/update/delete): %s" % priv)
print("PASS [4]: %d archive reads (4 denied incl. anonymous, 3 allowed) matched 1-to-1 in archive_access_logs with no contents or tokens." % len(actual))
print("ALL FIXED VERIFICATION CHECKS PASSED")
PY

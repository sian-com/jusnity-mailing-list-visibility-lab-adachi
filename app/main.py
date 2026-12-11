"""教材用の小さなメーリングリスト保管庫アプリ（架空データ・ローカル専用）。

ML に投稿されたメールを Web の「保管庫」で読めるようにする。保管庫の公開範囲（visibility）は
ML ごとの設定で、public は誰でも、members はその ML の参加者だけが読める想定になっている。
"""
import html
import os
import re
from typing import Callable, Optional

import psycopg
from psycopg.rows import dict_row
from fastapi import Body, FastAPI, Header, HTTPException
from fastapi.responses import HTMLResponse

DATABASE_URL = os.environ["DATABASE_URL"]
SERVICE_ID = "jusnity-ml-archive-lab"
VARIANT = "hardened-solution"
SLUG_RE = re.compile(r"^[a-z0-9][a-z0-9-]{2,39}$")
VISIBILITIES = ("public", "members")
AUDIENCES = ("internal", "public")
DECISIONS = {401: "denied_unauthenticated", 403: "denied_not_member", 404: "denied_not_found"}

app = FastAPI(title="Demo Mailing List Archive", docs_url=None, redoc_url=None, openapi_url=None)


def get_conn():
    return psycopg.connect(DATABASE_URL, row_factory=dict_row)


def find_account(authorization: Optional[str]) -> Optional[dict]:
    """Authorization ヘッダーが無ければ None（未ログイン）。あるのに正しくなければ 401。"""
    if authorization is None:
        return None
    if not authorization.startswith("Bearer "):
        raise HTTPException(status_code=401, detail="authentication_required")
    token = authorization.removeprefix("Bearer ").strip()
    with get_conn() as conn, conn.cursor() as cur:
        cur.execute(
            "SELECT account_id, display_name, is_admin FROM lab_accounts WHERE api_token = %s",
            (token,),
        )
        account = cur.fetchone()
    if not account:
        raise HTTPException(status_code=401, detail="authentication_required")
    return account


def require_admin(authorization: Optional[str]) -> dict:
    account = find_account(authorization)
    if account is None:
        raise HTTPException(status_code=401, detail="authentication_required")
    if not account["is_admin"]:
        raise HTTPException(status_code=403, detail="admin_only")
    return account


def load_list(cur, slug: str) -> dict:
    cur.execute(
        "SELECT list_id, slug, title, audience, visibility, join_policy FROM ml_lists WHERE slug = %s",
        (slug,),
    )
    ml = cur.fetchone()
    if not ml:
        raise HTTPException(status_code=404, detail="list_not_found")
    return ml


def check_read_access(cur, ml: dict, account: Optional[dict]) -> None:
    # 層1（公開設定）：ログインなしで読めるのは、公開範囲を明示的に public にした ML だけ。
    #   public 以外の値（members や想定外の値）は、参加者だけが読める扱いにする（安全側に倒す）。
    if ml["visibility"] == "public":
        return
    if account is None:
        raise HTTPException(status_code=401, detail="authentication_required")
    # 層2（名簿照合）：その ML の参加者名簿（ml_members）に入っている利用者だけが読める。
    cur.execute(
        "SELECT 1 FROM ml_members WHERE list_id = %s AND account_id = %s",
        (ml["list_id"], account["account_id"]),
    )
    if cur.fetchone() is None:
        raise HTTPException(status_code=403, detail="not_a_list_member")


def readable_without_login(cur, ml: dict) -> bool:
    """ログインしていない人の立場で、保管庫を読めるかを閲覧と同じ判定で確かめる。"""
    try:
        check_read_access(cur, ml, None)
    except HTTPException:
        return False
    return True


def record_access(actor_id: Optional[int], slug: str, target: str, decision: str, status_code: int) -> None:
    # 層4（閲覧の記録）：誰が（未ログインは NULL）どの ML の何を読もうとし、許可・拒否のどちらだったか。
    #   本文・添付の中身・トークンは記録しない。
    with get_conn() as conn, conn.cursor() as cur:
        cur.execute(
            "INSERT INTO archive_access_logs (actor_account_id, list_slug, target_ref, decision, status_code) "
            "VALUES (%s, %s, %s, %s, %s)",
            (actor_id, slug[:64], target[:64], decision, status_code),
        )


def serve_archive(slug: str, target: str, authorization: Optional[str], build: Callable):
    actor_id = None
    try:
        account = find_account(authorization)
        actor_id = account["account_id"] if account else None
        with get_conn() as conn, conn.cursor() as cur:
            ml = load_list(cur, slug)
            check_read_access(cur, ml, account)
            result = build(cur, ml, account)
    except HTTPException as exc:
        record_access(actor_id, slug, target, DECISIONS.get(exc.status_code, "denied_%d" % exc.status_code), exc.status_code)
        raise
    record_access(actor_id, slug, target, "allowed", 200)
    return result


def attachments_of_post(cur, post_id: int) -> list:
    cur.execute(
        "SELECT attachment_id, file_name, content_type FROM ml_attachments WHERE post_id = %s ORDER BY attachment_id",
        (post_id,),
    )
    return cur.fetchall()


def posts_of_list(cur, list_id: int) -> list:
    cur.execute(
        """
        SELECT p.post_id, p.subject, p.body, a.display_name AS author, p.posted_at
        FROM ml_posts p JOIN lab_accounts a ON a.account_id = p.author_account_id
        WHERE p.list_id = %s
        ORDER BY p.post_id
        """,
        (list_id,),
    )
    posts = cur.fetchall()
    for p in posts:
        p["attachments"] = attachments_of_post(cur, p["post_id"])
    return posts


def render_archive(ml: dict, posts: list) -> str:
    items = []
    for p in posts:
        files = "".join(f"<li>{html.escape(a['file_name'])}</li>" for a in p["attachments"])
        items.append(
            "<article>"
            f"<h2>{html.escape(p['subject'])}</h2>"
            f"<p class='meta'>{html.escape(p['author'])} / {p['posted_at'].isoformat()}</p>"
            f"<pre>{html.escape(p['body'])}</pre>"
            f"<ul>{files}</ul>"
            "</article>"
        )
    return (
        "<!doctype html><html lang='ja'><head><meta charset='utf-8'>"
        f"<title>{html.escape(ml['title'])} の保管庫</title></head><body>"
        f"<h1>{html.escape(ml['title'])} の保管庫</h1>"
        f"{''.join(items)}"
        "</body></html>"
    )


@app.get("/ready")
def ready():
    with get_conn() as conn, conn.cursor() as cur:
        cur.execute("SELECT count(*) AS cnt FROM ml_lists")
        cnt = cur.fetchone()["cnt"]
    return {"status": "ok", "service": SERVICE_ID, "variant": VARIANT, "lists_seeded": cnt}


@app.get("/archive/{slug}", response_class=HTMLResponse)
def archive_page(slug: str, authorization: Optional[str] = Header(default=None)):
    def build(cur, ml, account):
        return HTMLResponse(render_archive(ml, posts_of_list(cur, ml["list_id"])))

    return serve_archive(slug, "archive_page", authorization, build)


@app.get("/api/lists/{slug}/posts")
def api_posts(slug: str, authorization: Optional[str] = Header(default=None)):
    def build(cur, ml, account):
        return {"list": ml["slug"], "title": ml["title"], "posts": posts_of_list(cur, ml["list_id"])}

    return serve_archive(slug, "posts", authorization, build)


@app.get("/api/lists/{slug}/posts/{post_id}")
def api_post(slug: str, post_id: int, authorization: Optional[str] = Header(default=None)):
    def build(cur, ml, account):
        # 層2（つづき）：URL の ML に属する投稿だけを返す（別の ML の投稿は 404）。
        cur.execute(
            """
            SELECT p.post_id, p.subject, p.body, a.display_name AS author, p.posted_at
            FROM ml_posts p JOIN lab_accounts a ON a.account_id = p.author_account_id
            WHERE p.post_id = %s AND p.list_id = %s
            """,
            (post_id, ml["list_id"]),
        )
        post = cur.fetchone()
        if not post:
            raise HTTPException(status_code=404, detail="post_not_found")
        post["attachments"] = attachments_of_post(cur, post_id)
        return {"list": ml["slug"], "post": post}

    return serve_archive(slug, f"post:{post_id}", authorization, build)


@app.get("/api/lists/{slug}/attachments/{attachment_id}")
def api_attachment(slug: str, attachment_id: int, authorization: Optional[str] = Header(default=None)):
    def build(cur, ml, account):
        # 層2（つづき）：URL の ML の投稿に付いた添付だけを返す（別の ML の添付は 404）。
        cur.execute(
            """
            SELECT a.attachment_id, a.file_name, a.content_type, a.content_text
            FROM ml_attachments a JOIN ml_posts p ON p.post_id = a.post_id
            WHERE a.attachment_id = %s AND p.list_id = %s
            """,
            (attachment_id, ml["list_id"]),
        )
        att = cur.fetchone()
        if not att:
            raise HTTPException(status_code=404, detail="attachment_not_found")
        return {"list": ml["slug"], "attachment": att}

    return serve_archive(slug, f"attachment:{attachment_id}", authorization, build)


@app.get("/admin/api/lists")
def admin_lists(authorization: Optional[str] = Header(default=None)):
    require_admin(authorization)
    with get_conn() as conn, conn.cursor() as cur:
        cur.execute(
            """
            SELECT l.slug, l.title, l.audience, l.visibility, l.join_policy, count(m.account_id) AS member_count
            FROM ml_lists l LEFT JOIN ml_members m ON m.list_id = l.list_id
            GROUP BY l.list_id
            ORDER BY l.list_id
            """
        )
        return {"lists": cur.fetchall()}


@app.post("/admin/api/lists", status_code=201)
def admin_create_list(payload: dict = Body(...), authorization: Optional[str] = Header(default=None)):
    require_admin(authorization)
    slug = payload.get("slug")
    title = payload.get("title")
    audience = payload.get("audience")
    visibility = payload.get("visibility")
    if not isinstance(slug, str) or not SLUG_RE.match(slug):
        raise HTTPException(status_code=422, detail="invalid_slug")
    if not isinstance(title, str) or not (1 <= len(title) <= 100):
        raise HTTPException(status_code=422, detail="invalid_title")
    if audience not in AUDIENCES:
        raise HTTPException(status_code=422, detail="invalid_audience")
    if visibility is None:
        # 層1（安全な初期値）：公開範囲を指定しなければ参加者だけ（members）で作る。DB の既定値も members。
        visibility = "members"
    if visibility not in VISIBILITIES:
        raise HTTPException(status_code=422, detail="invalid_visibility")
    try:
        with get_conn() as conn, conn.cursor() as cur:
            cur.execute(
                "INSERT INTO ml_lists (slug, title, audience, visibility) VALUES (%s, %s, %s, %s) "
                "RETURNING slug, title, audience, visibility, join_policy",
                (slug, title, audience, visibility),
            )
            return cur.fetchone()
    except psycopg.errors.UniqueViolation:
        raise HTTPException(status_code=409, detail="slug_already_exists")


@app.get("/admin/api/config-audit")
def config_audit(authorization: Optional[str] = Header(default=None)):
    """ML の設定の点検。管理者が定期的に呼び出し、findings が空なら問題なしと判断する想定。"""
    require_admin(authorization)
    findings = []
    with get_conn() as conn, conn.cursor() as cur:
        cur.execute("SELECT list_id, slug, audience, visibility, join_policy FROM ml_lists ORDER BY list_id")
        lists = cur.fetchall()
        for ml in lists:
            if ml["audience"] == "internal" and ml["join_policy"] == "open":
                findings.append({"slug": ml["slug"], "check": "internal_list_open_join"})
            # 層3（設定点検）：内部 ML の保管庫を、ログインしていない人の立場で読めないかを
            #   閲覧と同じ判定（check_read_access）で確かめる。設定値の文字列ではなく実際の判定を見る。
            if ml["audience"] == "internal" and readable_without_login(cur, ml):
                findings.append({
                    "slug": ml["slug"],
                    "check": "internal_archive_readable_without_login",
                    "visibility": ml["visibility"],
                })
    return {"checked_lists": len(lists), "findings": findings}

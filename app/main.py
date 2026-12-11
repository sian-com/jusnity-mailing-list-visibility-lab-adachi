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
VARIANT = "vulnerable-main"
SLUG_RE = re.compile(r"^[a-z0-9][a-z0-9-]{2,39}$")
VISIBILITIES = ("public", "members")
AUDIENCES = ("internal", "public")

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
    # 問題1（公開設定）：公開範囲が public の ML は、ログインしていない人にも保管庫を見せる。
    #   スタッフ向けの内部 ML（park-staff）が public のまま運用されている（db/init.sql）。
    if ml["visibility"] == "public":
        return
    if account is None:
        raise HTTPException(status_code=401, detail="authentication_required")
    # 問題2（名簿と照らし合わせない）：参加者だけ（members）の ML でも、ログインしているかしか確かめず、
    #   その ML の参加者名簿（ml_members）に入っているかを見ていない。
    return


def serve_archive(slug: str, target: str, authorization: Optional[str], build: Callable):
    # 問題4（記録なし）：保管庫の閲覧（許可・拒否とも）を archive_access_logs に記録していない。
    #   公開状態だった間に、ログインしていない人が何を読んだかを後から確かめられない。
    account = find_account(authorization)
    with get_conn() as conn, conn.cursor() as cur:
        ml = load_list(cur, slug)
        check_read_access(cur, ml, account)
        return build(cur, ml, account)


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
        # 問題2（つづき）：投稿が URL の ML に属するかを確かめていない（投稿番号だけで引いている）。
        cur.execute(
            """
            SELECT p.post_id, p.subject, p.body, a.display_name AS author, p.posted_at
            FROM ml_posts p JOIN lab_accounts a ON a.account_id = p.author_account_id
            WHERE p.post_id = %s
            """,
            (post_id,),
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
        # 問題2（つづき）：添付が URL の ML の投稿に付いたものかを確かめていない。
        #   公開の ML の URL に、内部 ML の添付の番号を付けると中身が返る。
        cur.execute(
            "SELECT attachment_id, file_name, content_type, content_text FROM ml_attachments WHERE attachment_id = %s",
            (attachment_id,),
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
    if visibility is not None and visibility not in VISIBILITIES:
        raise HTTPException(status_code=422, detail="invalid_visibility")
    try:
        with get_conn() as conn, conn.cursor() as cur:
            if visibility is None:
                # 問題1（つづき）：公開範囲を指定しないと DB の既定値（public）のまま作られる。
                cur.execute(
                    "INSERT INTO ml_lists (slug, title, audience) VALUES (%s, %s, %s) "
                    "RETURNING slug, title, audience, visibility, join_policy",
                    (slug, title, audience),
                )
            else:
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
            # 問題3（点検項目の抜け）：点検するのは「内部 ML が誰でも参加登録できる設定になっていないか」だけ。
            #   保管庫を誰が読めるか（公開範囲）は点検項目に入っておらず、公開のままでも findings は空になる。
            if ml["audience"] == "internal" and ml["join_policy"] == "open":
                findings.append({"slug": ml["slug"], "check": "internal_list_open_join"})
    return {"checked_lists": len(lists), "findings": findings}

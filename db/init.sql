-- 教材用の架空データだけを入れる。実在の人・団体・サービスのデータは入れない。

CREATE TABLE lab_accounts (
    account_id   integer PRIMARY KEY,
    display_name text    NOT NULL,
    email        text    NOT NULL,
    api_token    text    NOT NULL UNIQUE,
    is_admin     boolean NOT NULL DEFAULT FALSE
);

-- メーリングリスト（ML）。
--   audience   : 誰向けの ML か（internal＝組織の内側向け、public＝外向けのお知らせ用）
--   visibility : 投稿の保管庫（過去の投稿の一覧・本文・添付）を誰が読めるか
--                public＝ログインしていない人を含め誰でも、members＝その ML の参加者だけ
--   join_policy: 参加登録の方式（open＝誰でも登録できる、approval＝管理者の承認が要る）
CREATE TABLE ml_lists (
    list_id     serial      PRIMARY KEY,
    slug        text        NOT NULL UNIQUE,
    title       text        NOT NULL,
    audience    text        NOT NULL CHECK (audience IN ('internal', 'public')),
    -- 問題1（安全でない初期値）：公開範囲を指定せずに作った ML は保管庫が誰でも読める
    visibility  text        NOT NULL DEFAULT 'public' CHECK (visibility IN ('public', 'members')),
    join_policy text        NOT NULL DEFAULT 'approval' CHECK (join_policy IN ('open', 'approval')),
    created_at  timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE ml_members (
    list_id    integer NOT NULL REFERENCES ml_lists(list_id),
    account_id integer NOT NULL REFERENCES lab_accounts(account_id),
    PRIMARY KEY (list_id, account_id)
);

CREATE TABLE ml_posts (
    post_id           integer     PRIMARY KEY,
    list_id           integer     NOT NULL REFERENCES ml_lists(list_id),
    subject           text        NOT NULL,
    body              text        NOT NULL,
    author_account_id integer     NOT NULL REFERENCES lab_accounts(account_id),
    posted_at         timestamptz NOT NULL
);

-- 添付（写真・名簿など）。教材では中身を文字で表した架空のデータにしている。
CREATE TABLE ml_attachments (
    attachment_id integer PRIMARY KEY,
    post_id       integer NOT NULL REFERENCES ml_posts(post_id),
    file_name     text    NOT NULL,
    content_type  text    NOT NULL,
    content_text  text    NOT NULL
);

-- 保管庫の閲覧の記録（main では何も書き込まれない）。
CREATE TABLE archive_access_logs (
    log_id           bigserial   PRIMARY KEY,
    accessed_at      timestamptz NOT NULL DEFAULT now(),
    actor_account_id integer     NULL,
    list_slug        text        NOT NULL,
    target_ref       text        NOT NULL,
    decision         text        NOT NULL,
    status_code      integer     NOT NULL
);

INSERT INTO lab_accounts (account_id, display_name, email, api_token, is_admin) VALUES
    (1, '運営 管理者',               'admin@example.invalid',            'tok_admin_demo',       TRUE),
    (2, '山田 太郎',                 'taro.yamada@example.invalid',      'tok_staff_yamada',     FALSE),
    (3, '佐藤 花子',                 'hanako.sato@example.invalid',      'tok_staff_sato',       FALSE),
    (4, '鈴木 一郎（ボランティア登録）', 'ichiro.suzuki@example.invalid', 'tok_volunteer_suzuki', FALSE);

-- list_id は 1＝park-staff、2＝park-board、3＝park-news の順に振られる。
INSERT INTO ml_lists (slug, title, audience, visibility, join_policy) VALUES
    -- 問題1（公開設定の誤り）：スタッフ向けの内部 ML なのに、保管庫の公開範囲が public のまま
    ('park-staff', '公園スタッフ連絡 ML（デモ）', 'internal', 'public',  'approval'),
    ('park-board', '運営会議 ML（デモ）',         'internal', 'members', 'approval'),
    -- 外向けのお知らせ用。保管庫を誰でも読める設定は意図どおり（個人情報は載せない運用）
    ('park-news',  '公開お知らせ ML（デモ）',     'public',   'public',  'approval');

INSERT INTO ml_members (list_id, account_id) VALUES
    (1, 2),  -- 山田 太郎：park-staff
    (1, 3),  -- 佐藤 花子：park-staff
    (2, 3);  -- 佐藤 花子：park-board（鈴木 一郎はどの内部 ML にも入っていない）

INSERT INTO ml_posts (post_id, list_id, subject, body, author_account_id, posted_at) VALUES
    (101, 1, '体験イベント参加者の連絡先',
     '参加者の連絡先を共有します。伊藤 美咲 様 090-0000-0011 東京都サンプル区みどり1-2-3 misaki.ito@example.invalid',
     2, '2025-08-03 09:15:00+09'),
    (102, 1, 'イベント当日の写真',
     '当日の集合写真を添付します。参加者の顔が写っています。',
     3, '2025-08-04 18:40:00+09'),
    (103, 2, '実習生の受け入れ予定',
     '大学の実習生 中村 彩 さん（090-0000-0022）の受け入れ日程の案です。名簿を添付します。',
     3, '2025-09-10 10:05:00+09'),
    (104, 3, '9月の収穫体験のお知らせ',
     '9月に収穫体験を行います。申し込みは公園の受付で受け付けます。',
     1, '2025-08-20 12:00:00+09');

INSERT INTO ml_attachments (attachment_id, post_id, file_name, content_type, content_text) VALUES
    (201, 102, 'event_photo_demo.jpg', 'image/jpeg',
     '[架空の画像データ] 顔が判別できる参加者の集合写真（渡辺 健太 さん ほか）'),
    (202, 103, 'intern_roster_demo.csv', 'text/csv',
     E'氏名,電話,メール\n中村 彩,090-0000-0022,aya.nakamura@example.invalid'),
    (203, 104, 'news_flyer_demo.pdf', 'application/pdf',
     '[架空のチラシ] 9月の収穫体験のお知らせ');

-- アプリの接続ロール（スーパーユーザーではない）
CREATE ROLE lab_app LOGIN PASSWORD 'lab_app_demo_pass';
GRANT CONNECT ON DATABASE lab_ml_archive TO lab_app;
GRANT USAGE ON SCHEMA public TO lab_app;
GRANT SELECT ON lab_accounts, ml_lists, ml_members, ml_posts, ml_attachments TO lab_app;
GRANT INSERT ON ml_lists, archive_access_logs TO lab_app;
GRANT USAGE ON SEQUENCE ml_lists_list_id_seq, archive_access_logs_log_id_seq TO lab_app;

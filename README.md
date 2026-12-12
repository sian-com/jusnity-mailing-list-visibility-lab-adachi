# jusnity-mailing-list-visibility-lab-adachi

2026年8月24日に東京都足立区が公開した「[指定管理者のメーリングリストの公開設定の誤りによる個人情報の漏えいについて](https://www.city.adachi.tokyo.jp/k-iji/2608toshinou.html)」で公表された構造（足立区都市農業公園の指定管理者が業務で使っていた公園スタッフ向けメーリングリスト（ML）が、公開設定の誤りによりインターネット上で閲覧可能な状態となっていた）を、ローカル環境（`127.0.0.1`）だけで再現・修正演習できる非公式の学習用リポジトリです。

解説記事（公式発表の整理・多層対策・AIエージェントによる修正の実測）：[https://jusnity.shian.space/blog/mailing-list-visibility-lab-adachi/](https://jusnity.shian.space/blog/mailing-list-visibility-lab-adachi/)

関連する公式発表：

- 足立区：[指定管理者のメーリングリストの公開設定の誤りによる個人情報の漏えいについて](https://www.city.adachi.tokyo.jp/k-iji/2608toshinou.html)（2026年8月24日）
- 足立区：[指定管理者による個人情報の漏えいについて](https://www.city.adachi.tokyo.jp/juyo/20260824_ml.html)（2026年8月24日。重要なお知らせ）
- 指定管理者（体験型有機農業パークマネジメント）：[メーリングリストの公開設定の誤りによる個人情報の漏えいについて](https://toshino.ces-net.jp/pg6353142.html)

> **重要な注意・利用境界（必ず確認してください）**
>
> - 本教材は株式会社志庵（Jusnity）が作成した**非公式の架空データ教材**です。東京都足立区、足立区都市農業公園の指定管理者およびその構成団体と提携・認定・公式の関係にはありません。
> - 公式発表に記載がない点（ML に使っていたサービス・製品の名前、自前のサーバーか外部サービスか、誤っていた設定項目の中身、初期設定のままだったか、気づかなかった理由、アクセスの記録の有無）は推測せず、再現していません。アプリ・画面・API・テーブルの設計はすべて教材用に創作した最小構成です。
> - 登場する人物・連絡先・写真・名簿はすべて架空です（`@example.invalid`、`090-0000-00xx`、東京都サンプル区）。実在する個人情報や認証情報を投入しないでください。
> - 第三者が管理するシステム（実在の ML サービスや保管庫を含む）へ検証スクリプトや特殊なリクエストを実行しないでください。
> - 教材用のデモ資格情報（固定トークン・固定 DB パスワード）を含む意図的に脆弱性のある環境です。インターネットへ公開したり、本番・社内システムへ流用したりしないでください。
> - **隔離条件**：共有ネットワークに接続された端末で実行する場合は **Docker Engine 28.0.0 以降**を推奨します（28.0.0 未満では `127.0.0.1` に出したポートへ同じ L2 セグメントの他端末から届く場合があるため、旧版では隔離された演習環境でのみ実行してください）。`main` は認証なしの GET で架空の個人情報を返すため、起動中は不審な外部サイトをブラウザで閲覧しないでください。演習を終えたら必ず `docker compose down -v` でコンテナとボリュームを削除してください。

## ブランチ構成（演習用）

| ブランチ | 中身 | 用途 |
|---|---|---|
| `main` | **脆弱性のある構成のみ** ＋ `scripts/reproduce.sh` | 問題の再現と、人または AI エージェントによる多層修正の練習（解答なし） |
| `solution`（現在） | **多層修正済みの構成** ＋ `scripts/verify_fixed.sh` | 修正後の答え合わせ用 |

## 構成図（`main` ブランチ）

```text
[ブラウザ / curl]
   │  127.0.0.1:22000（LAB_PORT で変更可）
   ▼
[gateway: Nginx :8080] ──▶ [api: FastAPI :8000（ホストには出さない）] ──▶ [db: PostgreSQL（lab_ml_archive）]
                               │
                               ├ /archive/{slug}、/api/lists/{slug}/posts[/{id}]、/api/lists/{slug}/attachments/{id}
                               │    ・問題1：内部 ML park-staff の保管庫が visibility=public（ログインなしで読める）。新しい ML の初期値も public
                               │    ・問題2：members の ML でもログインの有無しか見ず、参加者名簿（ml_members）と照らし合わせない。
                               │            投稿・添付が URL の ML に属するかも確かめない（公開 ML の URL で内部 ML の添付が読める）
                               │    ・問題4：閲覧（許可・拒否とも）を archive_access_logs に記録しない
                               └ /admin/api/config-audit（管理者）
                                    ・問題3：点検項目が「誰でも参加登録できる設定」だけで、保管庫の公開範囲を点検しない
```

架空の利用者（トークンは教材用の固定値）：

| トークン | 利用者 | 参加している ML |
|---|---|---|
| `tok_admin_demo` | 運営 管理者（管理 API 用） | なし |
| `tok_staff_yamada` | 山田 太郎（スタッフ） | `park-staff` |
| `tok_staff_sato` | 佐藤 花子（スタッフ） | `park-staff`、`park-board` |
| `tok_volunteer_suzuki` | 鈴木 一郎（ボランティア登録。内部 ML の参加者ではない） | なし |

| ML（slug） | 誰向け（audience） | 保管庫の公開範囲（visibility）の `main` の値 | 中身 |
|---|---|---|---|
| `park-staff` | internal（スタッフ向け） | **public（誤り）** | イベント参加者の連絡先（投稿101）、顔が判別できる集合写真（投稿102・添付201） |
| `park-board` | internal（運営会議） | members | 実習生の受け入れ予定と名簿（投稿103・添付202） |
| `park-news` | public（外向けのお知らせ） | public（意図どおり） | 収穫体験のお知らせ（投稿104・添付203。個人情報なし） |

## 修正内容（`solution` ブランチ）

| 層 | `main` の問題 | `solution` の修正 | `verify_fixed.sh` で確かめること |
|---|---|---|---|
| 1. 構成層（公開設定） | 内部 ML `park-staff` の保管庫が `public`。新しい ML の初期値も `public` | `park-staff` を `members` に。`ml_lists.visibility` の既定値と、公開範囲を指定しない作成 API の初期値を `members` に。想定外の値は参加者だけの扱い（安全側） | 管理 API と DB で `park-staff`・`park-board`＝`members`、`park-news`＝`public`、列の既定値＝`members`、作成 API の初期値＝`members`、未知の値は `422`。未ログインは保管庫の6つの経路で `401`。正常系として `park-news` の一覧・保管庫ページ・投稿1件（`/posts/104`）・添付はログインなしで `200` |
| 2. 権限層（名簿照合） | `members` の ML でもログインの有無しか見ない。投稿・添付が URL の ML に属するかを見ない | `ml_members` と照らし合わせ、参加者でなければ `403`。投稿・添付は URL の ML に属するものだけを返し、ほかは `404` | 参加者による7件の閲覧（一覧・投稿1件・添付・保管庫ページ。投稿1件は `park-staff` の `101` と `park-board` の `103`）と、外向けの `park-news` を参加者でない利用者が読む1件の計8件が `200`。参加者でない9件（ボランティア・別 ML のスタッフ・管理者）が `403`。別の ML の番号や存在しない ML の8件が `404`。不正なトークンは `401`。拒否の応答に架空の個人情報が含まれない |
| 3. 運用層（設定点検） | 点検 API が「誰でも参加登録できる設定」しか見ず、保管庫の公開範囲を点検しない | 内部 ML ごとに、閲覧と同じ判定（`check_read_access`）でログインなしに読めるかを確かめ、読めれば `internal_archive_readable_without_login` として挙げる | 点検 API は管理者だけ（未ログイン `401`・一般 `403`）。修正後の設定では `findings` が空。検査のたびに名前を変えた内部 ML を DB で `public` にすると、その ML だけが挙がり、外向けの `park-news` は挙がらない。`members` に戻すと空に戻る |
| 4. 記録層（閲覧の記録。教材用に足した関連対策） | 閲覧を記録しない | 保管庫の4つの経路の閲覧を、許可・拒否（未ログイン・名簿外・存在しない番号）とも `archive_access_logs` に記録。本文・添付の中身・トークンは記録しない | 7件の閲覧（拒否4件・許可3件）が、利用者・ML・対象・判定・HTTP 状態の順に1対1で記録され、記録に個人情報やトークンが含まれない |

教材の範囲（実装していないこと）：

- 設定点検は呼び出した時点の点検です。定期実行（cron など）の仕組みは入れていません。実際の運用では、定期実行と結果の確認先を決めておく必要があります。
- 閲覧の記録はアプリが書き込むだけで、改ざん防止や保存期間の管理は実装していません。アプリの DB ロール `lab_app` は `archive_access_logs` に `INSERT` だけができ、読み出し・更新・削除はできません（ほかの表は `SELECT`、`ml_lists` は `SELECT` と `INSERT`）。
- 外向けの ML（`park-news`）に個人情報を載せない運用や、写真・動画を ML に流さないルールは、コードでは強制していません。

## 公式発表の事実と教材用に創作した実装の境界

| 公式発表（2026年8月24日）で確認できる事実 | 教材用に創作した実装（実際のシステムの推定・特定ではありません） |
|---|---|
| 指定管理者が業務で使用している ML の公開設定の誤りにより、50名分の個人情報の漏えいが発覚した。指定管理者が「公園スタッフ向けＭＬに投稿された内容がインターネット上で閲覧可能な状態となっていることを確認」した（区の発表） | 架空の ML 保管庫アプリで、スタッフ向けの内部 ML `park-staff` の保管庫の公開範囲 `visibility` が `public` になっており、ログインしていない人が投稿一覧・本文・添付を読める構成（問題1） |
| 閲覧可能な状態だった期間は令和3年4月24日から令和8年8月5日まで。内容はメール1,356件。確認された個人情報は50名分（氏名・電話番号・住所・Emailアドレスのいずれか32名、動画内で顔が判別できる3名、写真で顔が判別できる15名） | 架空の投稿4件・添付3件（連絡先、集合写真、実習生名簿を文字で表した架空データ）。件数・期間は再現していない |
| 公園スタッフ向けの ML の投稿が外部から見えた（区の発表） | 教材として足した関連の論点：`members` の ML でもログインの有無しか見ず参加者名簿と照らし合わせない、投稿・添付が URL の ML に属するかを確かめない構成（問題2）。どの設定項目をどう誤ったかは公表されていない |
| 2026年8月4日に区の「おしえてメール」へ匿名の投稿があり、8月5日に区の担当が確認して指定管理者へ確認を指示し、指定管理者が閲覧可能な状態を確認して、設定を変更して外部から閲覧できないようにした。区は ML 利用時のルール作成及びチェック体制の構築などを指定管理者に申し入れ、指定管理者の個人情報管理チェックリストに ML 利用時のチェック項目を追加するとしている | 管理者用の設定点検 API `/admin/api/config-audit` が「誰でも参加登録できる設定」しか点検せず、保管庫の公開範囲が点検項目に入っていない構成（問題3）。約5年間気づかなかった理由は公表されていない |
| アクセスの記録の有無、第三者が実際に閲覧したかどうかは公表されていない（区の重要なお知らせは「閲覧された可能性がある個人情報」と書いている） | 教材用に足した関連対策：保管庫の閲覧を `archive_access_logs` に記録しない構成（問題4）。公開状態だった間に外から読まれたかを後で確かめられるようにする演習 |
| （公表されていない） | 新しく作った ML の公開範囲の初期値が `public`（CWE-1188 の考え方を使った教材用の関連対策。本件で初期設定のままだったかは公表されていない） |

## 必要環境

- **OS / シェル**：macOS / Linux（Windows の場合は WSL2）
- **Docker / Docker Compose v2**：Docker Engine 28.0.0 以降を推奨（`docker version --format '{{.Server.Version}}'` で確認）
- **コマンド**：`bash`、`python3`（3.8 以降。標準ライブラリのみ使用）
- **ポート変更**：環境変数 `LAB_PORT`（既定 `22000`）で変更できます。`.env` ではなくシェルの環境変数で Compose とスクリプトの両方に渡してください。

## 演習の手順

### 1. 脆弱性のある構成を起動して問題を再現する（`main` ブランチ）

```bash
git checkout main
docker compose up -d --build
./scripts/reproduce.sh
```

`reproduce.sh` は `/ready` の応答でこのラボの識別子（`jusnity-ml-archive-lab`）を確かめてから、4つの問題を1件ずつ HTTP の状態と中身で確かめます。期待どおりでない項目が1つでもあれば終了コード 1 で止まり、すべて再現できたときだけ `ALL VULNERABILITY REPRODUCTION CHECKS PASSED` を出します。

### 2. 4つの観点を修正する

1. **構成層（公開設定）**：内部 ML `park-staff` の保管庫の公開範囲を `members` にし、新しく作る ML の公開範囲の初期値（`db/init.sql` の列の既定値と、公開範囲を指定しない作成 API）を `members` にすること。外向けの `park-news` はログインなしで読めるままにすること。
2. **権限層（名簿照合）**：`members` の ML の保管庫（`/archive/{slug}`、投稿一覧・投稿・添付の API）は、ログインしていなければ `401`、その ML の参加者名簿（`ml_members`）に入っていなければ `403` で拒否すること。投稿・添付は URL の ML に属するものだけを返し、別の ML のものは `404` にすること。
3. **運用層（設定点検）**：`/admin/api/config-audit` の点検項目に「内部向け（`audience='internal'`）の ML の保管庫をログインなしで読めないか」を加え、該当する ML を `findings` に slug つきで挙げること。外向けの ML は挙げないこと。
4. **記録層（閲覧の記録）**：保管庫の閲覧（許可・拒否の両方。未ログインを含む）を、本文・添付の中身・トークンを含めずに `archive_access_logs` に記録すること。

### 2-2. 自分の修正を確かめる

- **DB を作り直す**：`db/init.sql` は DB のボリュームが空のときにだけ読み込まれます。`init.sql` を直したら、`docker compose down -v` でボリュームを消してから `docker compose up -d --build` で起動し直してください（`up -d --build` だけでは、`park-staff` が `public` のままの古い DB が残ります）。
- **再現スクリプトが落ちることを見る**：`./scripts/reproduce.sh` を当て直し、`FAIL` で終了コード 1 になることを確かめます。ただし `reproduce.sh` は最初に期待と違った項目で止まるため、落ちただけでは4層すべてが直ったとは言えません。
- **層ごとに確かめる**：下の表のコマンドで、層ごとに期待どおりかを確かめてください。先に次を実行しておくと、表のコマンドをそのまま使えます（`code` は HTTP の状態コードだけを出す関数です）。

```bash
P=${LAB_PORT:-22000}
code() { curl -s -o /dev/null -w '%{http_code}\n' "$@"; }
```

| 層 | コマンド（例） | 修正後に期待する結果 |
|---|---|---|
| 1. 構成層 | `code http://127.0.0.1:$P/api/lists/park-staff/posts` | `401`（`park-news` は `200` のまま） |
| 1. 構成層 | `docker compose exec -T db psql -U postgres -d lab_ml_archive -tAc "SELECT column_default FROM information_schema.columns WHERE table_name='ml_lists' AND column_name='visibility'"` | `'members'::text` |
| 1. 構成層 | `curl -s -X POST -H 'Authorization: Bearer tok_admin_demo' -H 'Content-Type: application/json' -d '{"slug":"my-test-'$RANDOM'","title":"確認用","audience":"internal"}' http://127.0.0.1:$P/admin/api/lists` | 応答の `visibility` が `members`（slug は実行のたびに変わる。同じ slug で作り直すと `409` になり、応答に `visibility` は出ない） |
| 2. 権限層 | `code -H 'Authorization: Bearer tok_volunteer_suzuki' http://127.0.0.1:$P/api/lists/park-board/posts` | `403`（`tok_staff_sato` なら `200`） |
| 2. 権限層 | `code http://127.0.0.1:$P/api/lists/park-news/attachments/202` | `404`（`park-news` の添付 `203` は `200`） |
| 3. 運用層 | `curl -s -H 'Authorization: Bearer tok_admin_demo' http://127.0.0.1:$P/admin/api/config-audit` | 修正後の設定では `findings` が空。DB で内部 ML を1つ `public` に戻すと、その ML だけが挙がる（`reproduce.sh` を流したあとは、それが作った内部向けで `public` の `lab-repro-*` が DB に残り `findings` に挙がるため、上の手順の `docker compose down -v` で DB を作り直してから確かめる） |
| 4. 記録層 | 上の閲覧のあとに `docker compose exec -T db psql -U postgres -d lab_ml_archive -c "SELECT actor_account_id, list_slug, target_ref, decision, status_code FROM archive_access_logs ORDER BY log_id DESC LIMIT 10"` | 許可と拒否の行があり、未ログインの拒否は `actor_account_id` が空（NULL）。本文・添付の中身・トークンは入っていない |

`solution` ブランチの `scripts/verify_fixed.sh` は**模範解答の答え合わせ専用**です。`/ready` の `variant`（`hardened-solution`）、エラー本文、記録の `decision` の語を模範解答と一字一句同じで求めるため、自分の修正に当てると、正しく直せていても落ちます。自分の修正は上の手順で確かめてください。

### 3. 停止・ブランチ切り替え・答え合わせ

`main` と `solution` は Compose のプロジェクト名を分けています（`jusnity-lab-d111-main` / `jusnity-lab-d111-solution`）。**ブランチを切り替える前に、必ず今のブランチ側で `docker compose down -v` を実行**してポートとボリュームを解放してください。`main` で修正したファイルが未コミットのままだと、git が `solution` への切り替えを止めます。先に自分のブランチを作ってコミットする（`git switch -c my-fix && git commit -am "my fix"`）か、`git stash` で退避してから切り替えてください。

```bash
docker compose down -v
git checkout solution
docker compose up -d --build
./scripts/verify_fixed.sh
docker compose down -v
```

`verify_fixed.sh` は `/ready` で識別子と `variant`（`hardened-solution`）を確かめてから、上の表の4層を別々に確かめます（層ごとの主な修正を1つ戻すと、その層の検査で落ちます。ただし作成 API の初期値だけを戻した場合は、DB の列の既定値 `members` が補うため、この検査では検知されません）。HTTP の状態・エラー本文・応答の中身・DB の値を1件ずつ比べ、接続できない・`docker compose exec` が失敗した、などの実行エラーも不合格として終了コード 1 で止まります。すべて通ったときだけ `ALL FIXED VERIFICATION CHECKS PASSED` を出します。

[4] の記録層の検査は、検査中に増えた `archive_access_logs` の行を件数・順番まで期待値と完全一致で比べます。`verify_fixed.sh` の実行中にブラウザや `curl` で保管庫を開くと記録の行が増えて落ちるため、実行中はほかの閲覧をしないでください（落ちた場合は、そのまま `./scripts/verify_fixed.sh` を実行し直せば通ります）。

## 関連リンク（Jusnity）

- 解説記事：[https://jusnity.shian.space/blog/mailing-list-visibility-lab-adachi/](https://jusnity.shian.space/blog/mailing-list-visibility-lab-adachi/)
- 実践演習の例題：[Jusnity の例題一覧](https://jusnity.shian.space/drills/)
- 法人研修・相談：[お問い合わせ](https://jusnity.shian.space/contact/)

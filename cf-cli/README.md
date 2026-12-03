# cft — Cloudflare API の実行可能なリファレンス実装

`cft` は Cloudflare の読み取り調査用 CLI であると同時に、**Cloudflare API の実行可能な
リファレンス実装（開発・調査・検証基盤）** として扱う。Worker / Terraform / 運用手順を
書く前に、`cft` で実際の API を叩き、同じコマンドの `--debug` で正確なリクエスト仕様を
取得できる状態を保つ。

利用者向けのコマンド例はリポジトリ直下の [README.md](../README.md) を参照。
本ファイルは設計仕様と、コマンドを追加・変更する開発者向けの受入基準を定める。

## 1. 位置づけ

```text
cft（本ディレクトリ）
  検証済みの Cloudflare API 呼び出しを、短いコマンドと再現可能なリクエスト表示で提供する

本番コード（Worker / Terraform / script）
  検証済みの API 仕様、または Cloudflare Native Binding を直接使う
  cft を実行時に呼ばない（cft は開発・調査・検証のための道具）
```

- `cft` は調査に必要な情報を取得し、必要最小限に整形して返す。調査手順全体や
  ワークフローは skill / runbook の責務とする。
- `cft` の出力形式・引数は、skill から安定して呼べることを優先する。
- `cft` に無い API が必要になった場合は、ad-hoc な curl を skill に埋め込まず、
  本ディレクトリへサブコマンドとして追加する（§7）。

## 2. help を正本とする

- 各コマンドの `help`（`cft <cmd> help`、グループは引数なしでも help）を、
  その時点の CLI 仕様の**正本**とする。
- `help` には少なくとも次を書く: 用途、HTTP method と path、オプション、出力列、
  必要権限、`--debug` の挙動、代表例。
- skill / README / 社内ドキュメントは引数の詳細を重複管理しない。
  詳細は `cft <cmd> help` を参照し、skill 側は「どのコマンドをどの順で使うか」に絞る。

## 3. 通常実行と `--debug`

### 通常実行（API 動作の検証）

- read-only コマンドは実際に Cloudflare API を呼び、結果を整形して返す。
  これにより「この method / path / query / body で API が動く」ことを実測できる。
- 変更系コマンドは、原則として既定でリクエストを表示するだけ（dry-run）にし、
  実行は明示フラグ（例: `reuse update --write`）に限る。
- API エラー（権限不足・entitlement 外）と空結果（0 件）は区別して表示する。

### `--debug`（リクエスト仕様の取得）

- `--debug` はグローバルオプション。コマンドの前後・階層途中のどこでも有効
  （実装は `bin/cft` が任意位置の `--debug` を剥がし `CLOUD_CLI_DEBUG=1` を設定する）。
- `--debug` は**対象 API を実行しない**（dry-run）。代わりに、実行予定のリクエストを
  再現可能な形で stderr に出力する:
  - HTTP method と**解決済み URL**（`{account_id}` 等のプレースホルダを残さない）
  - query string
  - `Content-Type` などのヘッダ
  - body（JSON / text。機密値はマスク）
  - `curl` でそのまま再現できる形（Authorization は環境変数参照のまま）
- stdout / `--json` の出力は汚染しない（診断情報はすべて stderr）。
- 存在しないコマンド（架空の `cf curl` 等）を表示しない。表示するのは実際に送る
  `curl` と URL のみ。

#### cf CLI 委譲コマンドの扱い

`tunnel` / `route` / `user` / `device` / `application` / `gateway list` は公式 `cf` CLI に
委譲している。`cf` の内部 REST は非公開で安定しないため、REST を推測して表示しない。

- `--debug` は実際に実行する `cf ...` の引数をそのまま表示する（`cf` コマンド自体が再現形）
- method / URL / body は表示しない。REST の詳細が必要な場合は `cf` の help を参照する
- 架空の `cf curl` や、`cf` が内部で呼ぶ URL を推測して表示してはならない
- REST を直接叩くコマンド（`api` / `reuse` / `r2` / `workers` / `logpush` / `d1` /
  `analytics`）は、従来どおり curl 形式で method・URL・query・Content-Type・body を表示する

### 読み取り例外（Account ID・名前解決）

`--debug` でも、リクエストの組み立てに必要な**読み取り専用の解決**だけは実行する。

- 例: `GET /accounts` による Account ID 解決、D1 データベース名 → ID 解決、
  Zero Trust List 名 → ID 解決、`reuse update` の現在値取得（body 構築のため）。
- 解決結果は表示 URL に反映する（プレースホルダを出さない）。
- 解決のための読み取りは状態を変更しない。**変更系 API は `--debug` で絶対に実行しない。**
- 解決できない場合のみ `{account_id}` 等のプレースホルダを表示する。

## 4. 共通リクエスト生成（実装規則）

通常実行と `--debug` は、同じ関数でリクエストを組み立てる。表示用に別経路で
URL / body を組み立て直してはならない。

```text
cf_req_build METHOD PATH [BODY] [CONTENT_TYPE]   # CF_REQ_* を構築
  ├─ cf_req_print    … 再現可能な curl として stderr へ表示
  └─ cf_req_exec     … 同じ CF_REQ_* で送信

cf_rest_call      … build → debug なら print + exit → exec（1 リクエスト）
cf_rest_dry_run   … build → debug なら print + exit → 通常は何もしない
cf_rest_preview   … build → debug なら print（exit しない。複数リクエスト表示用）
cf_rest_fetch     … debug でも実行する解決用の読み取り
cf_graphql_call   … GraphQL も同じ builder を使う
```

- 値（URL・body・Content-Type）は build した `CF_REQ_*` を唯一の正とする。
- `cf_rest_dry_run` は**トップレベル**で呼ぶ。`$(...)` の中の `exit` は親に伝わらないため、
  コマンド置換の内側で dry-run を完結させない。
- 1 コマンドが複数 API を呼ぶ場合は、`cf_rest_preview` を並べて最後に `cf_debug_stop`
  （または `cf_rest_dry_run`）で終了する。
- 新規コマンドは `cf-cli/commands/_lib/cf.sh` のこれらの関数を再利用し、
  独自の `curl` 組み立てを書かない。

## 5. 秘密情報の扱い

- `Authorization` / API token / secret / password / API key は、表示・出力しない。
  - `--debug` の `Authorization` は `Bearer ${CLOUDFLARE_API_TOKEN}` の参照のまま出す。
  - body は `cf_redact_stream` でキー名ベースにマスクする（`token` / `secret` /
    `password` / `api_key` / `private_key` / `authorization`）。
  - `logpush` の `destination_conf` に含まれる `access-key-id` / `secret-access-key` は
    一覧・詳細・`--json` のすべてで常時マスクする。
  - `workers get` の `secret_text` binding の値は表・`--json` の両方で出さない。
- 機密値の取得が必要な操作（例: token 値）は、明示的な `get` でのみ扱い、
  一覧・詳細・ログには残さない。

## 6. 実測と fixture の区別

テストと検証では、どこまで実環境で確認したかを区別して扱う。

| 区分 | 対象 | 方法 |
|---|---|---|
| 読み取り実測 | `ls` / `show` / `get` / `objects` など | 実環境（direnv の Cloudflare 認証）で通常実行し、同じコマンドの `--debug` とリクエストが一致することを確認 |
| 変更系 | `reuse update --write` など | 実環境では実行しない。fixture / stub / `--debug` / dry-run のみで検証 |
| 回帰 | 全コマンド | `cf-cli/tests/run_tests.sh`（stub `curl` + fixture） |

- 変更系のテストで実データを書き換えない。専用のテスト用リソースが明示されていない限り、
  実環境の変更 API は呼ばない。
- 実測で判明した API の癖（`?dataset=` が無視される、GraphQL の `datetime_geq` 必須、
  R2 の cursor pagination 等）は help / 実装コメントに残す。

## 7. 不足 API の追加

- Worker / Terraform / 運用手順で必要になった API が `cft` に無い場合は、
  既存の命名・認証・出力・エラー処理を再利用してサブコマンドを追加する。
- 同じ API を別名で重複実装しない。汎用 `api` コマンドの焼き直しもしない
  （`api` は任意パスの最終手段であり、定型操作は専用サブコマンドに寄せる）。
- API 仕様が不明な場合は、公式ドキュメント・既存ソース・実測で確認する。
  推測で path / body を実装しない。
- 破壊的・高リスク操作は `cft` から実行しない（実行予定コマンドの表示に留める）。

### Worker が使う API と `cft` の対応（例）

| 用途 | API / Binding | cft |
|---|---|---|
| Zero Trust List 項目の取得 | `GET /accounts/{id}/gateway/lists/{list_id}/items` | `cft reuse items NAME` |
| Zero Trust List の置換 | `PUT /accounts/{id}/gateway/lists/{id}` | `cft reuse update NAME --item ... [--write]` |
| D1 の参照・操作 | D1 Native Binding / REST | `cft d1 ...`（Binding と同等の調査・操作） |
| R2 の棚卸し | R2 Native Binding / REST | `cft r2 buckets|bucket|objects`（中身は取得しない） |
| R2 object の実体取得 | R2 の S3 API / Worker binding | **対象外**（`cft` では扱わない） |
| Logpush ジョブ | `GET /accounts/{id}/logpush/jobs` | `cft logpush jobs|job` |
| Worker 設定・cron・deploy | `GET /accounts/{id}/workers/scripts/...` | `cft workers get|cron|deployments|versions` |
| Worker 実行ログ | Observability telemetry query | `cft workers logs NAME` |
| Worker 呼び出し集計 | GraphQL `workersInvocationsAdaptive` | `cft workers metrics NAME` |

Slack API は `cft` の対象外（`slackt` / 各 skill の責務）。

R2 object の実体（gzip 展開後の本文）が必要な場合は、R2 の S3 API
（`aws s3 --endpoint-url https://<account>.r2.cloudflarestorage.com ...`）または
Worker の R2 binding を使う。`cft r2` に `get` / `--gunzip` は追加しない
（R2 の S3 認証情報の取扱いが別問題になるため）。

## 8. 新規コマンドの受入基準

追加・変更時は次を満たすこと。

- [ ] `help` が日本語で、用途・method/path・オプション・出力・権限・例を含む
- [ ] 認証は既存どおり `CLOUDFLARE_API_TOKEN`（REST）または `cf` CLI に委譲する。
      認証情報を保存・表示しない
- [ ] リクエストは `cf_req_build` 系で組み立て、通常実行と `--debug` が同じ値を使う
- [ ] `--debug` は対象 API を実行せず、method・解決済み URL・query・Content-Type・body を
      stderr に出す。stdout は空のまま
- [ ] 名前解決などの読み取り例外は、変更を伴わないものに限定する
- [ ] 出力は列・フィールドが安定し、`--json` / `--csv` は既存コマンドの慣習に合わせる
- [ ] API エラーと空結果を区別して表示する
- [ ] 秘密値は一覧・詳細・`--json`・`--debug` のいずれにも出さない
- [ ] `bash -n` で構文チェックが通る
- [ ] `cf-cli/tests/fixtures/` に fixture、`cf-cli/tests/stub/curl` に応答、
      `cf-cli/tests/run_tests.sh` に通常実行・`--debug`・機密マスク・pagination の
      テストを追加し、全件 pass する
- [ ] ユーザー向けの使い方はルート `README.md`、仕様は本ファイルに反映する

## 9. テスト

```bash
bash cf-cli/tests/run_tests.sh     # stub + fixture による回帰テスト
```

- fixture は実 API のレスポンス形状（envelope / `result_info` / GraphQL の `data`）を
  再現する。実際の API 形状を確認せずに fixture を作らない。
- 各テストは最低限、次を確認する:
  - 通常実行の主要フィールド
  - `--debug` の method / URL / body（対象 API を実行していないこと）
  - 秘密値が出力に含まれないこと
  - pagination（cursor / `is_truncated`）の案内

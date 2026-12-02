#!/usr/bin/env bash
# Shared helpers for Cloudflare D1 REST API (cft d1 / gateway sessions import)。
# cf.sh を source した後に本ファイルを source する。
# データベース選択は環境変数または名前解決に委ね、ソースへ ID をハードコードしない。

# D1 REST API の必要権限: API token に Account -> D1 -> Edit
# (query 実行を含む)。Read のみのトークンでは query が 403 になる。

# d1_debug_exit は廃止。--debug は cf_rest_dry_run をトップレベルで呼ぶ
# (通常実行と同じ cf_req_build の値を使う)。

# d1_api_error <json> : API エラーレスポンスを stderr に診断出力する。
# errors が配列 (オブジェクト配列) / 文字列 / オブジェクトのどれでも壊れない。
# JSON でないレスポンス (HTML エラー画面等) は生本文を先頭 300 文字で出す。
d1_api_error() {
  local out=$1
  if ! jq -e . >/dev/null 2>&1 <<<"$out"; then
    echo "api error: non-JSON response (${#out} bytes):" >&2
    printf '%s\n' "${out:0:300}" >&2
    return 0
  fi
  jq -r '(.errors // .) |
    (if type == "array" then .[] else . end) |
    (if type == "object" then "api error: \(.code // "") \(.message // .value // "")"
     else "api error: \(tostring)" end)' <<<"$out" >&2 2>/dev/null || \
    printf '%s\n' "${out:0:300}" >&2
}

# d1_database_id [NAME] : データベース ID を解決する。
#   優先順位: 第1引数 / CFT_D1_DATABASE_ID (UUID) / CFT_D1_DATABASE (名前)。
#   名前は GET /accounts/{id}/d1/database から完全一致で解決する。
d1_database_id() {
  local name="${1:-${CFT_D1_DATABASE:-}}"
  if [[ -z "$name" && -n "${CFT_D1_DATABASE_ID:-}" ]]; then
    printf '%s\n' "$CFT_D1_DATABASE_ID"
    return 0
  fi
  if [[ -z "$name" ]]; then
    echo "no D1 database specified: pass NAME, or set CFT_D1_DATABASE (name) / CFT_D1_DATABASE_ID (uuid)" >&2
    return 1
  fi
  # UUID として渡された場合はそのまま採用
  if [[ "$name" =~ ^[0-9a-fA-F-]{32,36}$ ]]; then
    printf '%s\n' "$name"
    return 0
  fi
  local acct json
  acct="$(cf_account_id)" || return 1
  json="$(cf_rest_fetch "accounts/$acct/d1/database?per_page=50")" || return 1
  if ! jq -e '.success == true' >/dev/null 2>&1 <<<"$json"; then
    d1_api_error "$json"
    return 1
  fi
  local id count
  id="$(jq -r --arg n "$name" '(.result // [])[] | select(.name == $n) | .uuid' <<<"$json" | head -1)"
  count="$(jq -r --arg n "$name" '[(.result // [])[] | select(.name == $n)] | length' <<<"$json")"
  if [[ -z "$id" || "$count" -eq 0 ]]; then
    echo "no D1 database: $name (see: cft d1 list)" >&2
    return 1
  fi
  printf '%s\n' "$id"
}

# d1_query_request <db-id> <sql> [params-json-array] : 実行予定リクエストを組み立てる。
# 通常実行 (d1_query / d1_exec) と --debug (cf_rest_dry_run) で同じ値を使う。
# 結果は D1_REQ_PATH / D1_REQ_BODY に入る。
d1_query_request() {
  local db=$1 sql=$2 params="${3:-[]}"
  local acct
  acct="$(cf_account_id)" || return 1
  D1_REQ_PATH="accounts/$acct/d1/database/$db/query"
  D1_REQ_BODY="$(jq -n --arg s "$sql" --argjson p "$params" '{sql: $s, params: $p}')"
}

# d1_query <db-id> <sql> [params-json-array] : D1 query API を実行し rows (JSON 配列) を返す。
# エラー時は stderr に診断を出し rc 1。空結果は rc 0 で [] を返す（区別可能）。
d1_query() {
  local db=$1 sql=$2 params="${3:-[]}"
  local out
  d1_query_request "$db" "$sql" "$params" || return 1
  out="$(cf_rest_post "$D1_REQ_PATH" "$D1_REQ_BODY")" || return 1
  if ! jq -e 'type == "object"' >/dev/null 2>&1 <<<"$out"; then
    echo "unexpected response from D1 query API:" >&2
    d1_api_error "$out"
    return 1
  fi
  if jq -e '.success == false' >/dev/null 2>&1 <<<"$out"; then
    d1_api_error "$out"
    return 1
  fi
  # 複数文の場合 results が配列。1 文想定なので先頭の results を返す。
  jq -c '(.result // [])[0].results // []' <<<"$out"
}

# d1_exec <db-id> <sql> : D1 query API で書き込み系 SQL を実行する（結果はstderrに要約）。
d1_exec() {
  local db=$1 sql=$2
  local out n
  d1_query_request "$db" "$sql" || return 1
  out="$(cf_rest_post "$D1_REQ_PATH" "$D1_REQ_BODY")" || return 1
  if ! jq -e '.success == true' >/dev/null 2>&1 <<<"$out"; then
    d1_api_error "$out"
    return 1
  fi
  n="$(jq -r '(.result // [])[0].meta.changes // 0' <<<"$out")"
  echo "ok (changes: $n)" >&2
}

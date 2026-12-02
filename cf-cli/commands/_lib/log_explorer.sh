#!/usr/bin/env bash
# Shared helpers for Log Explorer (SQL API) / Analytics (GraphQL) queries.
# cf.sh を source した後に本ファイルを source する。
# 読み取り専用。設定変更系の操作は含まない。

LE_API_BASE_ACCOUNT_PREFIX="accounts"

# ---------------------------------------------------------------------------
# データセットメタデータ
# ---------------------------------------------------------------------------

# 静的 fallback: timestamp フィールド (docs/observability.md 2026-11-27 実測)。
# 動的には available API (.timestamp_field) を優先する。
LE_STATIC_TIME_FIELDS="gateway_dns:datetime gateway_http:datetime gateway_network:datetime zero_trust_network_sessions:sessionendtime access_requests:createdat device_posture_results:timestamp casb_findings:detectedtimestamp audit_logs:when audit_logs_v2:actiontimestamp biso_user_actions:timestamp dns_firewall_logs:timestamp email_security_alerts:timestamp magic_ids_detections:timestamp network_analytics_logs:datetime sinkhole_http_logs:timestamp ipsec_logs:timestamp dex_device_state_events:timestamp dex_application_tests:timestamp warp_toggle_changes:timestamp warp_config_changes:timestamp magic_bgp_logs:eventtimestamp http_requests:edgeendtimestamp firewall_events:datetime dns_logs:timestamp nel_reports:timestamp page_shield_events:timestamp spectrum_events:timestamp zaraz_events:timestampstart"

# available 一覧には出るが API が 400 unsupported dataset を返すデータセット
# （現契約の entitlement 外。log_explorer.tf / docs/observability.md 参照）
LE_UNSUPPORTED_DATASETS=" http_requests firewall_events dns_logs nel_reports page_shield_events spectrum_events zaraz_events "

le_cache_dir() {
  printf '%s\n' "${CFT_CACHE_DIR:-${XDG_CACHE_HOME:-$HOME/.cache}/cft}"
}

# le_cached <file> <ttl_seconds> <fetch_fn> : キャッシュ付きで JSON を取得。
# fetch_fn は stdout に JSON を出力する関数。取得失敗時は stderr に警告し rc 1。
le_cached() {
  local file=$1 ttl=$2 fetch=$3
  local cache_file="$(le_cache_dir)/$file"
  if [[ -s "$cache_file" ]]; then
    local age
    age=$(( $(date +%s) - $(stat -c %Y "$cache_file" 2>/dev/null || echo 0) ))
    if [[ "$age" -lt "$ttl" ]]; then
      cat "$cache_file"
      return 0
    fi
  fi
  local json
  if ! json=$("$fetch"); then
    # 古いキャッシュがあれば使う
    if [[ -s "$cache_file" ]]; then
      cat "$cache_file"
      return 0
    fi
    return 1
  fi
  mkdir -p "$(le_cache_dir)" 2>/dev/null || true
  printf '%s\n' "$json" > "$cache_file" 2>/dev/null || true
  printf '%s\n' "$json"
}

le_fetch_available() {
  local acct
  acct="$(cf_account_id 2>/dev/null)" || return 1
  local out
  out="$(cf_rest_get "accounts/$acct/logs/explorer/datasets/available")" || return 1
  if ! jq -e '.success == true' >/dev/null 2>&1 <<<"$out"; then
    jq -r '.errors[]? | "api error: \(.code // "") \(.message // "")"' <<<"$out" >&2 || true
    return 1
  fi
  printf '%s\n' "$out"
}

le_fetch_configured() {
  local acct
  acct="$(cf_account_id 2>/dev/null)" || return 1
  local out
  out="$(cf_rest_get "accounts/$acct/logs/explorer/datasets")" || return 1
  if ! jq -e '.success == true' >/dev/null 2>&1 <<<"$out"; then
    jq -r '.errors[]? | "api error: \(.code // "") \(.message // "")"' <<<"$out" >&2 || true
    return 1
  fi
  printf '%s\n' "$out"
}

# available データセット一覧（TTL 1h キャッシュ）。JSON envelope を返す。
le_available_json() {
  le_cached datasets_available.json 3600 le_fetch_available
}

# 有効化済みデータセット一覧（TTL 1h キャッシュ）。JSON envelope を返す。
le_configured_json() {
  le_cached datasets_configured.json 3600 le_fetch_configured
}

# le_dataset_state <name> : configured / unsupported / not_enabled / unknown を出力
le_dataset_state() {
  local ds=$1
  local conf avail
  conf="$(le_configured_json 2>/dev/null | jq -r --arg d "$ds" \
    '[(.result // [])[] | select(.dataset == $d)][0].enabled // empty' 2>/dev/null)"
  if [[ -n "$conf" ]]; then
    if [[ "$conf" == "true" ]]; then
      echo configured
    else
      echo disabled
    fi
    return 0
  fi
  if [[ "$LE_UNSUPPORTED_DATASETS" == *" $ds "* ]]; then
    echo unsupported
    return 0
  fi
  avail="$(le_available_json 2>/dev/null | jq -r --arg d "$ds" \
    '[(.result // [])[] | select(.dataset == $d)][0].dataset // empty' 2>/dev/null)"
  if [[ -n "$avail" ]]; then
    echo not_enabled
  else
    echo unknown
  fi
}

# le_check_dataset <name> : 照会可能なら rc 0。不可なら stderr に理由を出し rc 1。
le_check_dataset() {
  local ds=$1 state
  state="$(le_dataset_state "$ds")"
  case "$state" in
    configured)
      return 0
      ;;
    disabled)
      echo "dataset '$ds' is disabled (enable it in log_explorer.tf)" >&2
      return 1
      ;;
    unsupported)
      echo "dataset '$ds' is not entitled for Log Explorer in this account (unsupported dataset; see log_explorer.tf)" >&2
      return 1
      ;;
    not_enabled)
      echo "dataset '$ds' is available but not enabled (enable it in log_explorer.tf)" >&2
      return 1
      ;;
    *)
      echo "unknown dataset: $ds (see: cft logs datasets available)" >&2
      return 1
      ;;
  esac
}

# le_time_field <dataset> : timestamp フィールド名を出力（available API を優先）。
le_time_field() {
  local ds=$1 f
  f="$(le_available_json 2>/dev/null | jq -r --arg d "$ds" \
    '[(.result // [])[] | select(.dataset == $d)][0].timestamp_field // empty' 2>/dev/null)"
  if [[ -n "$f" ]]; then
    printf '%s\n' "$f"
    return 0
  fi
  # 静的 fallback
  for kv in $LE_STATIC_TIME_FIELDS; do
    if [[ "${kv%%:*}" == "$ds" ]]; then
      printf '%s\n' "${kv##*:}"
      return 0
    fi
  done
  return 1
}

# le_has_field <dataset> <field> : フィールドが schema に存在するか (case-insensitive)。
le_has_field() {
  local ds=$1 field=$2
  le_available_json 2>/dev/null | jq -e --arg d "$ds" --arg f "$field" \
    '[(.result // [])[] | select(.dataset == $d)][0].schema.properties
     | has($f) or any(keys[]; ascii_downcase == ($f | ascii_downcase))' >/dev/null 2>&1
}

# le_require_field <dataset> <field> <optname> : 存在しなければ stderr + rc 1。
le_require_field() {
  if ! le_has_field "$1" "$2"; then
    echo "dataset '$1' has no field '$2' (option $3). See: cft logs fields $1" >&2
    return 1
  fi
}

# ---------------------------------------------------------------------------
# オプション解析・検証
# ---------------------------------------------------------------------------

# le_require_int <value> <option_name>
le_require_int() {
  if ! [[ "$1" =~ ^[0-9]+$ ]]; then
    echo "$2 requires a non-negative integer (got: $1)" >&2
    return 1
  fi
}

# le_parse_common_opts "$@" : 共通オプションを解析しグローバル変数に設定する。
#   LE_HOURS (既定24) LE_LIMIT (既定50) LE_JSON LE_CSV LE_DETAIL LE_SUMMARY
#   LE_MIN_ERROR_RATE LE_FILTERS[] (--filter FIELD=VALUE)
# それ以外の引数は LE_ARGS[] に残す。未知オプションはエラー (rc 1)。
le_parse_common_opts() {
  LE_HOURS=24 LE_LIMIT=50 LE_JSON=0 LE_CSV=0 LE_DETAIL=0 LE_SUMMARY=0
  LE_MIN_ERROR_RATE="" LE_FILTERS=() LE_ARGS=()
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --hours)  [[ $# -ge 2 ]] || { echo "--hours requires a value" >&2; return 1; }
                le_require_int "$2" "--hours" || return 1; LE_HOURS="$2"; shift 2 ;;
      --limit)  [[ $# -ge 2 ]] || { echo "--limit requires a value" >&2; return 1; }
                le_require_int "$2" "--limit" || return 1; LE_LIMIT="$2"; shift 2 ;;
      --json)   LE_JSON=1; shift ;;
      --csv)    LE_CSV=1; shift ;;
      --detail) LE_DETAIL=1; shift ;;
      --summary) LE_SUMMARY=1; shift ;;
      --min-error-rate)
                [[ $# -ge 2 ]] || { echo "--min-error-rate requires a value" >&2; return 1; }
                [[ "$2" =~ ^[0-9]+(\.[0-9]+)?$ ]] || { echo "--min-error-rate requires a number (percent, got: $2)" >&2; return 1; }
                LE_MIN_ERROR_RATE="$2"; shift 2 ;;
      --filter)
                [[ $# -ge 2 ]] || { echo "--filter requires FIELD=VALUE" >&2; return 1; }
                [[ "$2" == *"="* ]] || { echo "--filter requires FIELD=VALUE (got: $2)" >&2; return 1; }
                LE_FILTERS+=("$2"); shift 2 ;;
      -*)       echo "unknown option: $1" >&2; return 1 ;;
      *)        LE_ARGS+=("$1"); shift ;;
    esac
  done
  return 0
}

# ---------------------------------------------------------------------------
# SQL
# ---------------------------------------------------------------------------

# le_sql_quote <value> : SQL 文字列リテラル用にシングルクォートをエスケープ。
le_sql_quote() {
  printf '%s' "$1" | sed "s/'/''/g"
}

# le_append_filters <sqlvar-name> <dataset> : LE_FILTERS を WHERE 句に追記。
# $1 は SQL 文字列を格納した変数名 (nameref)。rc 1 で未知フィールドを報告。
le_append_filters() {
  local __sql=$1 ds=$2 field value
  for fv in ${LE_FILTERS[@]+"${LE_FILTERS[@]}"}; do
    field="${fv%%=*}"
    value="${fv#*=}"
    le_require_field "$ds" "$field" "--filter" || return 1
    printf -v "$__sql" '%s AND %s = %s' "${!__sql}" "$field" "'$(le_sql_quote "$value")'"
  done
}

# le_debug_sql <dataset> <sql> : --debug 時はそのまま貼り付けて実行できる
# curl コマンド (heredoc 付き) を表示して終了する (dry-run)。
# ネイティブ CLI / API は実行しない。トップレベルで呼ぶこと。
# トークンは値を表示せず ${CLOUDFLARE_API_TOKEN} 参照のまま出力する。
le_debug_sql() {
  if [[ "${CLOUD_CLI_DEBUG:-0}" != "1" ]]; then
    return 0
  fi
  # debug 時は API 呼び出しを一切行わない。アカウント ID は環境変数があれば
  # 表示し、無ければプレースホルダ（cf_account_id は実 API 呼び出しを伴うため使わない）。
  local acct="${CLOUDFLARE_ACCOUNT_ID:-{account_id}}"
  cat >&2 <<EOF
POST $(cf_api_base)/accounts/$acct/logs/explorer/query/sql
curl -sS -X POST \\
  -H "Authorization: Bearer \${CLOUDFLARE_API_TOKEN}" \\
  -H "Content-Type: text/plain" --data-binary @- \\
  "$(cf_api_base)/accounts/$acct/logs/explorer/query/sql" <<'SQL'
$2
SQL
EOF
  exit 0
}

# le_sql_query <dataset> <sql> : Log Explorer SQL API を実行し rows (JSON 配列) を stdout へ。
# API エラー時は stderr に診断を出し rc 1。空結果は rc 0 で [] を返す（区別可能）。
le_sql_query() {
  local ds=$1 sql=$2 acct
  local acct
  acct="$(cf_account_id)" || return 1
  [[ -n "$acct" ]] || { echo "could not resolve account id (set CLOUDFLARE_ACCOUNT_ID)" >&2; return 1; }
  le_debug_sql "$ds" "$sql"
  local out
  if ! out="$(cf_rest_get_post_sql "$acct" "$sql")"; then
    echo "Log Explorer SQL request failed" >&2
    return 1
  fi
  if ! jq -e 'type == "object" or type == "array"' >/dev/null 2>&1 <<<"$out"; then
    echo "unexpected response from Log Explorer SQL API" >&2
    return 1
  fi
  if jq -e '.success == false' >/dev/null 2>&1 <<<"$out"; then
    local code msg
    code="$(jq -r '.errors[0].code // ""' <<<"$out")"
    msg="$(jq -r '.errors[0].message // ""' <<<"$out")"
    echo "api error (code $code): $msg" >&2
    if [[ "$msg" == *"unsupported dataset"* || "$code" == "10003" ]]; then
      echo "hint: this dataset is not entitled for Log Explorer in this account (see log_explorer.tf unsupported list)" >&2
    elif [[ "$code" == "10000" || "$code" == "9109" ]]; then
      echo "hint: check API token permissions (Logs Read) and Zero Trust PII / Audit Logs Viewer roles" >&2
    fi
    return 1
  fi
  # 実 API は {result: [...]} envelope。テスト stub 等の bare 配列も許容する。
  if jq -e 'type == "array"' >/dev/null 2>&1 <<<"$out"; then
    printf '%s\n' "$out"
  else
    jq -c '.result // []' <<<"$out"
  fi
}

# cf_rest_get_post_sql <acct> <sql> : SQL を text/plain POST で送り JSON を返す。
# cf.sh の cf_rest_get は GET 専用のため別実装。
cf_rest_get_post_sql() {
  cf_require_token || return 1
  local body_file
  body_file=$(mktemp "${TMPDIR:-/tmp}/cft.sql.XXXXXX")
  printf '%s' "$2" > "$body_file"
  local out rc=0
  out=$("$(cf_rest_curl)" -sS -H "Authorization: Bearer ${CLOUDFLARE_API_TOKEN}" \
    -H "Content-Type: text/plain" --data-binary "@$body_file" \
    "$(cf_api_base)/$LE_API_BASE_ACCOUNT_PREFIX/$1/logs/explorer/query/sql") || rc=$?
  rm -f "$body_file"
  if [[ "$rc" -ne 0 ]]; then
    printf '%s\n' "$out" >&2 2>/dev/null || true
    return "$rc"
  fi
  printf '%s\n' "$out"
}

# le_dataset_query <dataset> <where-extra> : dataset の汎用 SELECT * を実行して rows を返す。
# --json 以外の表示は呼び出し側で行う。内部構築なので WHERE は呼び出し側で完成させる。
#   le_run_dataset_query <dataset> <sql>  のラッパーは不要。le_sql_query を直接使う。

# 汎用 dataset 検索 (cft logs query) の実体。
# 前提: le_parse_common_opts 済み (LE_ARGS[0]=dataset, LE_HOURS/LE_LIMIT/LE_FILTERS)。
le_generic_query() {
  local ds="${LE_ARGS[0]:-}"
  [[ -n "$ds" ]] || { echo "usage: cft logs query DATASET" >&2; return 1; }
  le_check_dataset "$ds" || return 1
  LE_DS="$ds"
  local tf sql
  tf="$(le_time_field "$ds")" || { echo "no timestamp field known for dataset: $ds" >&2; return 1; }
  local since
  since="$(cf_iso_hours_ago "$LE_HOURS")"
  sql="SELECT * FROM $ds WHERE $tf >= '$(le_sql_quote "$since")'"
  le_append_filters sql "$ds" || return 1
  sql+=" ORDER BY $tf DESC LIMIT $LE_LIMIT"
  le_debug_sql "$ds" "$sql"
  local rows
  rows="$(le_sql_query "$ds" "$sql")" || return 1
  if [[ "$(le_row_count "$rows")" -eq 0 ]]; then
    if [[ "$LE_JSON" -eq 1 || "$LE_CSV" -eq 1 ]]; then
      le_output_rows "$rows"
    else
      le_no_rows_hint
    fi
    return 0
  fi
  le_output_rows "$rows"
}

# ---------------------------------------------------------------------------
# 出力
# ---------------------------------------------------------------------------

# le_output_rows <rows-json> : LE_JSON / LE_CSV / LE_DETAIL / LE_SUMMARY / 標準表
# に応じて出力する。表定義は le_view_spec <dataset> が提供する
# （LE_COLS_DEFAULT / LE_COLS_DETAIL: "Label:field Label:field ..." 形式）。
le_output_rows() {
  local rows=$1
  if [[ "$LE_JSON" -eq 1 ]]; then
    printf '%s\n' "$rows"
    return 0
  fi
  if ! le_view_spec "$LE_DS"; then
    echo "# no column view defined for dataset '$LE_DS'; showing JSON (use cft logs fields $LE_DS)" >&2
    printf '%s\n' "$rows"
    return 0
  fi
  le_view_spec "$LE_DS" || return 1
  local spec
  if [[ "$LE_DETAIL" -eq 1 ]]; then
    spec="$LE_COLS_DETAIL"
  else
    spec="$LE_COLS_DEFAULT"
  fi
  le_render_table "$rows" "$spec"
}

# le_jst_times : 行内の ISO8601 UTC (末尾 Z) 文字列を JST (+0900) へ変換する。
# 表・CSV 表示の Time 列を JST で統一するための後処理。--json 出力は素通し（変換しない）。
le_jst_times() {
  TZ=Asia/Tokyo awk '
    {
      while (match($0, /[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[0-9][0-9]:[0-9][0-9]:[0-9][0-9]Z/)) {
        t = substr($0, RSTART, RLENGTH)
        k = t
        gsub(/[-:T]/, " ", k)
        sub(/Z$/, "", k)
        $0 = substr($0, 1, RSTART - 1) strftime("%Y-%m-%dT%H:%M:%S+0900", mktime(k, 1)) substr($0, RSTART + RLENGTH)
      }
      print
    }'
}

# le_render_table <rows> <spec> : 指定列の表 (--csv 対応) を出力。
# spec はカンマ区切り "Label:field" (ラベルに空白を含めてよい。カンマとコロンは不可)。
le_render_table() {
  local rows=$1 spec=$2 label field fields_json="" fields=()
  local -a labels=()
  IFS=',' read -ra _pairs <<<"$spec"
  for pair in "${_pairs[@]}"; do
    label="${pair%%:*}"
    field="${pair#*:}"
    labels+=("$label")
    fields+=("$field")
  done
  fields_json="$(printf '%s\n' "${fields[@]}" | jq -R . | jq -s .)"
  if [[ "$LE_CSV" -eq 1 ]]; then
    printf '%s\n' "$rows" | jq -r --argjson fs "$fields_json" \
      '.[] | [$fs[] as $f | (if .[$f] == null then "" else .[$f] end | tostring)] | @csv' \
      | le_jst_times
    return 0
  fi
  for label in "${labels[@]}"; do printf '%s\t' "$label"; done
  echo ""
  printf '%s\n' "$rows" | jq -r --argjson fs "$fields_json" \
    '.[] | [$fs[] as $f | (if .[$f] == null then "" else .[$f] end
          | if type == "array" then join(",") elif type == "object" then tostring else tostring end)] | @tsv' \
    | le_jst_times \
    | cf_table
}

# le_row_count <rows> : 行数を stdout へ。
le_row_count() {
  jq 'length' <<<"$1"
}

# le_no_rows_hint : API 成功だが 0 件であることを stderr に明示。
le_no_rows_hint() {
  echo "no rows in the last ${LE_HOURS}h (query succeeded; 0 records)" >&2
}

# ---------------------------------------------------------------------------
# GraphQL Analytics (Gateway 判定ログ)。cft analytics gateway と
# 旧 cft gateway logs (互換) の共用。
# ---------------------------------------------------------------------------

# le_gateway_graphql <http|dns|network> [--hours N] [--limit N] [--action X]
# rows (JSON 配列) を stdout へ返す。各行は dimensions + count。
# API token に Account Analytics Read が必要 (Log Explorer 契約は不要)。
le_gateway_graphql() {
  local dataset=$1
  shift || true
  local action="" hours=24 limit=50
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --action) action="$2"; shift 2 ;;
      --hours)  le_require_int "$2" "--hours" || return 1; hours="$2"; shift 2 ;;
      --limit)  le_require_int "$2" "--limit" || return 1; limit="$2"; shift 2 ;;
      *)        echo "unknown option: $1" >&2; return 1 ;;
    esac
  done
  local group dims_gql target_field extra_field extra_label filter_extra=""
  case "$dataset" in
    http)
      group=gatewayL7RequestsAdaptiveGroups
      dims_gql='datetime email action httpHost httpStatusCode url'
      target_field=url
      extra_field=httpStatusCode
      extra_label=Status
      [[ -n "$action" ]] && filter_extra=", action: \"${action}\""
      ;;
    dns)
      group=gatewayResolverQueriesAdaptiveGroups
      dims_gql='datetime queryName resolverDecision resolverPolicyName'
      target_field=queryName
      extra_field=resolverDecision
      extra_label=Decision
      # DNS dataset は action filter をサポートしない。resolverDecision は数値コードで、
      # block への対応は実測・公式仕様ともに未検証のため決め打ちしない。
      # block 判定は Log Explorer の実際の判定フィールド (SQL の resolverdecision
      # 文字列) を優先する。
      if [[ -n "$action" ]]; then
        echo "graphql dns cannot filter by action (resolverDecision is an unverified numeric code)." >&2
        echo "use the Log Explorer decision field instead:" >&2
        echo "  cft logs gateway dns --filter resolverdecision=<DECISION>   # cft logs fields gateway_dns で実値を確認" >&2
        echo "  cft logs query gateway_dns --hours N --json --filter resolverdecision=..." >&2
        return 1
      fi
      ;;
    network)
      group=gatewayL4SessionsAdaptiveGroups
      dims_gql='datetime email action sni destinationIp'
      target_field=sni
      extra_field=destinationIp
      extra_label=DstIP
      [[ -n "$action" ]] && filter_extra=", action: \"${action}\""
      ;;
    *)
      echo "unknown gateway dataset: $dataset (http / dns / network)" >&2
      return 1
      ;;
  esac
  local since
  since="$(cf_iso_hours_ago "$hours")"
  local query
  query="{
  viewer {
    accounts(filter: {accountTag: \"__ACCT__\"}) {
      ${group}(limit: ${limit}, filter: {datetime_geq: \"${since}\"${filter_extra}}, orderBy: [datetime_DESC]) {
        count
        dimensions { ${dims_gql} }
      }
    }
  }
}"
  local acct
  acct="$(cf_account_id)" || return 1
  [[ -n "$acct" ]] || { echo "could not resolve account id (set CLOUDFLARE_ACCOUNT_ID)" >&2; return 1; }
  query="${query/__ACCT__/$acct}"
  cf_debug_exit "POST /graphql ${group} datetime_geq=${since}${filter_extra} limit=${limit}"
  local out
  if ! out="$(cf_graphql "$query")"; then
    return 1
  fi
  local rows
  rows="$(printf '%s\n' "$out" | jq -c --arg g "$group" '
    (.errors // []) as $errs
    | if ($errs | length) > 0
      then $errs
      else ((.data.viewer.accounts[0][$g] // []) | map((.dimensions // {}) + {count: .count}))
      end
  ')"
  if printf '%s' "$rows" | jq -e 'type == "array" and (.[0].message? != null)' >/dev/null 2>&1; then
    printf '%s\n' "$rows" | jq -r '.[] | "graphql error: \(.message)"' >&2
    return 1
  fi
  printf '%s\n' "$rows"
}

# le_gateway_graphql_table <rows> : 標準表 (Time/User/Action/Target/Extra/Count) を出力。
le_gateway_graphql_table() {
  local rows=$1 target_field=$2 extra_field=$3 extra_label=$4
  if [[ "${LE_JSON:-0}" -eq 1 ]]; then
    printf '%s\n' "$rows"
    return 0
  fi
  if [[ "${LE_CSV:-0}" -eq 1 ]]; then
    printf '%s\n' "$rows" | jq -r --arg tf "$target_field" --arg ef "$extra_field" '
      .[] | [.datetime, .email, ((.action // "") | tostring), ((.[$tf]) // "" | tostring),
             ((.[$ef]) // "" | tostring), ((.count // 0) | tostring)] | @csv' \
      | le_jst_times
    return 0
  fi
  echo -e "Time\tUser\tAction\tTarget\t${extra_label}\tCount"
  printf '%s\n' "$rows" | jq -r --arg tf "$target_field" --arg ef "$extra_field" '
    .[]
    | [
        (.datetime // ""),
        (.email // ""),
        ((.action // "") | tostring),
        ((.[$tf]) // "" | tostring),
        ((.[$ef]) // "" | tostring),
        ((.count // 0) | tostring)
      ]
    | @tsv
  ' | le_jst_times | cf_table
}

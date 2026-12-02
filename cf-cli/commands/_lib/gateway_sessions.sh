#!/usr/bin/env bash
# Gateway L4 セッションログの D1 保存・分析ヘルパー。
# cf.sh / log_explorer.sh / d1.sh を source した後に本ファイルを source する。
#
# データフロー:
#   Log Explorer (zero_trust_network_sessions, 保持は契約依存)
#     └─ cft gateway sessions export  … Log Explorer から JSON rows 取得
#     └─ cft gateway sessions import  … D1 gateway_sessions へ sessionid 主キーで UPSERT
#                                       (watermark + overlap で欠損・重複に強い)
#     └─ cft gateway tls-errors --db  … D1 に蓄積したログの集計分析
#
# 保持方針: D1 側は長期蓄積用。削除は cft gateway sessions purge --older-than-days N
# で明示的に行う (既定は dry-run、--write で実行)。

GS_TABLE="gateway_sessions"
GS_STATE_KEY="gateway_sessions.last_sessionstarttime"

# 対象カラム (Log Explorer SELECT * の実フィールド。数値も TEXT で保存し型ずれを防ぐ)
GS_COLS=(sessionid sessionstarttime email devicename sni destinationip destinationport
  transport connectionclosereason clienttlsversion origintlsversion
  origintlscertificatevalidationresult protocol sourceip sourceport originip
  ingresscoloname egressrulename bytessent bytesreceived)

# gs_rows_sql <since> <until> : Log Explorer SQL で rows (JSON 配列) を取得。
# until 未指定時は現在時刻 (指定なしだと最新まで)。
gs_rows_sql() {
  local ds=zero_trust_network_sessions tf=sessionstarttime
  local since=$1 until=${2:-}
  local sql="SELECT * FROM $ds WHERE $tf >= '$(le_sql_quote "$since")'"
  [[ -n "$until" ]] && sql+=" AND $tf < '$(le_sql_quote "$until")'"
  sql+=" ORDER BY $tf ASC LIMIT $GS_LIMIT"
  le_debug_sql "$ds" "$sql"
  le_sql_query "$ds" "$sql"
}

# gs_export <since> : rows を JSON で出力。--limit ちょうど取得時は切り捨て警告。
gs_export() {
  local rows n
  rows="$(gs_rows_sql "$1")" || return 1
  n="$(jq 'length' <<<"$rows")"
  if [[ "$n" -eq "$GS_LIMIT" && "$n" -gt 0 ]]; then
    echo "warning: fetched exactly --limit ($GS_LIMIT) rows; older/remaining rows may be truncated. run again after import, or raise --limit" >&2
  fi
  printf '%s\n' "$rows"
}

# gs_get_watermark <db> : ingestion_state の watermark (ISO 文字列 or 空文字)。
gs_get_watermark() {
  local db=$1 rows v
  rows="$(d1_query "$db" \
    "SELECT value FROM ingestion_state WHERE key = '$(le_sql_quote "$GS_STATE_KEY")'")" || return 1
  v="$(jq -r '.[0].value // ""' <<<"$rows")"
  printf '%s' "$v"
}

# gs_max_time <rows> : rows 内の最大 sessionstarttime を返す (空 rows は空文字)。
gs_max_time() {
  jq -r '[.[].sessionstarttime // ""] | sort | last // ""'
}

# gs_sql_str <value> : SQL 文字列リテラル (空は NULL)。
gs_sql_str() {
  if [[ -z "$1" ]]; then
    printf 'NULL'
  else
    printf "'%s'" "$(printf '%s' "$1" | sed "s/'/''/g")"
  fi
}

# gs_insert_batch <db> <batch-rows-json> : 1 バッチ分の UPSERT を実行。
gs_insert_batch() {
  local db=$1 batch=$2 cols_sql vals
  local -a cols=("${GS_COLS[@]}" "raw" "imported_at")
  cols_sql="$(IFS=,; echo "${cols[*]}")"
  local imported_at
  imported_at="$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
  local cols_json
  cols_json="$(printf '%s\n' "${cols[@]}" | jq -R . | jq -s .)"
  vals="$(jq -r --arg ia "$imported_at" --argjson cs "$cols_json" '
    .[] | ([ $cs[] as $c | (.[$c] // "") ] + [tostring, $ia])
    | map(if . == "" then null else . end)
    | map(if . == null then "NULL" else "'"'"'" + (gsub("'"'"'"; "''")) + "'"'"'" end)
    | "(" + join(",") + ")"' <<<"$batch" | paste -sd ',' -)"
  local set_clause
  set_clause="$(printf '%s = excluded.%s, ' "${cols[@]}" "${cols[@]}" | sed 's/, $//')"
  local sql="INSERT INTO $GS_TABLE ($cols_sql) VALUES $vals
ON CONFLICT(sessionid) DO UPDATE SET $set_clause"
  d1_exec "$db" "$sql"
}

# gs_import <db> : watermark + overlap で Log Explorer から取得し D1 へ UPSERT。
# オプションは GS_HOURS / GS_LIMIT / GS_OVERLAP / GS_JSON を事前に設定する。
gs_import() {
  local db=$1 wm since rows total=0 batch n
  wm="$(gs_get_watermark "$db")"
  if [[ -n "$wm" ]]; then
    # watermark - overlap 時間前から再取得 (欠損に強い overlap)
    local wm_epoch=$(( $(date -u -d "$wm" +%s 2>/dev/null || echo 0) - GS_OVERLAP * 3600 ))
    since="$(date -u -d "@$wm_epoch" '+%Y-%m-%dT%H:%M:%SZ')"
    echo "watermark: $wm (re-import window: last ${GS_OVERLAP}h)" >&2
  else
    since="$(cf_iso_hours_ago "$GS_HOURS")"
    echo "no watermark; initial import window: last ${GS_HOURS}h" >&2
  fi
  rows="$(gs_rows_sql "$since")" || return 1
  n="$(jq 'length' <<<"$rows")"
  if [[ "$n" -eq "$GS_LIMIT" && "$n" -gt 0 ]]; then
    echo "warning: fetched exactly --limit ($GS_LIMIT) rows; run import again to continue (watermark advances per run)" >&2
  fi
  total="$n"
  # 50 行ずつバッチ UPSERT
  local i=0 size=50
  while [[ $i -lt "$n" ]]; do
    batch="$(jq -c ".[$i:$((i+size))]" <<<"$rows")"
    gs_insert_batch "$db" "$batch"
    i=$((i+size))
  done
  # watermark 更新 (今回取得分の最大 sessionstarttime。overlap 分は巻き戻らないよう wm と max を比較)
  local maxt
  maxt="$(gs_max_time "$rows")"
  local new_wm="$maxt"
  if [[ -n "$wm" && "$wm" > "$new_wm" ]]; then new_wm="$wm"; fi
  if [[ -n "$new_wm" ]]; then
    d1_exec "$db" "INSERT INTO ingestion_state (key, value, updated_at)
VALUES ('$(le_sql_quote "$GS_STATE_KEY")', '$(le_sql_quote "$new_wm")', '$(date -u '+%Y-%m-%dT%H:%M:%SZ')')
ON CONFLICT(key) DO UPDATE SET value = excluded.value, updated_at = excluded.updated_at"
  fi
  if [[ "$GS_JSON" -eq 1 ]]; then
    jq -n --arg total "$total" --arg wm "$new_wm" '{rows_fetched: ($total | tonumber), watermark: $wm}'
    return 0
  fi
  echo "imported $total rows (UPSERT by sessionid; watermark: ${new_wm:-n/a})" >&2
}

# gs_aggregate <db> : CLIENT_TLS_ERROR (=切断理由に TLS を含む) を集計。
# GS_HOURS / GS_DEVICE / GS_USER / GS_SNI / GS_SUMMARY / GS_JSON / GS_CSV / GS_LIMIT を事前に設定。
gs_aggregate() {
  local db=$1
  local since
  since="$(cf_iso_hours_ago "$GS_HOURS")"
  local select_cols group_cols
  if [[ "$GS_SUMMARY" -eq 1 ]]; then
    # --summary: device x user x sni x 日ごと (time window 集計)
    select_cols="devicename, email, sni, substr(sessionstarttime, 1, 10) AS day"
    group_cols="devicename, email, sni, day"
  else
    select_cols="devicename, email, sni"
    group_cols="devicename, email, sni"
  fi
  local sql="SELECT $select_cols, count(*) AS total_sessions,
    sum(CASE WHEN connectionclosereason LIKE '%TLS%' THEN 1 ELSE 0 END) AS tls_errors,
    min(sessionstarttime) AS first, max(sessionstarttime) AS last
    FROM $GS_TABLE WHERE sessionstarttime >= '$(le_sql_quote "$since")'"
  [[ -n "$GS_DEVICE" ]] && sql+=" AND devicename = '$(le_sql_quote "$GS_DEVICE")'"
  [[ -n "$GS_USER"   ]] && sql+=" AND email = '$(le_sql_quote "$GS_USER")'"
  [[ -n "$GS_SNI"    ]] && sql+=" AND sni = '$(le_sql_quote "$GS_SNI")'"
  sql+=" GROUP BY $group_cols ORDER BY tls_errors DESC, total_sessions DESC LIMIT $GS_LIMIT"
  if [[ "${CLOUD_CLI_DEBUG:-0}" == "1" ]]; then
    d1_query_request "$db" "$sql" || return 1
    cf_rest_dry_run POST "$D1_REQ_PATH" "$D1_REQ_BODY"
  fi
  local rows
  rows="$(d1_query "$db" "$sql")" || return 1
  if [[ "$(jq 'length' <<<"$rows")" -eq 0 ]]; then
    echo "no sessions in D1 in the last ${GS_HOURS}h (query succeeded; 0 records; run: cft gateway sessions import)" >&2
    return 0
  fi
  if [[ "$GS_JSON" -eq 1 ]]; then
    printf '%s\n' "$rows" | jq '
      map(.total_sessions = (.total_sessions | tonumber)
          | .tls_errors = (.tls_errors | tonumber)
          | .error_rate_pct = ((.tls_errors * 1000 / .total_sessions | round) / 10))
      | sort_by(-.tls_errors, -.total_sessions)'
    return 0
  fi
  local hdr="Device\tUser\tSNI"
  [[ "$GS_SUMMARY" -eq 1 ]] && hdr="$hdr\tDay"
  hdr="$hdr\tTotal\tTLSErrors\tErrorRate%\tFirst\tLast"
  if [[ "$GS_CSV" -eq 1 ]]; then
    printf '%s\n' "$rows" | jq -r --argjson summary "$GS_SUMMARY" '
      map(.total_sessions = (.total_sessions | tonumber)
          | .tls_errors = (.tls_errors | tonumber)
          | .error_rate_pct = ((.tls_errors * 1000 / .total_sessions | round) / 10))
      | sort_by(-.tls_errors, -.total_sessions)
      | .[]
      | ([.devicename // "", .email // "", .sni // ""] +
         (if $summary == 1 then [(.day // "")] else [] end) +
         [(.total_sessions | tostring), (.tls_errors | tostring),
          (.error_rate_pct | tostring), (.first // ""), (.last // "")])
      | @csv' | le_jst_times
    return 0
  fi
  echo -e "$hdr"
  printf '%s\n' "$rows" | jq -r --argjson summary "$GS_SUMMARY" '
    map(.total_sessions = (.total_sessions | tonumber)
        | .tls_errors = (.tls_errors | tonumber)
        | .error_rate_pct = ((.tls_errors * 1000 / .total_sessions | round) / 10))
    | sort_by(-.tls_errors, -.total_sessions)
    | .[]
    | [.devicename // "", .email // "", .sni // ""] +
      (if $summary == 1 then [(.day // "")] else [] end) +
      [(.total_sessions | tostring), (.tls_errors | tostring),
       (.error_rate_pct | tostring), (.first // ""), (.last // "")]
    | @tsv' | le_jst_times | cf_table
  echo "(TLS errors = close reason containing 'TLS'; source: D1 gateway_sessions)" >&2
}

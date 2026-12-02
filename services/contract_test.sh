#!/usr/bin/env bash
# Verifica o mesmo contrato HTTP nos dois binários com bancos de teste vazios.
set -euo pipefail
go_database_url=${GO_DATABASE_URL:-${DATABASE_URL:-}}
rust_database_url=${RUST_DATABASE_URL:-${DATABASE_URL:-}}
: "${go_database_url:?defina GO_DATABASE_URL ou DATABASE_URL para um banco de teste vazio}"
: "${rust_database_url:?defina RUST_DATABASE_URL ou DATABASE_URL para um banco de teste vazio}"
go_bin=${1:?caminho do binário Go}
rust_bin=${2:?caminho do binário Rust}

tmp=$(mktemp -d)
pid=
stop_server() {
  if [ -n "$pid" ]; then
    kill "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
    pid=
  fi
}
cleanup() { stop_server; rm -rf "$tmp"; }
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

start_server() {
  local bin=$1 database_url=$2 attempt addr=
  : > "$tmp/addr"
  DATABASE_URL="$database_url" LISTEN_ADDR=127.0.0.1:0 "$bin" > "$tmp/addr" 2> "$tmp/log" &
  pid=$!
  for ((attempt = 0; attempt < 100; attempt++)); do
    if read -r addr < "$tmp/addr" && [[ $addr =~ ^127\.0\.0\.1:[0-9]+$ ]]; then
      url="http://$addr"
      return
    fi
    kill -0 "$pid" 2>/dev/null || break
    sleep 0.1
  done
  cat "$tmp/log" >&2
  echo "contrato: $bin não iniciou" >&2
  return 1
}

request() {
  local method=$1 path=$2 expected=$3 status args=()
  if [ "$#" -eq 4 ]; then args=(-H 'content-type: application/json' --data-binary "$4"); fi
  status=$(curl -sS --noproxy 127.0.0.1 --max-time 5 -o "$tmp/body" -w '%{http_code}' \
    -X "$method" "${args[@]}" "$url$path")
  count=$((count + 1))
  if [ "$status" != "$expected" ]; then
    printf 'contrato %s, requisição %s: %s %s retornou %s, esperado %s\n' \
      "$lang" "$count" "$method" "$path" "$status" "$expected" >&2
    cat "$tmp/body" >&2
    return 1
  fi
  if [ "$status" = 204 ]; then
    [ ! -s "$tmp/body" ] || { echo "contrato $lang: resposta 204 com corpo" >&2; return 1; }
    body=
  elif [ "$status" = 405 ]; then
    body=
  else
    body=$(jq -Sce -s 'if length == 1 then .[0] else error("esperado um valor JSON") end' "$tmp/body")
  fi
  printf '%s ' "$status" >> "$output"
}

check_body() {
  local expected
  expected=$(jq -Sc . <<< "$1")
  if [ "$body" != "$expected" ]; then
    printf 'contrato %s, requisição %s: JSON %s, esperado %s\n' "$lang" "$count" "$body" "$expected" >&2
    return 1
  fi
}

record() { printf '%s\n' "$1" >> "$output"; }

expect() {
  local method=$1 path=$2 status=$3 expected=$4; shift 4
  request "$method" "$path" "$status" "$@"
  check_body "$expected"
  record "$body"
}

expect_error() {
  local code=$1; shift
  expect "$1" "$2" "$3" "{\"error\":\"$code\"}" "${@:4}"
}

check_item() {
  if ! jq -e --arg name "$1" --argjson price "$2" '
    keys == ["created_at","id","name","price_cents"] and
    (.id | type == "number" and . > 0 and floor == .) and
    .name == $name and .price_cents == $price and
    (.created_at | fromdateiso8601 | type == "number")
  ' <<< "$body" >/dev/null; then
    printf 'contrato %s, requisição %s: item inválido %s\n' "$lang" "$count" "$body" >&2
    return 1
  fi
}

# Compara os valores reais em cada ciclo e normaliza somente os campos gerados pelo banco
# para comparar os dois ciclos. Cada item recebe um ID distinto e estável no registro.
normalized() {
  jq -cS --argjson id "$2" '.id = $id | .created_at = "2000-01-01T00:00:00Z"' <<< "$1"
}

run_contract() {
  local lang=$1 bin=$2 output="$tmp/$1.jsonl" url count=0 body
  local first second first_path second_path first_normalized second_normalized
  start_server "$bin" "$3"
  expect GET /health 200 '{"status":"ok"}'
  expect GET /items 200 '[]'
  request PUT /items 405
  record ''
  expect_error invalid_json POST /items 400 '{'
  expect_error invalid_json POST /items 400 '{"name":"Caneta"}'
  expect_error invalid_name POST /items 400 '{"name":" ","price_cents":101}'
  expect_error invalid_price POST /items 400 '{"name":"Caneta","price_cents":0}'
  expect_error invalid_quantity POST /items 400 '{"name":"Caneta","price_cents":101,"quantity":0}'
  expect_error invalid_id GET /items/abc 400

  request POST /items 201 '{"name":" Caneta ","price_cents":101}'
  check_item Caneta 101
  first=$body
  first_path="/items/$(jq -r .id <<< "$first")"
  first_normalized=$(normalized "$first" 1)
  record "$first_normalized"
  request POST /items 201 '{"name":"Lápis","price_cents":101,"quantity":10}'
  check_item Lápis 91
  second=$body
  second_path="/items/$(jq -r .id <<< "$second")"
  second_normalized=$(normalized "$second" 2)
  record "$second_normalized"

  request GET "$first_path" 200
  check_body "$first"
  record "$first_normalized"
  request GET /items 200
  check_body "[$first,$second]"
  record "[$first_normalized,$second_normalized]"
  request DELETE "$first_path" 204
  record ''
  expect_error not_found GET "$first_path" 404
  expect_error not_found DELETE "$first_path" 404
  request GET /items 200
  check_body "[$second]"
  record "[$second_normalized]"
  request DELETE "$second_path" 204
  record ''
  expect GET /items 200 '[]'
  stop_server
  echo "ok $lang: $count requisições HTTP verificadas"
}

run_contract go "$go_bin" "$go_database_url"
run_contract rust "$rust_bin" "$rust_database_url"
diff -u "$tmp/go.jsonl" "$tmp/rust.jsonl"
echo "ok contrato: $(wc -l < "$tmp/go.jsonl") pares de respostas equivalentes (405 comparado pelo status)"

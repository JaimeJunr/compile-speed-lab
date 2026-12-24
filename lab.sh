#!/usr/bin/env bash
# Laboratório de tempo de compilação: gera o mesmo programa em várias linguagens e mede
# build limpo, rebuild sem mudança (noop) e rebuild depois de mudar uma linha (incr).
#
#   ./lab.sh gen <módulos> <funções-por-módulo>   gera work/<M>x<F>/<linguagem>
#   ./lab.sh gen-multi <unidades> <funções>       gera work/multi-<M>x<F>: uma unidade de compilação
#                                                 por módulo, todas dependendo da base m0
#   ./lab.sh verify <tamanho>                     compila tudo e confere que todos imprimem o mesmo número
#   ./lab.sh run <tamanho> [variante...]          mede com hyperfine e grava em results/
#   ./lab.sh report <pasta-de-resultado>          tabela em Markdown
#   ./lab.sh variants                             lista as variantes disponíveis nesta máquina
#   ./lab.sh service-verify                       roda as suítes e confere o contrato HTTP
#   ./lab.sh service-run                          mede o ciclo de desenvolvimento de Go e Rust
set -euo pipefail

LAB=$(cd "$(dirname "$0")" && pwd)
for f in "$LAB"/langs/*.sh; do source "$f"; done

ALL_VARIANTS=(go rust-llvm rust-llvm-mold rust-llvm-wild rust-cranelift rust-cranelift-wild rust-check
  c-gcc c-clang c-tcc odin zig pascal v)
LANGS=(go rust c odin zig pascal v)

die() { echo "lab: $*" >&2; exit 1; }
lang_of() { case $1 in rust-* | c-*) echo "${1%%-*}" ;; *) echo "$1" ;; esac; }

tool_of() {
  case $1 in
    go) echo go ;; rust-*cranelift*) echo cargo ;; rust-*) echo cargo ;;
    c-*) echo "${1#c-}" ;; odin) echo odin ;; zig) echo zig ;; pascal) echo fpc ;; v) echo v ;;
  esac
}

available() {
  local v=$1
  command -v "$(tool_of "$v")" >/dev/null || return 1
  case $v in *wild*) command -v wild >/dev/null || return 1 ;; esac
  case $v in *mold*) command -v mold >/dev/null || return 1 ;; esac
  case $v in *cranelift*) rustup component list --toolchain nightly --installed 2>/dev/null |
    grep -q codegen-cranelift || return 1 ;; esac
  return 0
}

workdir() { echo "$LAB/work/$1/$(lang_of "$2")"; }

cmd_gen() {
  local m=${1:?módulos} f=${2:?funções} l
  for l in "${LANGS[@]}"; do
    rm -rf "$LAB/work/${m}x$f/$l"
    "${l}_gen" "$LAB/work/${m}x$f/$l" "$m" "$f"
  done
  echo "gerado: work/${m}x$f ($((m * f)) funções por linguagem)"
}

cmd_gen_multi() {
  local m=${1:?unidades} f=${2:?funções} l
  ((m >= 2)) || die "gen-multi precisa de pelo menos 2 unidades, recebeu $m"
  for l in "${MULTI_LANGS[@]}"; do
    rm -rf "$LAB/work/multi-${m}x$f/$l"
    "${l}_gen_multi" "$LAB/work/multi-${m}x$f/$l" "$m" "$f"
  done
  echo "gerado: work/multi-${m}x$f ($m unidades, $((m * f)) funções por linguagem)"
}

# Muda o número da linha marcada: mudança de corpo de função, sem mexer em interface.
# Alvo "base" é a linha "// EDIT"; "leaf" é "// EDIT-LEAF" (só no cenário multi).
# No cenário de crate único todo módulo tem o marcador: edita só o primeiro arquivo, senão
# "mudou 1 linha" vira uma linha em cada um dos M arquivos (erro da primeira rodada).
cmd_edit() {
  local marker file
  case ${3:-base} in
    base) marker='// EDIT' ;; leaf) marker='// EDIT-LEAF' ;;
    *) die "alvo de edição inválido: recebeu '$3', esperado base ou leaf" ;;
  esac
  file=$(grep -rlE --exclude-dir={target,gocache,gocache-std,units,zig-cache} "$marker\$" "$1" |
    sort | head -1)
  [ -n "$file" ] || die "nenhum arquivo com '$marker' em $1"
  sed -i -E "s#[0-9]+(\)?;? *$marker)\$#$((RANDOM + 1))\1#" "$file"
}

has_leaf() { grep -rqE --exclude-dir={target,gocache,gocache-std,units} '// EDIT-LEAF$' "$1"; }

cmd_build() { "$(lang_of "$2")_build" "$1" "$2"; }
cmd_clean() { "$(lang_of "$2")_clean" "$1" "$2"; }

run_bin() {
  case $2 in rust-*) "$1/target/debug/bench" ;; *) "$1/bin" ;; esac 2>&1
}

cmd_verify() {
  local size=${1:?tamanho, ex.: 10x50} v d out ref=""
  for v in "${ALL_VARIANTS[@]}"; do
    [[ $v == rust-check ]] && continue
    available "$v" || { echo "pulando $v (ferramenta ausente)"; continue; }
    d=$(workdir "$size" "$v")
    [ -d "$d" ] || continue # o cenário multi não gera todas as linguagens
    cmd_clean "$d" "$v" && cmd_build "$d" "$v" >/dev/null
    out=$(run_bin "$d" "$v")
    printf '%-22s %s\n' "$v" "$out"
    [ -z "$ref" ] && ref=$out
    [ "$out" = "$ref" ] || die "$v imprimiu $out, esperado $ref (mesmo programa, resultado diferente)"
  done
  echo "ok: todas as variantes imprimem $ref"
}

version_of() {
  local l
  l=$(lang_of "$1")
  case $l in c) c_version "$1" ;; rust) rust_version "$1" ;; *) "${l}_version" ;; esac 2>&1 | head -1
}

machine_metadata() {
  echo "host: $(hostname -s)"
  echo "cpu: $(grep -m1 'model name' /proc/cpuinfo | cut -d: -f2-)"
  echo "nproc: $(nproc)"
  echo "date: $(date -Is)"
}

cmd_run() {
  local size=${1:?tamanho, ex.: 10x50}; shift
  local variants=("$@") out v d self="$LAB/lab.sh"
  [ ${#variants[@]} -gt 0 ] || variants=("${ALL_VARIANTS[@]}")
  [ -d "$LAB/work/$size" ] || die "work/$size não existe; rode ./lab.sh gen primeiro"
  out="$LAB/results/$(date +%Y-%m-%d)-$(hostname -s)-$size"
  mkdir -p "$out"
  machine_metadata > "$out/machine.txt"
  for v in "${variants[@]}"; do
    available "$v" || { echo "pulando $v (ferramenta ausente)"; continue; }
    d=$(workdir "$size" "$v")
    [ -d "$d" ] || continue
    echo "== $v: $(version_of "$v")" | tee -a "$out/versions.txt"
    hyperfine -N --style basic --runs "${RUNS_CLEAN:-5}" \
      --prepare "$self _clean $d $v" --export-json "$out/$v-clean.json" "$self _build $d $v"
    hyperfine -N --style basic --warmup 1 --runs "${RUNS_INCR:-10}" \
      --export-json "$out/$v-noop.json" "$self _build $d $v"
    hyperfine -N --style basic --warmup 1 --runs "${RUNS_INCR:-10}" \
      --prepare "$self _edit $d $v base" --export-json "$out/$v-incr.json" "$self _build $d $v"
    has_leaf "$d" || continue
    hyperfine -N --style basic --warmup 1 --runs "${RUNS_INCR:-10}" \
      --prepare "$self _edit $d $v leaf" --export-json "$out/$v-leaf.json" "$self _build $d $v"
  done
  echo "resultados em ${out#"$LAB"/}"
}

invalid_service_language() { die "linguagem de serviço inválida: recebido '$1', esperado go ou rust"; }

service_edit_line() {
  local file=$1 line count
  if ! line=$(grep -F '// EDIT-SERVICE' "$file"); then
    die "marcador de serviço inválido em $file: recebido 0, esperado 1 marcador // EDIT-SERVICE"
  fi
  if [[ $line == *$'\n'* ]]; then
    count=$(printf '%s\n' "$line" | wc -l)
    die "marcador de serviço inválido em $file: recebido $count, esperado 1 marcador // EDIT-SERVICE"
  fi
  printf '%s\n' "${line#"${line%%[![:blank:]]*}"}"
}

service_edit_step() {
  local file=$1 line=$2 expression=$3 suffix=$4
  local pattern="^$expression <= ([1-9][0-9]*) - ([1-9][0-9]*)$suffix // EDIT-SERVICE\$"
  if [[ $line == "$expression < 1$suffix // EDIT-SERVICE" ]]; then
    echo 0
  elif [[ $line =~ $pattern && ${BASH_REMATCH[1]} == "${BASH_REMATCH[2]}" ]]; then
    echo "${BASH_REMATCH[1]}"
  else
    die "edição de serviço desconhecida em $file: recebido '$line', esperado '$expression < 1$suffix // EDIT-SERVICE' ou '$expression <= N - N$suffix // EDIT-SERVICE' com N inteiro positivo"
  fi
}

cmd_service_edit() {
  local d=$1 lang=$2 action=$3 file expression suffix line replacement step
  case $lang in
    go) file="$d/internal/pricing/pricing.go"; expression='invalidPrice := priceCents'; suffix='' ;;
    rust) file="$d/pricing/src/lib.rs"; expression='let invalid_price = price_cents'; suffix=';' ;;
    *) invalid_service_language "$lang" ;;
  esac
  line=$(service_edit_line "$file")
  step=$(service_edit_step "$file" "$line" "$expression" "$suffix")
  case $action in
    apply) ((step == 0)) || return 0; step=1 ;;
    revert) ((step != 0)) || return 0; step=0 ;;
    next) step=$((step + 1)) ;;
    *) die "ação de edição inválida: recebido '$action', esperado apply, revert ou next" ;;
  esac
  # Cada texto deve ser novo para evitar acertos no cache de compilação do Go.
  replacement="$expression < 1$suffix // EDIT-SERVICE"
  if ((step > 0)); then replacement="$expression <= $step - $step$suffix // EDIT-SERVICE"; fi
  sed -i "s|$line\$|$replacement|" "$file"
}

# Uma instância descartável por execução, com porta local escolhida pelo Docker.
service_db_up() {
  compose=(docker compose -f "$LAB/services/docker-compose.yml" -p "compile-lab-$BASHPID-$RANDOM")
  "${compose[@]}" up -d --wait --wait-timeout 60
  local address
  address=$("${compose[@]}" port postgres 5432)
  [[ $address =~ ^127\.0\.0\.1:[0-9]+$ ]] ||
    die "endereço do Postgres inválido: recebido '$address', esperado 127.0.0.1:<porta>"
  "${compose[@]}" exec -T postgres createdb -U items items_go
  "${compose[@]}" exec -T postgres createdb -U items items_rust
  export GO_DATABASE_URL="postgres://items:items@$address/items_go?sslmode=disable"
  export RUST_DATABASE_URL="postgres://items:items@$address/items_rust?sslmode=disable"
}

service_cleanup() {
  if (( ${#compose[@]} )); then "${compose[@]}" down -v || true; fi
  rm -rf "$tmp"
}

cmd_service_verify() (
  local tmp compose=()
  tmp=$(mktemp -d)
  trap service_cleanup EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM
  service_db_up
  (cd "$LAB/services/go-items" && export DATABASE_URL="$GO_DATABASE_URL" &&
    go test -count=1 -v ./... && go build -o "$tmp/go-items" .)
  (cd "$LAB/services/rust-items" && export DATABASE_URL="$RUST_DATABASE_URL" CARGO_TARGET_DIR="$PWD/target" &&
    cargo +stable test --locked --workspace -- --nocapture && cargo +stable build --locked)
  "$LAB/services/contract_test.sh" "$tmp/go-items" "$LAB/services/rust-items/target/debug/rust-items"
)

cmd_service_clean() (
  local d=$1 lang=$2
  case $lang in
    go)
      cd "$d"
      export GOFLAGS= GOWORK=off GOPROXY=off GOSUMDB=off GOTOOLCHAIN=local
      go_clean "$d"
      rm -rf "$d/test-bin"
      ;;
    rust) rust_clean "$d" ;;
    *) invalid_service_language "$lang" ;;
  esac
)

service_cycle_go() {
  local d=$1 scenario=$2
  export DATABASE_URL="${GO_DATABASE_URL:-${DATABASE_URL:-}}"
  export GOCACHE="$d/gocache" GOFLAGS= GOWORK=off GOPROXY=off GOSUMDB=off GOTOOLCHAIN=local
  go_build "$d"
  case $scenario in
    clean | noop) go test -c -o "$d/test-bin/" ./... ;;
    incr) go test -count=1 ./internal/pricing ;;
    incr-test-all) go test -count=1 ./... ;;
  esac
}

service_cycle_rust() {
  local d=$1 scenario=$2
  export DATABASE_URL="${RUST_DATABASE_URL:-${DATABASE_URL:-}}"
  export CARGO_TARGET_DIR="$d/target" CARGO_BUILD_RUSTC_WRAPPER= RUSTC_WRAPPER= RUSTC_WORKSPACE_WRAPPER=
  cargo +stable build --offline --locked -q
  case $scenario in
    clean | noop) cargo +stable test --offline --locked --workspace --no-run -q ;;
    incr) cargo +stable test --offline --locked -p rust-items-pricing -q ;;
    incr-test-all) cargo +stable test --offline --locked --workspace -q ;;
  esac
}

cmd_service_cycle() (
  local d=$1 lang=$2 scenario=$3
  case $scenario in
    clean | noop | incr | incr-test-all) ;;
    *) die "ciclo de serviço inválido: recebido '$scenario', esperado clean, noop, incr ou incr-test-all" ;;
  esac
  cd "$d"
  case $lang in
    go) service_cycle_go "$d" "$scenario" ;;
    rust) service_cycle_rust "$d" "$scenario" ;;
    *) invalid_service_language "$lang" ;;
  esac
)

service_copy_and_fetch() {
  local tmp=$1 source_dir="$LAB/services"
  # As edições e os caches ficam nas cópias, mesmo se uma medição falhar.
  mkdir "$tmp/go-items" "$tmp/rust-items"
  cp -a "$source_dir"/go-items/{go.mod,go.sum,main.go,internal} "$tmp/go-items/"
  cp -a "$source_dir"/rust-items/{Cargo.toml,Cargo.lock,build.rs,migrations,src,tests} "$tmp/rust-items/"
  mkdir "$tmp/rust-items/pricing"
  cp -a "$source_dir"/rust-items/pricing/{Cargo.toml,src} "$tmp/rust-items/pricing/"
  (cd "$tmp/go-items" && GOFLAGS= GOWORK=off GOTOOLCHAIN=local go mod download)
  (cd "$tmp/rust-items" && cargo +stable fetch --locked)
}

service_measure_cycle() {
  local d=$1 lang=$2 scenario=$3 output=$4 self="$LAB/lab.sh"
  local runs=${RUNS_INCR:-10} prepare command setup=(--warmup 1)
  case $scenario in
    clean)
      runs=${RUNS_CLEAN:-5}
      printf -v prepare '%q ' "$self" _service-clean "$d" "$lang"
      setup=(--prepare "$prepare")
      ;;
    incr | incr-test-all)
      printf -v prepare '%q ' "$self" _service-edit "$d" "$lang" next
      setup+=(--prepare "$prepare")
      ;;
  esac
  printf -v command '%q ' "$self" _service-cycle "$d" "$lang" "$scenario"
  # Sem --metrics: o hyperfine recusa a métrica que o kernel bloqueia e, sem lista, grava as disponíveis.
  hyperfine -N --style basic --runs "$runs" "${setup[@]}" --export-json "$output" "$command"
}

service_measure() {
  local tmp=$1 out=$2 lang variant scenario
  machine_metadata > "$out/machine.txt"
  : > "$out/versions.txt"
  for lang in go rust; do
    variant=$lang
    if [ "$lang" = rust ]; then variant=rust-llvm; fi
    echo "== $variant: $(version_of "$variant")" | tee -a "$out/versions.txt"
    for scenario in clean noop incr incr-test-all; do
      service_measure_cycle "$tmp/$lang-items" "$lang" "$scenario" "$out/$variant-$scenario.json"
    done
  done
}

cmd_service_run() (
  local tmp compose=() out
  mkdir -p "$LAB/work"
  tmp=$(mktemp -d "$LAB/work/service.XXXXXX")
  trap service_cleanup EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM
  service_copy_and_fetch "$tmp"
  service_db_up
  out="$LAB/results/$(date +%Y-%m-%d)-$(hostname -s)-service"
  mkdir -p "$out"
  service_measure "$tmp" "$out"
  echo "resultados em ${out#"$LAB"/}"
)

# Mediana de um campo das medições do hyperfine 2 (o JSON dele não traz mais a mediana pronta).
# "-" quando a máquina não expõe a métrica, como os contadores de CPU bloqueados pelo kernel.
median_of() {
  jq -r --arg k "$2" '[.results[0].measurements[][$k].value | values] | sort
    | if length == 0 then "-" else .[(length / 2 | floor)] end' "$1"
}

print_median_cell() {
  local file=$1 key=$2 divisor=$3 digits=$4 value
  value=$(median_of "$file" "$key")
  if [ "$value" = - ]; then printf ' | -'; return; fi
  LC_NUMERIC=C printf " | %.${digits}f" "$(echo "$value / $divisor" | bc -l)"
}

# Instruções de CPU variam bem menos que o tempo de relógio numa máquina com outras cargas:
# METRIC=instructions troca as colunas de cenário de segundos para bilhões de instruções.
cmd_report() {
  local dir=${1:?pasta de resultado} v s scenarios=(clean noop incr) extra_col="" incr_col="mudou 1 linha"
  local key=time_wall_clock unit=s div=1
  if [ "${METRIC:-time}" = instructions ]; then key=instructions unit=bi div=1000000000; fi
  [ -d "$dir" ] || dir="$LAB/results/$dir"
  if [[ ${dir%/} == *-service ]] || compgen -G "$dir/*-incr-test-all.json" >/dev/null; then
    scenarios+=(incr-test-all)
    extra_col=" edição e suíte completa ($unit) |"
    incr_col="edição e testes unitários"
  elif compgen -G "$dir/*-leaf.json" >/dev/null; then
    scenarios+=(leaf)
    extra_col=" mudou a folha ($unit) |"
    incr_col="mudou a base"
  fi
  echo "| variante | limpo ($unit) | sem mudança ($unit) | $incr_col ($unit) |$extra_col RAM pico, limpo (MiB) | instruções, limpo (bi) |"
  echo "|---|---:|---:|---:|${extra_col:+---:|}---:|---:|"
  for v in "${ALL_VARIANTS[@]}"; do
    # A variante aparece quando todos os JSONs estiverem disponíveis e válidos.
    for s in "${scenarios[@]}"; do
      jq -e . "$dir/$v-$s.json" >/dev/null 2>&1 || continue 2
    done
    printf '| %s' "$v"
    for s in "${scenarios[@]}"; do print_median_cell "$dir/$v-$s.json" "$key" "$div" 2; done
    print_median_cell "$dir/$v-clean.json" memory_peak_resident 1048576 0
    print_median_cell "$dir/$v-clean.json" instructions 1000000000 1
    printf ' |\n'
  done
}

case ${1:-} in
  gen) shift; cmd_gen "$@" ;;
  gen-multi) shift; cmd_gen_multi "$@" ;;
  verify) shift; cmd_verify "$@" ;;
  run) shift; cmd_run "$@" ;;
  service-verify) cmd_service_verify ;;
  service-run) cmd_service_run ;;
  report) shift; cmd_report "$@" ;;
  variants) for v in "${ALL_VARIANTS[@]}"; do available "$v" && echo "$v" || echo "$v (ausente)"; done ;;
  _build) cmd_build "$2" "$3" ;;
  _clean) cmd_clean "$2" "$3" ;;
  _edit) cmd_edit "$2" "$3" "${4:-base}" ;;
  _service-edit) cmd_service_edit "$2" "$3" "$4" ;;
  _service-clean) cmd_service_clean "$2" "$3" ;;
  _service-cycle) cmd_service_cycle "$2" "$3" "$4" ;;
  *) sed -n '2,13p' "$0" | sed 's/^# \{0,1\}//'; exit 64 ;;
esac

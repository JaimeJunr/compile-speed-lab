#!/usr/bin/env bash
# O relatório escreve "-" quando a máquina não expõe a métrica, em vez de inventar um zero.
set -euo pipefail
LAB=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -r "$tmp"' EXIT

# Três medições fora de ordem: a mediana é 2 s, 100 MiB e 5 bilhões de instruções.
write_results() {
  local dir=$1 counters=$2 variant scenario
  mkdir "$dir"
  for variant in go rust-llvm; do
    for scenario in clean noop incr incr-test-all; do
      jq -n --argjson counters "$counters" '{results: [{measurements: [3, 1, 2 | {
          time_wall_clock: {value: ., unit: "second"},
          memory_peak_resident: {value: (. * 52428800), unit: "byte"}
        } + if $counters then {instructions: {value: (. * 2500000000)}} else {} end]}]}' \
        > "$dir/$variant-$scenario.json"
    done
  done
}

expect_row() {
  local metric=$1 dir=$2 wanted=$3 got
  got=$(METRIC=$metric "$LAB/lab.sh" report "$dir" | grep '^| go ')
  if [ "$got" != "$wanted" ]; then
    echo "FALHOU $(basename "$dir"), METRIC=$metric: recebido '$got', esperado '$wanted'"
    exit 1
  fi
}

write_results "$tmp/com-service" true
expect_row time "$tmp/com-service" '| go | 2.00 | 2.00 | 2.00 | 2.00 | 100 | 5.0 |'
expect_row instructions "$tmp/com-service" '| go | 5.00 | 5.00 | 5.00 | 5.00 | 100 | 5.0 |'
write_results "$tmp/sem-service" false
expect_row time "$tmp/sem-service" '| go | 2.00 | 2.00 | 2.00 | 2.00 | 100 | - |'
expect_row instructions "$tmp/sem-service" '| go | - | - | - | - | 100 | - |'
echo "ok relatório: mediana com contadores e '-' sem eles"

#!/usr/bin/env bash
# A edição troca uma linha da regra e a reversão recupera todos os arquivos.
set -euo pipefail
LAB=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

mkdir -p "$tmp/go/internal/pricing" "$tmp/rust/src"
printf 'if priceCents < 1 { // EDIT-SERVICE\n' > "$tmp/go/internal/pricing/pricing.go"
printf '    if price_cents < 1 { // EDIT-SERVICE\n' > "$tmp/rust/src/pricing.rs"

fail=0
for lang in go rust; do
  d="$tmp/$lang"
  printf 'arquivo vizinho\n' > "$d/neighbor.txt"
  cp -r "$d" "$d.antes"
  if ! "$LAB/lab.sh" _service-edit "$d" "$lang" apply; then
    echo "FALHOU $lang: a edição não pôde ser aplicada"
    fail=1
    continue
  fi
  changed=$(diff -rq "$d.antes" "$d" | wc -l || true)
  if [ "$changed" -ne 1 ]; then
    echo "FALHOU $lang: mudou $changed arquivos, esperado 1"
    fail=1
    continue
  fi
  cp -r "$d" "$d.editado"
  "$LAB/lab.sh" _service-edit "$d" "$lang" apply
  diff -rq "$d.editado" "$d"
  "$LAB/lab.sh" _service-edit "$d" "$lang" toggle
  diff -rq "$d.antes" "$d"
  "$LAB/lab.sh" _service-edit "$d" "$lang" toggle
  diff -rq "$d.editado" "$d"
  "$LAB/lab.sh" _service-edit "$d" "$lang" revert
  diff -rq "$d.antes" "$d"
  "$LAB/lab.sh" _service-edit "$d" "$lang" revert
  diff -rq "$d.antes" "$d"
  echo "ok $lang: 1 de 2 arquivos alterado, alternância e reversão verificadas"
done
exit "$fail"

#!/usr/bin/env bash
# A edição troca uma linha da regra e a reversão recupera todos os arquivos.
set -euo pipefail
LAB=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

fail=0
for lang in go rust; do
  d="$tmp/$lang"
  mkdir "$d"
  (cd "$LAB/services/$lang-items" && tar --exclude='./target' -cf - .) | tar -xf - -C "$d"
  files=$(find "$d" -type f -printf '.' | wc -c)
  case $lang in
    go) file=internal/pricing/pricing.go ;;
    rust) file=src/pricing.rs ;;
  esac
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
  grep -E 'price(Cents|_cents) <= 0;? // EDIT-SERVICE$' "$d/$file" >/dev/null
  lines=$(diff "$d.antes/$file" "$d/$file" | grep -cE '^[<>]' || true)
  [ "$lines" -eq 2 ] || { echo "FALHOU $lang: esperado substituir uma linha em $file"; exit 1; }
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
  echo "ok $lang: 1 de $files arquivos alterado em uma linha, alternância e reversão verificadas"
done
exit "$fail"

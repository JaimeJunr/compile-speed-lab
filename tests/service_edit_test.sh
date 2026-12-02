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
    rust) file=pricing/src/lib.rs ;;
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
  cp -r "$d" "$d.editado"
  "$LAB/lab.sh" _service-edit "$d" "$lang" apply
  diff -rq "$d.editado" "$d"
  for step in 1 2 3; do
    if [ "$step" -gt 1 ]; then "$LAB/lab.sh" _service-edit "$d" "$lang" next; fi
    if ! grep -Eq "price(Cents|_cents) <= $step - $step;? // EDIT-SERVICE\$" "$d/$file"; then
      echo "FALHOU $lang, edição $step: expressão inédita ausente em $file"
      exit 1
    fi
    changed=$(diff -rq "$d.antes" "$d" | wc -l || true)
    lines=$(diff "$d.antes/$file" "$d/$file" | grep -cE '^[<>]' || true)
    if [ "$changed" -ne 1 ] || [ "$lines" -ne 2 ]; then
      echo "FALHOU $lang, edição $step: esperado substituir uma linha em $file"
      exit 1
    fi
  done
  "$LAB/lab.sh" _service-edit "$d" "$lang" revert
  diff -rq "$d.antes" "$d"
  "$LAB/lab.sh" _service-edit "$d" "$lang" revert
  diff -rq "$d.antes" "$d"
  echo "ok $lang: 3 edições distintas de uma linha em 1 de $files arquivos, aplicação e reversão idempotentes"
done
exit "$fail"

#!/usr/bin/env bash
# Baixa as ferramentas do teste para um diretório só dele, sem instalar nada no sistema.
# Uso: blood-check/setup.sh [diretório]   (padrão: ~/.cache/blood-check)
set -euo pipefail

TOOLS="${1:-$HOME/.cache/blood-check}"
BLOOD_VERSION=0.0.19
BLOOD_SHA256=1ed9c1a22f26a5de04901a0cd2ac4e5dc86fc74dc1151231d30cc01f88a1b9c8
RUST_VERSION=1.100.1 # a mesma do benchmark publicado
BENCH_COMMIT=a093f1b164ce82a11b5e2d418816631dace3a19e
RAW="https://raw.githubusercontent.com/anomalyco/blood-benchmarks/$BENCH_COMMIT/benches/compile-scale"

mkdir -p "$TOOLS/upstream"

get_blood() {
  [ -x "$TOOLS/blood/blood" ] && return
  local archive="$TOOLS/blood.tar.gz"
  curl -fsSL -o "$archive" "https://github.com/anomalyco/blood/releases/download/v$BLOOD_VERSION/blood-$BLOOD_VERSION-linux-x86_64.tar.gz"
  echo "$BLOOD_SHA256  $archive" | sha256sum -c --quiet
  mkdir -p "$TOOLS/blood"
  tar xzf "$archive" -C "$TOOLS/blood"
  rm "$archive"
}

get_rust() {
  [ -x "$TOOLS/cargo/bin/cargo" ] && return
  local init="$TOOLS/rustup-init" base=https://static.rust-lang.org/rustup/dist/x86_64-unknown-linux-gnu/rustup-init
  curl -fsSL -o "$init" "$base"
  echo "$(curl -fsSL "$base.sha256" | cut -d' ' -f1)  $init" | sha256sum -c --quiet
  chmod +x "$init"
  RUSTUP_HOME="$TOOLS/rustup" CARGO_HOME="$TOOLS/cargo" "$init" -y -q --no-modify-path \
    --profile minimal --default-toolchain "$RUST_VERSION"
}

get_upstream() {
  curl -fsSL -o "$TOOLS/upstream/gen_matrix.py" "$RAW/gen_matrix.py"
  curl -fsSL -o "$TOOLS/upstream/run_matrix.py" "$RAW/run_matrix.py"
}

get_blood & p1=$!
get_rust & p2=$!
get_upstream & p3=$!
wait $p1
wait $p2
wait $p3

BLOOD_TOOLCHAIN=local "$TOOLS/blood/blood" --version
RUSTUP_HOME="$TOOLS/rustup" CARGO_HOME="$TOOLS/cargo" "$TOOLS/cargo/bin/rustc" --version

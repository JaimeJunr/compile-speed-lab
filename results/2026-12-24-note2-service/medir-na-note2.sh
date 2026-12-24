#!/usr/bin/env bash
# Espera a máquina ficar livre, mede e registra a CPU gasta por outros processos durante a medição.
set -euo pipefail
export PATH="$HOME/.local/share/mise/installs/go/1.27.4/bin:$HOME/.local/bin:$HOME/.cargo/bin:$PATH"
cd "$(dirname "$0")"
own_cgroup=/sys/fs/cgroup$(cut -d: -f3 /proc/self/cgroup)
samples=$PWD/amostras.tsv

busy_ticks() { awk '/^cpu /{print $2+$3+$4+$7+$8+$9; exit}' /proc/stat; }
usage_usec() { awk '/^usage_usec/{s+=$2} END{print s+0}' "$@" /dev/null; }
container_files() { ls /sys/fs/cgroup/system.slice/docker-*.scope/cpu.stat 2>/dev/null || true; }
# Imprime: hora, CPUs do lab, CPUs do Postgres, CPUs dos outros, carga e temperatura do processador.
sample() {
  local seconds=$1 t0 t1 o0 o1 d0 d1
  t0=$(busy_ticks); o0=$(usage_usec "$own_cgroup/cpu.stat"); d0=$(usage_usec $(container_files))
  sleep "$seconds"
  t1=$(busy_ticks); o1=$(usage_usec "$own_cgroup/cpu.stat"); d1=$(usage_usec $(container_files))
  awk -v now="$(date +%s)" -v s="$seconds" -v t="$((t1 - t0))" -v o="$((o1 - o0))" -v d="$((d1 - d0))" \
    -v l="$(cut -d' ' -f1 /proc/loadavg)" -v c="$(cat /sys/class/thermal/thermal_zone*/temp | sort -n | tail -1)" \
    'BEGIN{o/=1e6*s; d=(d<0?0:d)/(1e6*s); f=t/100/s-o-d; printf "%d\t%.2f\t%.2f\t%.2f\t%s\t%.0f\n", now, o, d, (f<0?0:f), l, c/1000}'
}
other_jobs() {
  systemctl --user list-units 'frota-job-*' --no-pager --plain --no-legend | grep -vcF "$(basename "$own_cgroup")" || true
}

waited=0
until [ "$(other_jobs)" -eq 0 ] && [ "$(sample 10 | awk -F'\t' '{print ($4 < 0.3)}')" -eq 1 ]; do
  ((waited < 2400)) || { echo "a máquina não ficou livre em 40 min; não medi"; exit 75; }
  sleep 10; waited=$((waited + 20))
done
echo "máquina livre em $(date -Is), depois de ${waited}s de espera"
(while :; do sample 5; done) > "$samples" &
sampler=$!
trap 'kill "$sampler" 2>/dev/null || true' EXIT
go version; cargo +stable --version; hyperfine --version
heavy-run ./lab.sh service-run
echo "fim da medição em $(date -Is)"

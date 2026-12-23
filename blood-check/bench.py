#!/usr/bin/env python3
"""Compara `blood check` com `cargo check` depois de uma edição pequena.

O gerador dos projetos e as edições são os do benchmark do Blood (anomalyco/blood-benchmarks,
compile-scale), baixados pelo setup.sh num commit fixo. Diferenças para o original: as duas
ferramentas se alternam a cada rodada, há mais repetições, o tempo de CPU é registrado e um
controle confere que as duas recusam os mesmos programas errados.
"""
from __future__ import annotations

import argparse
import json
import os
import platform
import shutil
import statistics
import subprocess
import sys
import time
from pathlib import Path
from typing import Callable

TOOLS = Path(os.environ.get("BLOOD_CHECK_TOOLS", Path.home() / ".cache/blood-check"))
# O run_matrix.py lê estas variáveis na importação.
os.environ["BLOOD_BIN"] = str(TOOLS / "blood/blood")
os.environ["BLOOD_STD_STORE"] = str(TOOLS / "blood/std-store")
os.environ["CARGO_HOME"] = str(TOOLS / "cargo")
os.environ["RUSTUP_HOME"] = str(TOOLS / "rustup")
os.environ["PATH"] = f"{TOOLS / 'cargo/bin'}:{os.environ['PATH']}"
sys.path.insert(0, str(TOOLS / "upstream"))

import gen_matrix as gen  # noqa: E402
import run_matrix as up  # noqa: E402

Sample = dict[str, float]

ARMS = {"blood": "blood", "cargo": "rust"}
JOBS = str(len(os.sched_getaffinity(0)))
BREAK_LINE = {
    "blood": "    let salt: u64 = true // EDIT_BODY_MARKER",
    "rust": "    let salt: u64 = true; // EDIT_BODY_MARKER",
}


class Project:
    """Um projeto gerado e o cache de uma das ferramentas."""

    def __init__(self, arm: str, scale: str, workspace: Path, cache: Path) -> None:
        self.arm, self.lang, self.cache = arm, ARMS[arm], cache
        self.root = workspace / self.lang
        packages = gen.SCALES[scale]["packages"]
        mid = packages // 2
        self.mid_name = gen.pkg_name(mid)
        self.files = {
            "mid": up.edit_file_path(self.root, self.lang, self.mid_name),
            "next": up.edit_file_path(self.root, self.lang, gen.pkg_name(mid + 1)),
            "leaf": up.edit_file_path(self.root, self.lang, gen.pkg_name(packages - 1)),
        }
        self.original = {key: path.read_text() for key, path in self.files.items()}

    def write(self, key: str, text: str) -> None:
        up.write_advance_mtime(self.files[key], text)

    def restore(self) -> None:
        for key, path in self.files.items():
            if path.read_text() != self.original[key]:
                self.write(key, self.original[key])

    def command(self) -> list[str]:
        if self.arm == "blood":
            return [up.BLOOD_BIN, "--db", str(self.cache / "db"), "check"]
        return ["cargo", "check", "--quiet", "--offline", "--workspace"]

    def environment(self) -> dict[str, str]:
        env = up.make_env(self.arm, self.cache)
        if self.arm == "blood":
            env.update(BLOOD_JOBS=JOBS, BLOOD_THREADS=JOBS, BLOOD_TOOLCHAIN="local")
        else:
            env["CARGO_BUILD_JOBS"] = JOBS
        return env

    def check(self, expect_ok: bool = True) -> Sample:
        env, log = self.environment(), self.cache / "output.txt"
        with open(log, "wb") as output:
            start = time.monotonic_ns()
            process = subprocess.Popen(self.command(), cwd=self.root, env=env, stdout=output, stderr=output)
            _, status, usage = os.wait4(process.pid, 0)
            elapsed = (time.monotonic_ns() - start) / 1e6
        code = os.waitstatus_to_exitcode(status)
        if (code == 0) != expect_ok:
            expected = "0" if expect_ok else "diferente de 0"
            raise RuntimeError(f"{self.arm}: saída {code}, esperada {expected}\n{log.read_text(errors='replace')[:2000]}")
        return {"ms": round(elapsed, 2), "cpu_ms": round((usage.ru_utime + usage.ru_stime) * 1e3, 2),
                "rss_mib": usage.ru_maxrss // 1024}


def edit_nothing(project: Project, n: int) -> None:
    return None


def edit_comment(project: Project, n: int) -> None:
    project.write("mid", up.apply_comment_edit(project.original["mid"], 1000 + n))


def edit_leaf(project: Project, n: int) -> None:
    project.write("leaf", up.apply_body_edit(project.original["leaf"], project.lang, 300001 + 2 * n))


def edit_mid(project: Project, n: int) -> None:
    project.write("mid", up.apply_body_edit(project.original["mid"], project.lang, 400001 + 2 * n))


def edit_signature(project: Project, n: int) -> None:
    # Alterna i64 e u64: sem isso só a primeira rodada mudaria a assinatura de verdade.
    if n % 2:
        project.restore()
        return
    project.write("mid", up.apply_sig_edit_def(project.original["mid"], project.lang, 500007 + 2 * n))
    project.write("next", up.apply_sig_edit_call(project.original["next"], project.lang, project.mid_name))


SCENARIOS: dict[str, Callable[[Project, int], None]] = {
    "sem_mudanca": edit_nothing,
    "comentario_meio": edit_comment,
    "corpo_folha": edit_leaf,
    "corpo_meio": edit_mid,
    "assinatura_meio": edit_signature,
}


def alternate(projects: list[Project], rounds: int, step: Callable[[Project, int], Sample]) -> dict[str, list[Sample]]:
    """Inverte a ordem a cada rodada, para o aquecimento da máquina não favorecer uma ferramenta."""
    samples: dict[str, list[Sample]] = {p.arm: [] for p in projects}
    for n in range(rounds):
        for project in projects if n % 2 == 0 else projects[::-1]:
            samples[project.arm].append(step(project, n))
    return samples


def check_from_scratch(project: Project, n: int) -> Sample:
    shutil.rmtree(project.cache, ignore_errors=True)
    project.cache.mkdir(parents=True)
    return project.check()


def reset(projects: list[Project]) -> None:
    for project in projects:
        project.restore()
        project.check()


def measure_edit(projects: list[Project], name: str, runs: int) -> dict[str, list[Sample]]:
    def edit_and_check(project: Project, n: int) -> Sample:
        SCENARIOS[name](project, n)
        return project.check()

    reset(projects)
    samples = alternate(projects, runs + 1, edit_and_check)
    reset(projects)
    return samples


def error_control(projects: list[Project]) -> str:
    """As duas ferramentas precisam recusar os mesmos programas errados, com o cache quente."""
    for project in projects:
        for key in ("leaf", "mid"):
            lines = [BREAK_LINE[project.lang] if "EDIT_BODY_MARKER" in line else line
                     for line in project.original[key].splitlines()]
            project.write(key, "\n".join(lines) + "\n")
            project.check(expect_ok=False)
            project.restore()
        project.write("mid", up.apply_sig_edit_def(project.original["mid"], project.lang, 600007))
        project.check(expect_ok=False)
    reset(projects)
    return "ok: tipo errado na folha, tipo errado no meio e assinatura que quebra o dependente"


def summarize(samples: list[Sample], skip_first: bool) -> dict[str, object]:
    kept = samples[1:] if skip_first else samples
    times = [s["ms"] for s in kept]
    summary: dict[str, object] = {
        "median_ms": round(statistics.median(times), 2), "min_ms": min(times), "max_ms": max(times),
        "median_cpu_ms": round(statistics.median(s["cpu_ms"] for s in kept), 2),
        "peak_rss_mib": max(s["rss_mib"] for s in kept), "samples": kept,
    }
    if skip_first:
        summary["first"] = samples[0]
    return summary


def report_line(scale: str, name: str, row: dict[str, dict[str, object]]) -> None:
    blood, cargo = (float(str(row[arm]["median_ms"])) for arm in ("blood", "cargo"))
    print(f"{scale:7} {name:16} blood {blood:10.1f} ms  cargo {cargo:10.1f} ms  {cargo / blood:6.1f}x",
          file=sys.stderr, flush=True)


def run_scale(scale: str, work: Path, runs: int, cold_runs: int) -> dict[str, object]:
    workspace = work / f"ws_{scale}"
    if not (workspace / "manifest.json").exists():
        gen.generate_scale(scale, workspace, sorted(ARMS.values()))
    projects = [Project(arm, scale, workspace, work / f"cache_{scale}_{arm}") for arm in ARMS]
    rows: dict[str, dict[str, dict[str, object]]] = {}
    raw = alternate(projects, cold_runs, check_from_scratch)
    rows["do_zero"] = {arm: summarize(s, skip_first=False) for arm, s in raw.items()}
    report_line(scale, "do_zero", rows["do_zero"])
    control = error_control(projects)
    for name in SCENARIOS:
        raw = measure_edit(projects, name, runs)
        rows[name] = {arm: summarize(s, skip_first=True) for arm, s in raw.items()}
        report_line(scale, name, rows[name])
    return {"error_control": control, "scenarios": rows}


def tool_version(command: list[str]) -> str:
    env = {**os.environ, "BLOOD_TOOLCHAIN": "local"}
    return subprocess.run(command, capture_output=True, text=True, env=env, check=True).stdout.strip()


def machine() -> dict[str, object]:
    with open("/proc/cpuinfo") as cpuinfo:
        cpu = next(line.split(":")[1].strip() for line in cpuinfo if line.startswith("model name"))
    return {"date": time.strftime("%Y-%m-%d"), "cpu": cpu, "kernel": platform.release(), "jobs": int(JOBS),
            "load_1m_before": round(os.getloadavg()[0], 2), "blood": tool_version([up.BLOOD_BIN, "--version"]),
            "rustc": tool_version(["rustc", "--version"])}


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--scales", default="small,medium,large")
    parser.add_argument("--runs", type=int, default=10)
    parser.add_argument("--cold-runs", type=int, default=3)
    parser.add_argument("--work", type=Path, default=TOOLS / "work")
    parser.add_argument("--out", type=Path, required=True, help="pasta dos JSON, um por tamanho")
    args = parser.parse_args()
    args.out.mkdir(parents=True, exist_ok=True)
    for scale in args.scales.split(","):
        report = {**machine(), "scale": scale, **run_scale(scale, args.work, args.runs, args.cold_runs)}
        (args.out / f"{scale}.json").write_text(json.dumps(report, indent=1, ensure_ascii=False) + "\n")


if __name__ == "__main__":
    main()

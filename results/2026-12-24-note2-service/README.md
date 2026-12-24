# Serviço real, Go x Rust (note2, 2026-12-24)

Medido com `medir-na-note2.sh`, que espera a máquina ficar livre, roda `./lab.sh service-run` pela fila `heavy-run` e grava a cada 5 segundos a CPU gasta por outros processos. Código medido: commit `688db07` do [PR #6](https://github.com/JaimeJunr/compile-speed-lab/pull/6).

- **Máquina:** Intel i5-1135G7 (4 núcleos, 8 threads), na tomada, governador `performance`. O `heavy-run` prende o processo às CPUs 0-3, uma thread por núcleo: os números valem para 4 CPUs, não para o notebook inteiro.
- **Rodadas:** a `rodada1` mede o Go e depois o Rust. A `rodada2` troca a ordem, para separar o efeito da linguagem do efeito de calor e de cache. A troca foi numa linha da cópia do `lab.sh` (`for lang in rust go`).
- **Só tempo e RAM:** a note2 bloqueia os contadores de CPU (`perf_event_paranoid=4`).

Mediana de cada rodada, em segundos (5 execuções no `clean`, 10 nos outros):

| ciclo | Go, rodada 1 | Go, rodada 2 | Rust, rodada 1 | Rust, rodada 2 |
|---|---:|---:|---:|---:|
| `clean` | 5.64 | 5.91 | 21.20 | 21.39 |
| `noop` | 0.149 | 0.156 | 0.222 | 0.230 |
| `incr` | 0.182 | 0.181 | 0.588 | 0.584 |
| `incr-test-all` | 0.425 | 0.425 | 0.886 | 0.890 |

- **Interferência:** os outros processos gastaram no máximo 0,15 CPU na rodada 1 e 0,21 na rodada 2 (`cpu-dos-outros.tsv`: hora, CPUs do laboratório, do Postgres e dos outros processos, carga e temperatura máxima em °C).
- **Calor:** o processador chegou perto de 100 °C no build limpo das duas linguagens.
- **Execuções fora da curva no Rust:** 1,17 s no `incr` e 1,18 s no `incr-test-all` da rodada 1, e três execuções de 0,45 a 0,68 s no `noop` da rodada 2. A causa não foi investigada, e a mediana não muda com elas.
- **Doctests:** o `cargo test` procura exemplos na documentação mesmo quando não há nenhum. Sem mudança no código, isso custou 0,015 s nos testes da regra de preço (0,081 contra 0,066 s) e 0,046 s na suíte completa (0,158 contra 0,112 s), mediana de 10 execuções. Não explica a diferença entre as linguagens.

Para ver a tabela do laboratório: `./lab.sh report 2026-12-24-note2-service/rodada1`.

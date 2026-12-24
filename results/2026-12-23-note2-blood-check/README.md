# `blood check` contra `cargo check` depois de uma edição (note2, 2026-12-23)

Repete a parte de checagem do [benchmark `compile-scale` do Blood](https://github.com/anomalyco/blood-benchmarks/blob/a093f1b164ce82a11b5e2d418816631dace3a19e/benches/compile-scale/BUILD.md), que publica 78 ms contra 541 ms ao mudar uma linha em cerca de 1 milhão.

Máquina: note2, Intel i5-1135G7, processo preso a 4 das 8 threads, na tomada, carga abaixo de 1. Versões: Blood 0.0.19 (o publicado usou a 0.0.17, que não tem pacote para baixar) e `rustc 1.100.1` (a mesma).

## Como rodar

```bash
blood-check/setup.sh                      # baixa Blood, Rust e o gerador para ~/.cache/blood-check
blood-check/bench.py --out results/<pasta>   # small, medium e large
```

Os projetos e as edições vêm do gerador deles, num commit fixo. Mudou em relação ao original: as duas ferramentas se alternam a cada rodada, há mais repetições (10 no pequeno e no médio, 6 no grande) e o tempo de CPU é gravado.

Antes de medir, duas conferências:

- **As duas checam de verdade.** Com o cache quente, ambas recusaram um tipo errado na folha, um tipo errado no meio da cadeia e uma assinatura que quebra o pacote dependente, nos três tamanhos.
- **O programa é o mesmo.** Os binários de Blood e Rust imprimem o número publicado por eles, antes e depois da edição no meio (conferido no pequeno e no médio, em outra máquina; o grande não foi compilado).

## Resultado

Projeto grande: 50 pacotes em fila (cada um depende do anterior), 4.500 arquivos, 1,04 milhão de linhas. Mediana.

| cenário | Blood | cargo | aqui | publicado |
|---|---:|---:|---:|---:|
| do zero (2 rodadas) | 10,2 s | 23,3 s | 2,3x | 2,1x |
| sem mudança | 12,5 ms | 121 ms | 9,7x | 6,4x |
| corpo de função, último pacote | 53 ms | 285 ms | 5,4x | 7,0x |
| corpo de função, pacote do meio | 57 ms | 3.798 ms | 67x | 94x |
| comentário, pacote do meio | 31 ms | 3.564 ms | 117x | 157x |
| assinatura, pacote do meio | 617 ms | 3.813 ms | 6,2x | 99x |

| corpo de função, pacote do meio | Blood | cargo | razão |
|---|---:|---:|---:|
| pequeno (206 linhas, 3 pacotes) | 22 ms | 49 ms | 2,2x |
| médio (36 mil linhas, 10 pacotes) | 26 ms | 194 ms | 7,4x |
| grande (1,04 milhão, 50 pacotes) | 57 ms | 3.798 ms | 67x |

1. **A vantagem do Blood é real**, com razões um pouco menores que as publicadas na maioria dos cenários.
2. **O que pesa no cargo é a cascata.** Mudar o corpo de uma função privada faz o cargo checar de novo todos os pacotes que dependem dela, direta ou indiretamente. No projeto médio, `cargo check` mostra 6 pacotes refeitos ao editar o do meio e 2 ao editar o último. No grande, a cadeia dá 26. O Blood quase não muda entre as duas edições (53 e 57 ms).
3. **Dos 285 ms da edição na folha, 121 ms o cargo gasta mesmo sem mudança nenhuma.**
4. **A assinatura não reproduziu o publicado** (617 ms contra 75 ms). Aqui a assinatura alterna entre dois tipos a cada rodada; lá, cada rodada parte de um build do original. A versão também é outra. Causa não verificada.
5. **O Blood tem rodadas bem mais lentas que a mediana**: 11 de 145, a pior com 2,1 s para 22 ms de CPU, o que sugere espera por disco (não verificado). O cargo não teve nenhuma acima de 1,7 vez a mediana.

## Limites

- A fila de 50 pacotes é o pior caso para o cargo: nada roda em paralelo. Num projeto real, com dependências mais largas, a diferença tende a cair.
- O código só tem funções simples de `u64`: sem genéricos, traits, macros nem dependências externas.
- Só mede a checagem. No build depois da edição, os números deles mostram o contrário no projeto grande: Blood 9,5 s contra 0,7 s do cargo na folha, e 11,3 s contra 7,4 s no meio.
- O pico de memória do Blood na checagem do zero foi 1,9 GB, contra 286 MB do maior processo do cargo (que abre um processo por pacote).

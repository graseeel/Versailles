# Testes que não dependem da velocidade da máquina

Os runners de CI são lentos e variáveis. Prazos absolutos e `sleep` fixo viraram falhas intermitentes várias vezes (dezembro de 2026). Regras que ficaram:

## Esperas e ordem de eventos

- Use relógio injetável ou manual, latch ou continuação. Nunca "durma X ms e suponha que a tarefa chegou lá": para cancelar no meio de um arrasto, o fake estaciona na chamada exata, o teste cancela e só então libera.
- Prazo só como proteção contra travamento, e folgado (segundos).
- Não bloqueie uma thread do pool cooperativo com semáforo: num runner com poucos núcleos, a tarefa esperada nunca é escalonada.
- Em teste `@MainActor`, limite a espera por **turnos** do main actor, não por relógio de parede. Outro teste pode segurar a main thread por segundos (medido: 3,1 s), e o prazo vence sem a condição ter rodado.
- Fixtures grandes também contam: um arquivo de 96 MB montado byte a byte levava 13 s sob carga e parecia travamento.
- Duas execuções com o mesmo `--scratch-path` ficam paradas esperando o lock do SwiftPM.

## Desempenho: razão, não teto

- Meça duas ou mais escalas, intercaladas, e compare a razão (linear cresce ~2× a cada dobro; quadrático, ~4×). Exemplo: menos de 3× por dobro e menos de 8× num salto de 4×.
- Não use piso absoluto como teto (`max(pequena * 15, 500 ms)` deixa um mutante quadrático passar). O único piso aceitável é no denominador (1 ms).
- Para CPU pura, meça o tempo de CPU da thread (`CLOCK_THREAD_CPUTIME_ID`) numa `Thread` com QoS `.userInteractive`: no Apple Silicon, o núcleo de eficiência custa cerca de 2× o de desempenho e torna os tempos bimodais.
- Confirme cada teste de desempenho com uma mutação quadrática proposital.

## Defeito de produto achado assim

O teste de tempo limite do Jev falhava em 29 de 50 suítes sob carga porque dois relógios de 300 ms disputavam o prazo: quando o `URLSession` vencia, `URLError.timedOut` virava "servidor inacessível". O provedor agora o converte em `VersaillesError.timeout`.

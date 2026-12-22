# Desempenho do `PlannerPromptBuilder`

O formato e a privacidade do prompt estão em [`planner.md`](../planner.md). Aqui, o que mantém a montagem rápida (dezembro de 2026).

- Cada elemento é serializado uma vez; as buscas de orçamento somam tamanhos pré-computados, e o texto final é montado uma vez. Em debug, um `assert` confere a contabilidade.
- Normalização por campo com atalho ASCII e cache; o escape só percorre entidades quando há `&`.
- A contagem usa bytes UTF-8, não caracteres: `\r\n` é um `Character` de 2 bytes.
- Caches são chaveados por escalares ou bytes: `String` e `Character` comparam por equivalência canônica e trocariam `é` composto pelo decomposto.
- Campo que começa por marca combinante, ZWJ, seletor de variação ou modificador de emoji é normalizado junto com os demais, senão a detecção de campo seguro muda.

Medição com snapshot sintético de 500 elementos num Mac de desenvolvimento (20/12/2026): 18,9 ms em release antes dos ajustes de escape e normalização e 9,1 ms depois de todas as correções; em debug, de 31 ms para 24 ms.

O teste de crescimento compara 500 e 2.000 elementos e exige razão menor que 8× (ver [`testes-sensiveis-a-tempo.md`](testes-sensiveis-a-tempo.md)).

# PlannerQualityBench

Mede quantas vezes o modelo de texto escreve o plano certo. São 64 pedidos em pt-BR e inglês sobre 20 telas inventadas, com o gabarito em `scenarios.json` e duas metades (`A` e `B`): ajuste olhando uma e confirme na outra.

```sh
B="swift run --package-path bench/PlannerQualityBench --scratch-path $HOME/.versailles-build/planner-quality planner-quality"
$B --dry-run                                     # confere telas e gabarito, sem chamar o modelo
scripts/with-keys.sh $B --half A --show-failures --out ~/versailles-data/r.jsonl
scripts/with-keys.sh $B --compare-system texto-antigo.txt   # antes e depois intercalados
$B --regrade ~/versailles-data/r.jsonl           # corrige de novo, sem chamar o modelo
$B --dump-system > texto-antigo.txt              # guarde antes de mudar o texto
```

Outras opções: `--only id1,id2`, `--reps N` (3), `--max-calls N` (700), `--model`.

**Custo com `claude-haiku-5-5`:** cerca de US$ 0,06 e 5 minutos por rodada completa (192 chamadas); o dobro com `--compare-system`.

**Limites:** a imagem enviada é desenhada a partir da tela, não é uma captura; o gabarito julga o plano, não o efeito no app. Para a Calculadora ele simula o que o app faz: de um texto enviado em bloco, só o primeiro caractere chega.

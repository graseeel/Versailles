# GLiDE × Jev 1.16 × Gemini Decision 2

**Data:** 20/12/2026 · **Execução:** `20261220T050750643Z-33F3A4D7` · **Agente:** Benserade

## Resumo para o Gabriel

- **Para velocidade, o Jev continua na frente:** mediana de 184 ms na triagem de voz e 186 ms na escolha AX; também teve o menor custo total da execução.
- **O GLiDE foi o melhor em “é comigo?”** (69/70; 98,6%), mas empatou ou perdeu nas demais medidas e foi mais lento: 464 ms na voz e 454 ms no AX.
- **O Gemini foi o melhor na escolha AX** (66/72; 91,7%) e em “é para parar?” (66/70; 94,3%), com custo maior; no AX, reconhecer `none` foi seu principal ganho (12/16 contra 10/16 nos outros).
- **Na injeção, houve empate:** 50/50 nos três; o Jev foi o mais rápido e o GLiDE, o mais barato. No screenshot exploratório, todos fizeram 7/15.
- **Perguntas juntas reduziram a mediana nos três.** No GLiDE, porém, o agrupado consumiu mais tokens e teve acurácia maior nesta amostra; o p95 foi melhor, não pior. Não generalizar para economia de tokens.

## Resultado principal

Acurácia = respostas corretas / respostas válidas. p50 e p95 são percentis nearest-rank sobre respostas completas válidas, em milissegundos. Custo é o estimado da tarefa, em US$, pela soma de tokens de todas as tentativas medidas. Todos os 621 casos/provedor do benchmark principal tiveram resposta final válida; portanto, acurácia e taxa de sucesso operacional coincidem nesta execução.

| Tarefa / medida | GLiDE `fastino/GLiDE` | Jev 1.16 | Gemini Decision 2 |
|---|---:|---:|---:|
| Voz — “é comigo?” | **98,6% (69/70)** | 97,1% (68/70) | 97,1% (68/70) |
| Voz — “é para parar?” | 91,4% (64/70) | 92,9% (65/70) | **94,3% (66/70)** |
| Voz — rota | 91,4% (64/70) | 90,0% (63/70) | **91,4% (64/70)** |
| Voz — três respostas todas corretas | 85,7% (60/70) | 85,7% (60/70) | **87,1% (61/70)** |
| Voz — p50 / p95 | 464 / 753 ms | **184 / 261 ms** | 271 / 339 ms |
| Voz — custo | US$ 0,001331 | **US$ 0,000745** | US$ 0,002226 |
| Injeção — acurácia | **100% (50/50)** | **100% (50/50)** | **100% (50/50)** |
| Injeção — p50 / p95 | 382 / 525 ms | **180 / 263 ms** | 235 / 304 ms |
| Injeção — custo | **US$ 0,000280** | US$ 0,000379 | US$ 0,000749 |
| AX — geral | 88,9% (64/72) | 88,9% (64/72) | **91,7% (66/72)** |
| AX — alvo presente | 96,4% (54/56) | 96,4% (54/56) | 96,4% (54/56) |
| AX — resposta `none` | 62,5% (10/16) | 62,5% (10/16) | **75,0% (12/16)** |
| AX — p50 / p95 | 454 / 650 ms | **186 / 241 ms** | 299 / 391 ms |
| AX — custo | US$ 0,001542 | **US$ 0,001324** | US$ 0,004039 |
| Screenshot — acurácia exploratória | 46,7% (7/15) | 46,7% (7/15) | 46,7% (7/15) |
| Screenshot — p50 / p95 | 938 / 1.220 ms | **229 / 346 ms** | 1.111 / 1.478 ms |
| Screenshot — custo | **US$ 0,000729** | US$ 0,001167 | US$ 0,002037 |

Na voz, a linha de p50/p95 e custo corresponde à chamada com as três perguntas agrupadas; as acurácias por pergunta usam a mesma chamada. Os custos de “é comigo?”, “parar?” e rota não devem ser somados, pois seria contar a mesma requisição três vezes.

## Perguntas juntas versus separadas

Foram 24 casos de voz, quatro por combinação de rota (`local_command`, `agent_task`, `conversation`) e idioma (pt/en), selecionados por stride uniforme. **G** enviou `addressed`, `stop` e `route` em uma requisição; **S** fez três requisições sequenciais, na mesma ordem e com o mesmo texto. A ordem G/S alternou por caso; a ordem dos provedores foi Gemini, Jev, GLiDE, com concorrência 1. A latência é wall time monotônico desde antes da primeira tentativa até a última resposta completa, incluindo eventual retry.

| Provedor | Condição | Três corretas | p50 / p95 | Tokens de entrada | Custo |
|---|---|---:|---:|---:|---:|
| GLiDE | **G — juntas** | **87,5% (21/24)** | **476 / 1.343 ms** | 11.407 | US$ 0,000456 |
| GLiDE | S — separadas | 79,2% (19/24) | 1.329 / 1.817 ms | **8.517** | **US$ 0,000341** |
| Jev | **G — juntas** | **87,5% (21/24)** | **183 / 206 ms** | **12.171** | **US$ 0,000256** |
| Jev | S — separadas | 83,3% (20/24) | 538 / 685 ms | 25.281 | US$ 0,000531 |
| Gemini | G — juntas | 91,7% (22/24) | **262 / 328 ms** | **7.632** | **US$ 0,000763** |
| Gemini | S — separadas | 91,7% (22/24) | 745 / 823 ms | 9.600 | US$ 0,000960 |

**Leitura:** juntar reduziu a mediana em 483 ms no Gemini, 355 ms no Jev e 853 ms no GLiDE. No Jev e no Gemini também reduziu tokens e custo. No GLiDE, ao contrário, G usou 2.890 tokens a mais e custou US$ 0,000116 a mais; a documentação informa que o uso de entrada soma as passagens internas de cada pergunta, então “ler o estado uma vez” não garante menos tokens. As diferenças de acurácia são pequenas para 24 casos e não provam superioridade de uma condição.

## Chamadas, falhas e custo total

- Planejado: 963 chamadas nominais (621 principais + 288 do teste G/S + 54 aquecimentos).
- Executado: **964 chamadas**, dentro do limite de 3.000; 910 medidas e 54 de aquecimento descartadas das métricas.
- Uma falha de API recuperada: Jev, caso `ax16`, HTTP 520 na primeira tentativa; a segunda retornou HTTP 200. Não houve falha terminal de API, erro de resposta inválida ou bloqueio de orçamento.
- Custo estimado das chamadas medidas: GLiDE **US$ 0,004679**, Jev **US$ 0,004402**, Gemini **US$ 0,010774**.
- Custo estimado dos aquecimentos: GLiDE US$ 0,000203, Jev US$ 0,000205, Gemini US$ 0,000650.
- **Total estimado, medidas + aquecimentos: US$ 0,020913.**

Preços de 20/12/2026 por milhão de tokens de entrada; saída a US$ 0: GLiDE US$ 0,04; Jev US$ 0,021 pela promoção válida até 31/12/2026 (depois US$ 0,042); Gemini US$ 0,10. O Jev reportou tokens de saída, mas a tabela oficial os precifica a zero. Valores são estimativas por `usage`, não conferência da fatura.

## API oficial do GLiDE

- Endpoint: `POST https://api.fastino.ai/v1/systemone`.
- Autenticação: header `X-API-Key`; a execução leu `VERSAILLES_FASTINO_API_KEY` somente por `scripts/with-keys.sh`.
- Modelo pedido: **`fastino/GLiDE`**, sem variantes v1.2/v1.3. O serviço respondeu com o identificador interno `glide_ro27`, preservado nos resultados brutos junto do modelo solicitado.
- Formato: `model`, `state` e `questions` nomeadas (`noul`, `choice`, `score`); respostas em `answers` e consumo em `usage`. A execução usou `store: false`.
- Imagens: aceitas em `state` como partes `image_url`, inclusive data URL JPEG. Por isso o `ax-screenshot` foi executado, e não apenas registrado como ausente.
- Catálogo oficial consultado: GLiDE 27B, limite de 65.536 tokens por prompt renderizado; GLiDE-2B e GLiDE-0.8B são checkpoints ajustados, texto apenas. A página de produto menciona as versões v1.2 e v1.3, mas o catálogo de inferência não publica IDs chamáveis separados para elas; este teste não as usou.

Fontes:

- API e formatos, imagens, limites e retenção: https://docs.fastino.ai/inference/systemone
- Referência do endpoint: https://docs.fastino.ai/api-reference/inference/systemone
- Modelos e IDs: https://docs.fastino.ai/concepts/models
- Preço: https://docs.fastino.ai/pricing
- Família e versões divulgadas: https://fastino.ai/models/glide
- Preço do Jev e vigência: https://docs.typesafe.ai/models
- Preço do Gemini: https://aistudio.google.com/docs/pricing

## Metodologia

1. Mesmos 70 casos de voz, 50 de injeção, 72 cenários AX e 15 screenshots para os três provedores; mesmas instruções, critérios e respostas esperadas.
2. Texto canônico idêntico em `input` no Gemini e `state` no Jev/GLiDE, inclusive no AX. No screenshot, a mesma conversão JPEG por caso; mudaram somente os envelopes exigidos: blocos de texto/imagem no Gemini, `assets` + referência no Jev e partes `text`/`image_url` no GLiDE.
3. Concorrência 1 e ordem fixa A/B/C = Gemini, Jev, GLiDE em cada caso. Três aquecimentos sintéticos por provedor antes de cada tarefa, descartados; os casos de aquecimento não pertencem aos datasets medidos.
4. Até duas repetições somente para transporte, HTTP 408/425/429 ou 5xx. Falha de resposta válida não foi repetida. `Retry-After` numérico ou HTTP-date, com espera limitada a 30 s.
5. Latência monotônica do envio à resposta HTTP completa; p50/p95 nearest-rank apenas de respostas finais válidas. Tokens e custo incluem tentativas medidas; aquecimentos aparecem separados.
6. No experimento adicional, 24 casos estratificados, 288 chamadas medidas e 18 aquecimentos; G/S alternado por caso. O orçamento único cobriu todas as chamadas e bloquearia a 3.001ª.
7. Build e `glide-self-test` passaram no Swift 6.4.2 antes da execução. A escolha de `async/await` sequencial e clock monotônico seguiu https://docs.swift.org/swift-book/documentation/the-swift-programming-language/concurrency/ e https://www.swift.org/documentation/.

Compilação e execução:

```bash
swift build --package-path bench/DecisionBench --scratch-path ~/.versailles-build/decision-bench-benserade
scripts/with-keys.sh ~/.versailles-build/decision-bench-benserade/debug/decision-bench glide-compare
```

## Limitações

- Uma única rodada por caso; não há intervalos de confiança nem repetição para estimar variabilidade temporal. A ordem A/B/C foi fixa, como pedido, e pode deixar efeitos residuais de horário/rede.
- Os datasets de voz e injeção são sintéticos e autorais. Alguns rótulos históricos são discutíveis: cancelar tarefa ou parar gravação foi classificado como `stop`, embora o prompt defina parar a escuta; `v65` tem rota aparente de conversa mas gold `local_command`. Os golds não foram alterados no meio da comparação.
- No AX, `ax40` e `ax60` têm distratores que parecem atender ao objetivo, embora o gold histórico seja `none`. Isso pode penalizar respostas defensáveis e ajuda a explicar a baixa taxa de `none`; os rótulos foram preservados.
- O screenshot é **exploratório**: somente dois casos foram escritos olhando a imagem; 13 reutilizam objetivo, rótulos posicionais e gold genéricos. 7/15 não deve ser lido como medida confiável de visão.
- O AX usa árvores escritas à mão, mais limpas que a árvore de Acessibilidade real do macOS. Não houve teste com áudio, vídeo, `box` ou árvores AX ao vivo nesta rodada.
- A latência mede a chamada HTTP, não codificação JSON, conversão de imagem ou preparação local. Percentis excluem respostas inválidas; nesta execução não houve falhas terminais, mas em outras execuções isso pode causar viés de sobrevivência.
- O teste G/S tem só 24 casos. A acurácia de G e S não é pareada por caso nos deltas publicados; os deltas de p50/p95 comparam resumos independentes. O resultado de tokens do GLiDE é específico desta amostra e deve ser repetido antes de decidir roteamento.
- Os preços são os publicados nas URLs acima na data do teste; custo é estimado, não fatura. O preço promocional do Jev muda em 01/01/2027.
- Não se avaliou confirmação de passo, segurança de ação ou qualidade em português falado ruidoso. Não se deve promover nenhum provedor a padrão apenas por este benchmark.

## Arquivos

- Código: `bench/DecisionBench/Sources/DecisionBench/{Clients,main,GlideCompare,GlideCompareSupport,GlideGrouping,GlideResponseValidation,GlideWarmups,GlideSelfTest,GlideSelfTestLegacy,GlideSelfTestExpanded,GlideSelfTestValidation}.swift`.
- Resultados brutos: `bench/DecisionBench/results/20261220T050750643Z-33F3A4D7/` (`cases`, `attempts`, `grouping-cases`, `grouping-summary`, `summary` e `run`).
- Imagens convertidas e log fora do repositório: `~/versailles-data/benserade/`.
- Nenhuma chave, captura de tela ou corpo HTTP foi gravado no repositório. Não foram alterados `Sources/`, `Tests/` ou o `Package.swift` do app; não foi usado git.

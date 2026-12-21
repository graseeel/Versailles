# Raciocínio baixo: GPT-6 Luna, Gemini grátis e o esforço mínimo de cada gerador

Data: 20/12/2026. Medições: arquivos de resultado guardados fora do repositório (QuebraGalho, 35 de 40 chamadas) e um segundo arquivo (Gemini, 2 de 20 chamadas). Prompt do planejador: o corpo real do app, 2.927 caracteres de sistema mais 3.910 do usuário. Prompt curto: "escreva uma lista de compras com 10 itens".

## 1. O que cada gerador envia e o mínimo que a API aceita

| Gerador | Antes | Agora (padrão) | Mínimo aceito, na documentação oficial | Se a API recusar (400) |
|---|---|---|---|---|
| OpenAI-compatível (QuebraGalho `gpt-*`, OpenAI) | `reasoning_effort: low` só no QuebraGalho | `none` | `none`/`minimal` dependem do modelo; `low` é aceito por todos de raciocínio | tenta `low`, depois sem o campo |
| OpenAI-compatível (QuebraGalho `muse-ember-1.1` e outros) | `low` | `low` (medido: `none` é mais lento) | idem | tenta sem o campo |
| OpenAI-compatível (Ollama, LM Studio, OpenRouter) | nada | nada | não se aplica | não se aplica |
| Gemini | nada (o servidor decide) | `generationConfig.thinkingConfig.thinkingLevel: "minimal"` | Flash-Lite 3.1/3.5 já usam `minimal` por padrão; modelos anteriores ao Gemini 3 dão erro com `thinkingLevel` | tenta sem o campo |
| Anthropic (e QuebraGalho em formato Anthropic) | nada | `output_config.effort: "low"` | o menor esforço do Claude 5.5 é `low`; `thinking: disabled` dá 400 | tenta sem o campo |
| ChatGPT pelo plano | nada | `reasoning.effort: "none"` | igual ao da OpenAI | tenta `low`, depois sem o campo |

Cada recusa fica guardada por modelo: só a primeira chamada paga a tentativa extra. Um esforço pedido pela própria chamada (`GenerationRequest.reasoningEffort`) nunca é trocado nem repetido.

Páginas consultadas:
- OpenAI, guia de raciocínio: https://platform.openai.com/docs/guides/reasoning
- Gemini, "thinking": https://ai.google.dev/gemini-api/docs/thinking
- Claude, esforço: https://docs.claude.com/en/docs/build-with-claude/effort
- Swift, concorrência e `Sendable`: https://docs.swift.org/swift-book/documentation/the-swift-programming-language/concurrency/

## 2. Velocidade no QuebraGalho (3 pedidos por caso; com 3 amostras o p95 é o maior valor)

Tempos em segundos; "1ª palavra" é do envio até o primeiro texto.

| Modelo | Esforço | Pedido | 1ª palavra (mediana / p95) | Total (mediana / p95) |
|---|---|---|---|---|
| gpt-6-luna | `none` | planejador | 1,32 / 5,61 | 1,87 / 5,67 |
| gpt-6-luna | `none` | curto | 1,45 / 2,56 | 2,36 / 3,36 |
| gpt-6-luna | `minimal` | planejador | 3,46 / 5,14 | 3,46 / 5,29 |
| gpt-6-luna | `minimal` | curto | 2,60 / 2,67 | 3,38 / 3,94 |
| gpt-6-luna | padrão | planejador | 2,87 / 3,46 | 3,06 / 3,58 |
| gpt-6-luna | padrão | curto | 1,74 / 4,11 | 3,18 / 5,15 |
| muse-ember-1.1 | `low` | planejador | 2,37 / 2,51 | 2,41 / 2,54 |
| muse-ember-1.1 | `low` | curto | 1,81 / 3,71 | 1,92 / 3,83 |
| muse-ember-1.1 | `none` | planejador (2 pedidos) | 6,33 e 9,72 | 6,41 e 9,80 |
| muse-ember-1.1 | `none` | curto (1 pedido) | 2,66 | 2,67 |
| mistral-5-flash | `low` | ambos | sem resposta: HTTP 503 "all combo targets unavailable" e um erro dentro do stream | — |

Leitura:
- O GPT-6 Luna com `none` é o mais rápido do QuebraGalho: 1,3 s até a primeira palavra no planejador, contra 2,4 s do muse-ember `low`. A amostra tem uma cauda ruim (5,6 s em 1 de 3), então a mediana é boa, mas não é garantia.
- `none` não é o melhor em todo modelo: no muse-ember ele é pior (6 a 10 s) do que `low` (1,9 a 2,4 s). Por isso o padrão é por modelo (`gpt-*` recebe `none`; os outros do QuebraGalho, `low`).
- `minimal` no GPT-6 Luna foi mais lento do que `none`, e igual ou pior que o padrão. Não usar.
- O Luna não é mais rápido que o Gemini 3.1 Flash-Lite (abaixo), que fica perto de 0,8 s.

## 3. Gemini, nível grátis

Medição com o prompt real do planejador, `thinkingLevel: "minimal"`, 1 pedido cada:

| Modelo | 1ª palavra | Total | Resultado |
|---|---|---|---|
| gemini-3.1-flash-lite | 0,81 s | 1,07 s | HTTP 200 |
| gemini-3.5-flash-lite | 1,00 s | 1,07 s | HTTP 200 |

Amostra de 1: serve para ver que a API aceita o campo e a ordem de grandeza, não para mediana. Conferi com a pesquisa do modo só Jev (p50 de 590 ms para o 3.1 Flash-Lite): é consistente, com a diferença da conexão nova e do prompt de 3 mil tokens.

Limites do nível grátis (página de limites da Gemini API, https://ai.google.dev/gemini-api/docs/rate-limits, hoje em aistudio.google.com/docs/rate-limits):
- Pedidos por minuto, pedidos por dia e tokens por minuto do Gemini 3.1 Flash-Lite e do 3.5 Flash-Lite: **não encontrado**. Conferi o texto da página hoje: o Flash-Lite só aparece nas tabelas de tokens em fila do Batch (nos níveis pagos 1 a 3; o nível grátis não tem coluna ali). As tabelas de pedidos por minuto, por dia e tokens por minuto existem só para outros modelos (por exemplo, Transcribe, Live, Nano Banana). A página manda ver os limites ativos do projeto no painel do AI Studio (https://aistudio.google.com/rate-limit).
- Dados: no nível grátis, o Google pode usar o conteúdo para melhorar os produtos, e revisores humanos podem lê-lo (exceto no EEE, na Suíça e no Reino Unido). No nível pago, não. Fonte: https://ai.google.dev/gemini-api/terms (hoje redireciona para aistudio.google.com/docs/terms; o texto diz que revisores humanos podem ler o conteúdo).
- Efeito prático: o conteúdo da tela e da fala que o planejador manda ao Gemini grátis pode ser lido e usado para treino. Para uso diário, é uma decisão de produto; o app não deveria mandar dados sensíveis por esse caminho.
- Para saber o limite real da conta dele: AI Studio, aba "Rate limit" (painel de uso do projeto). Não consigo ler isso por chave.

## 4. O que muda no app

- `effort=<valor|none|?>` no fim da linha `planner call` (e na escrita direta): `none` quando nenhum esforço foi enviado, `?` quando a chamada acabou antes de o provedor responder (tempo esgotado, erro).
- Padrões: ver tabela 1.

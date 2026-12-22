# FastPath: medição, e o formato dos provedores de decisão

O desenho do FastPath está em [`../fastpath.md`](../fastpath.md).

## Medição (19/12/2026, Mac de desenvolvimento)

O corpus `../fastpath-corpus.jsonl` tinha então 254 falas (161 locais, 36 para o planejador, 33 ignoradas, 24 para decisão). Todas passaram, em cerca de 19 ms no total (~0,08 ms por fala). O teste falha acima de 5 ms por fala.

## Provedores de decisão (`Sources/VersaillesProviders/Decision/`)

| Provedor | Chamada | Imagens | Chave |
|---|---|---|---|
| Jev | `POST /v1/systemone`, corpo `{model, state, questions, assets?}` | `assets` em base64 puro (sem `data:`), com o cabeçalho `TypeSafe-Danger-Zone-Images` | cabeçalho |
| Gemini Decision | `POST /v1beta/decisions`, corpo `{model, input, questions}` | blocos `{type, data, mime_type}`; só texto vai como string | cabeçalho `x-goog-api-key` |

- Várias perguntas vão agrupadas em uma chamada, sobre uma conexão HTTP/2 reaproveitada (ver `../../pesquisa/latencia-jev.md`).
- O limite de perguntas é validado antes de qualquer chamada.
- O `criteria` de uma pergunta `noul` é anexado ao fim de `instructions` e o campo não é enviado. O Jev responde 422 quando `criteria` de `noul` é uma string.
- Pings periódicos para manter a conexão quente não foram adotados: o ganho medido foi próximo de zero.

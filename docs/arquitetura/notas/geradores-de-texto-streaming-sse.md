# Geradores de texto: streaming SSE

Conectores `GeneratorProvider` sobre `HTTPTransport`, sem dependências externas, para APIs compatíveis com OpenAI, Gemini e Anthropic (`Sources/VersaillesProviders/Generators/`).

## Decisões

- **Parser SSE incremental** por bytes: preserva UTF-8 multibyte e `\r\n` partidos entre pedaços. Limite de 8 MiB por linha ou evento.
- **Stream truncado é erro.** O formato OpenAI exige `[DONE]` e o Anthropic exige `message_stop`. No Gemini o fim da conexão é legítimo. Um 200 sem nenhum evento `data:` também é erro.
- **Raciocínio do modelo não vai para o planejador:** partes `thought` do Gemini e `thinking_delta` do Anthropic são ignoradas.
- **Chaves:** o Gemini usa só o cabeçalho `x-goog-api-key`, nunca a URL. Query e fragmento herdados da `baseURL` são descartados.
- **Erros:** a chave configurada é substituída por `<redacted>` antes da redação geral e do corte em 300 caracteres, para cobrir segredos opacos ecoados pelo servidor.
- **`reasoningEffort`** só é enviado no formato OpenAI; nos outros o parâmetro tem outra forma e enviá-lo geraria HTTP 400.
- **Cancelamento:** cancelar a `Task` consumidora de um `AsyncThrowingStream` pode encerrar o laço sem lançar erro. A tarefa interna e o transporte são cancelados de qualquer forma.

## Modelo aposentado no Gemini (medido em 19/12/2026)

`gemini-2.5-flash` constava em `GET /v1beta/models` com `generateContent`, mas a geração respondia 404 ("no longer available to new users"). A listagem não garante que o modelo funcione. O padrão passou a ser `gemini-3.5-flash-lite`, e esse 404 vira `GeminiGeneratorError.modelNotFound`, só com o nome do modelo. Um 404 sem esses marcadores continua um erro HTTP genérico.

## Testes ao vivo

Opcionais, com `VERSAILLES_LIVE=1`; sem a chave correspondente, são pulados.

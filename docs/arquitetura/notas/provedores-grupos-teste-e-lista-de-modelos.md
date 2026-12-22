# Provedores: grupos, teste de conexão e lista de modelos

O arquivo `providers.json` e as regras de validação estão em [`../configuracao.md`](../configuracao.md). Aqui fica o que a tela de provedores usa.

## Grupos e ordem

Os provedores aparecem em três grupos: **Decisão** (obrigatório), **Texto** e **Voz**. Dentro de cada um há um principal e reservas. O número `priority` continua no arquivo, mas não aparece; `move(providerID:toIndex:)` reescreve só o grupo afetado. O esquema não mudou, então arquivos antigos carregam sem migração.

Há presets prontos e dois tipos genéricos (compatível com OpenAI e com Anthropic), que podem se repetir. O identificador gerado não tem dígitos (duplicatas ganham `-b`, `-c`…), porque dígitos faziam a referência da chave parecer um segredo para a heurística. A chave nunca entra no arquivo, só a referência `provider.<id>.apiKey`.

## Testar conexão

- O teste padrão é uma consulta barata à lista de modelos, com prazo de 10 s. O endereço passa pelo mesmo validador da persistência **antes** de a chave ser lida: endereço inválido não gera requisição.
- **Jev não tem consulta gratuita.** O teste padrão não chama a rede; a chamada real é uma ação separada, rotulada "pode custar centavos", e só roda por clique.
- O relatório traz uma categoria fechada de falha (chave recusada, sem saldo, endereço não encontrado, pedido recusado, limite de taxa, erro do servidor, prazo etc.) e uma mensagem em português, sem segredos. Em recusa, o motivo vem do corpo da resposta, cortado e redigido.
- Cada provedor mostra "Chave salva", "Testado e funcionando" ou "Falhou no último teste". Salvar chave nova ou mudar modelo, tipo ou endereço apaga o resultado. Só códigos fechados são persistidos.

## Lista de modelos

A lista é opcional: quando não há, a tela oferece campo livre.

| Provedor | Particularidade |
|---|---|
| Gemini | paginado (`pageSize`, `pageToken`); remove `models/` e mantém quem declara `generateContent` |
| Anthropic | paginado (`limit`, `after_id`) |
| OpenRouter | lista pública, funciona sem chave |
| Ollama | se `/v1/models` não existir, usa `/api/tags` |
| Jev, Gemini Decision | sem lista |

Há um teto de 25 páginas e cursor repetido encerra o laço. Lista vazia, HTML ou corpo de erro viram "indisponível" com mensagem, nunca uma lista muda.

# Entrar com ChatGPT

O plano do próprio usuário como provedor de texto (issue #7). Código em `Sources/VersaillesProviders/ChatGPT/`, `Generators/ChatGPTSubscriptionGenerator.swift` (Responses API), `Runtime/Configuration/ChatGPTSubscriptionSupport.swift` e `Mac/AppShell/ChatGPTSignIn.swift`.

## Decisões

- O app não filtra por plano: quem decide é a OpenAI, e a recusa vira mensagem em português.
- `temperature`, `maxOutputTokens` e `stopSequences` não são enviados.
- **Uma renovação por vez no processo** (`ChatGPTSessionGate`): o refresh token gira a cada uso, e duas renovações paralelas derrubariam a sessão. É a exceção à regra de não ter singleton nos alvos portáteis: guarda só a fila, nenhum token, e é injetável. Salvar, sair e renovar passam pela mesma fila.
- A renovação não é cancelada no meio, para não perder o token novo; nos últimos minutos de validade um pedido pode esperar até 30 s.
- Dois itens no Keychain: a sessão (apagada ao sair) e o registro da instalação (mantido, para reaproveitar no próximo login). Na troca de conta, o `client_id` novo fica pendente até o sucesso.
- Sair apaga primeiro e revoga depois.
- O token só vai para a OpenAI: o validador recusa outro endereço e outro provedor apontando para esses itens.
- O callback só escuta em loopback; `state` errado recebe 400 e a espera continua, para uma página local não derrubar o login. Prazo de 5 minutos.
- O ID token é verificado (RS256 com chave de pelo menos 2048 bits, emissor, audiência, datas e `nonce`).
- Um 401 marca os tokens como recusados, e a tela volta a oferecer o login.

Referências: documentação da OpenAI sobre o login, RFC 7636 (PKCE), RFC 7515 e RFC 6749.

Os testes usam respostas montadas a partir da documentação; na data da implementação (dezembro de 2026) não houve chamada com conta real.

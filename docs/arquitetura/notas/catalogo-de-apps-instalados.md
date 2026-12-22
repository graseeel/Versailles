# Catálogo local de aplicativos instalados

Permite que "abre tal app" seja resolvido no próprio Mac, sem enviar a lista a ninguém.

- A varredura lê `/Applications`, `/System/Applications`, `Utilities`, `~/Applications` e apps registrados no Spotlight, com atualização ao vivo. Exclui auxiliares dentro de outro `.app`, apps só de fundo e duplicatas por bundle ID. Apps fora das pastas padrão dependem do índice do Spotlight.
- A busca ignora caixa e acentos e aceita prefixo sem ambiguidade, pequenos erros de digitação, bundle ID e apelidos. Um apelido explícito é autoritativo: se o alvo não existe ou há empate, não cai em outro app.
- O FastPath emite o nome exibido, para preservar a classificação de risco, e o bundle ID resolvido acompanha o passo até o gate e o executor, que abre por identidade estrita.
- Ícones são carregados só quando pedidos.

Medição (20/12/2026, Mac de desenvolvimento com macOS 27.3, build debug): 163 apps em 681 ms na primeira varredura, incluindo a coleta inicial do Spotlight, e ~170 ms nas seguintes. Não é garantia para outras máquinas ou índices.

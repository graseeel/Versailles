# Verificação no app real (modo de teste automatizado)

Prova uma mudança no app empacotado, num Mac de bancada acessado por SSH.

## Uso

1. `zsh scripts/package-app.sh` (sem `--install`).
2. `sh scripts/verify-app.sh <host> "abre a Calculadora"`.
3. Conferir `before.png`, `after.png`, `result.json` e `log.txt` na pasta do relatório.

As opções e os códigos de saída estão no cabeçalho de [`scripts/verify-app.sh`](../../../scripts/verify-app.sh). Os testes do script ficam em `scripts/tests/verify-app-test.sh`.

## Por que é assim

- **Sem porta nem socket.** O modo só liga com `VERSAILLES_AGENT_TEST=1` mais os argumentos `--agent-test-command` e `--agent-test-report`. É uma execução única pelo mesmo caminho do "Digitar comando…".
- **Nunca aprova confirmação.** A interface do hospedeiro de teste só tem `stop()`. Ao pedir confirmação, o app captura a tela e encerra com `awaitingConfirmation`.
- **Portões reais.** O roteiro de decisão e planejamento (`VERSAILLES_AGENT_TEST_PROVIDER`) passa pelo roteador e pelo `SafetyStepGate` de produção, sem rede e sem custo.
- **Teto de tempo ponta a ponta** (padrão 60 s, máximo 600 s), que vale também para captura, `stop()` e diário travados.
- **Relatório sem segredos.** As ações vêm do diário saneado, fala e transcrição não entram, e todo texto passa pelos redatores. O redator padrão não mascara e-mail, telefone nem nome: não use dados pessoais nos comandos.
- **Chaves (`--keys`)** vêm de `~/.config/versailles/keys.env` (arquivo regular, `0600`, do próprio usuário), só em memória, somente leitura e com no máximo 3 chamadas pagas por execução.
- **Uma verificação por bancada** (lock no host). O app copiado fica em `~/.versailles-build/verify/`; a instalação em `~/Applications` não é tocada.
- O TestHost não repassa variáveis de ambiente, por isso o script grava um `launch.sh` que faz `exec` do app, e as permissões usadas são as do TestHost. Com o lançador `open`, o app precisa das próprias permissões.

## Observações

- O macOS 27 pode pedir de novo a confirmação de captura de tela durante uma verificação. Quem responde é a pessoa; a automação não clica.
- Um app que trava sem gravar o relatório deixa o log bruto, sem redação, no host; o script o descarta na volta.

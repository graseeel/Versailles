# Verificação no app real (modo de teste automatizado)

Prova uma mudança no app empacotado, num Mac de bancada acessado por SSH.

## Uso

1. `zsh scripts/package-app.sh` (sem `--install`).
2. `sh scripts/verify-app.sh <host> "abre a Calculadora"`.
3. Conferir `before.png`, `after.png`, `result.json` e `log.txt` na pasta do relatório.

As opções e os códigos de saída estão no cabeçalho de [`scripts/verify-app.sh`](../../../scripts/verify-app.sh). Os testes do script ficam em `scripts/tests/verify-app-test.sh`.

Direto no app, uma gravação WAV ocupa o lugar do microfone (`--agent-test-audio`), sem som e sem abrir microfone. Com `--agent-test-audio-mode wake`, ela toca uma vez, em tempo real, para a escuta do nome e para a do pedido, e pode trazer vários pedidos separados por uns 4 s de silêncio (comece com 1 s). O nome ligado, a janela aberta e a voz (`--agent-test-voice apple|parakeet`) valem só nessa execução. O `result.json` diz, por fala, o que foi ouvido, se a pílula abriu, as ações e o motivo quando nada aconteceu. Com a tela bloqueada ou apagada o app não escuta o nome, e o relatório diz isso.

### No Windows

O `VersaillesWinApp.exe` aceita as mesmas opções e as mesmas variáveis, com caminhos como `C:\testes\fala.wav`, e sai com os mesmos códigos (73: não havia onde escrever o relatório). Rode na área de trabalho: sem ela não há capturas, e o resultado sai como `error`. Feche antes o Versailles que estiver aberto.

```bat
set VERSAILLES_AGENT_TEST=1
set VERSAILLES_AGENT_TEST_PROVIDER=C:\testes\roteiro.json
VersaillesWinApp.exe --agent-test-audio C:\testes\fala.wav --agent-test-report C:\testes\relatorio
```

- **Sem modelo de voz no computador**, o roteiro diz as palavras de cada frase, em ordem: `{"version": 1, "hears": ["que horas são"]}`. O microfone, a pausa que fecha a frase, a conversa aberta e o resto são os do app. Sem `hears`, quem ouve é a voz das configurações, ou a do computador com `--agent-test-voice parakeet`.
- **`hold` e `open`** fazem hoje o mesmo: o app do Windows ainda não usa a soltura do atalho, e a frase termina na pausa. O relatório não traz `release`.
- **`wake`** ainda não existe no Windows, e o relatório diz isso.
- As palavras ouvidas ficam só no `result.json`; o `log.txt` traz a hora e o tamanho.

## Por que é assim

- **Sem porta nem socket.** O modo só liga com `VERSAILLES_AGENT_TEST=1` mais os argumentos `--agent-test-command` e `--agent-test-report`. É uma execução única pelo mesmo caminho do "Digitar comando…".
- **Nunca aprova confirmação.** A interface do hospedeiro de teste só tem `stop()` e `declineConfirmation()`. Ao pedir confirmação, o app captura a tela e encerra com `awaitingConfirmation`. Chamando pelo nome, ele recusa, anota a pergunta e segue para a próxima fala.
- **Portões reais.** O roteiro de decisão e planejamento (`VERSAILLES_AGENT_TEST_PROVIDER`) passa pelo roteador e pelo `SafetyStepGate` de produção, sem rede e sem custo.
- **Teto de tempo ponta a ponta** (padrão 60 s, máximo 600 s), que vale também para captura, `stop()` e diário travados.
- **Relatório sem segredos.** As ações vêm do diário saneado, fala e transcrição não entram (só com uma gravação, no `result.json`), e todo texto passa pelos redatores. O redator padrão não mascara e-mail, telefone nem nome: não use dados pessoais nos comandos.
- **Chaves (`--keys`)** vêm de `~/.config/versailles/keys.env` (arquivo regular, `0600`, do próprio usuário), só em memória, somente leitura e com no máximo 3 chamadas pagas por execução.
- **Uma verificação por bancada** (lock no host). O app copiado fica em `~/.versailles-build/verify/`; a instalação em `~/Applications` não é tocada.
- O TestHost não repassa variáveis de ambiente, por isso o script grava um `launch.sh` que faz `exec` do app, e as permissões usadas são as do TestHost. Com o lançador `open`, o app precisa das próprias permissões.

## Observações

- O macOS 27 pode pedir de novo a confirmação de captura de tela durante uma verificação. Quem responde é a pessoa; a automação não clica.
- Um app que trava sem gravar o relatório deixa o log bruto, sem redação, no host; o script o descarta na volta.

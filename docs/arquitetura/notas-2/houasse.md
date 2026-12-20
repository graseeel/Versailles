# Houasse: agir só sobre o elemento aprovado

Data: 20/12/2026. Origem: `docs/pesquisa/uso-do-computador.md`, seção 4.1.

## A falha é real

Antes de corrigir, um teste com o coordenador e o `ActionExecutor` reais e um leitor falso inseriu um item na tela durante a checagem de segurança. Resultado na versão antiga:

| Ação aprovada | Quem recebeu |
|---|---|
| Clicar em "Arquivar" (`e2`) | "Apagar tudo" |
| Digitar em "Assunto" (`e4`) | o foco foi para "Senha" |
| Definir o valor de "Assunto" (`e4`) | "Senha" |

`performElementAction` passou nesse teste, porque não relia a árvore. Mesmo assim, estava exposto a qualquer leitura nova feita por outro componente.

## O que mudou

1. **O coordenador entrega o elemento avaliado.** `StepExecutor.executeStep(_:approvedTarget:)` recebe o mesmo `ScreenElement` que o gate viu.
2. **O executor não procura mais por id.** Ele chama `AccessibilityReader.pin(_:)`, que relê só aquele elemento e confere se ainda é o mesmo. Um passo que cita um elemento sem trazer a aprovação é recusado.
3. **O que é comparado** (`ElementIdentity`): papel, subpapel, título, rótulo, aplicativo e posição. O centro atual precisa continuar dentro do retângulo aprovado, com folga mínima de 8 pontos. Texto estático sem título nem rótulo é comparado pelo valor.
4. **O id devolvido por `pin` é exclusivo** (`pin-N`). Uma leitura posterior não consegue fazê-lo apontar para outro controle.
5. **Se não bater, nada é enviado à tela.** O passo termina como falha, por exemplo `Approved element changed before the action: e2 (position)`, e o resultado traz `targetChanged`.
6. **O coordenador relê e decide de novo:**
   - no caminho do planejador, usa o replanejamento único que já existia;
   - nos caminhos local e de decisão, roteia o pedido mais uma vez, com nova checagem de segurança;
   - só faz isso se a ação recusada era a primeira do lote. Depois dela, rotear tudo de novo repetiria o que já foi feito, então apenas avisa: "A tela mudou antes da ação, então não fiz nada."

Vale para clicar, rolar, digitar, definir valor e executar ação de acessibilidade. Digitar sem alvo, agir no foco e apertar teclas também conferem se o foco continua no elemento que a segurança viu.

## Medição (leitor falso, leitura completa simulada em 150 ms)

| | Antes | Depois |
|---|---|---|
| Leituras completas feitas pelo executor, por passo com elemento | 1 | 0 |
| Tempo do passo no executor | 154 a 161 ms | 0,3 a 1,7 ms |

Os 150 ms são fixados pelo teste (é o teto da leitura real), e o `pin` falso não custa quase nada. O que está provado é a leitura a menos. O custo real do `pin` (uma leitura em lote de um elemento, mais os nomes das ações) **não foi medido**, por falta da permissão de Acessibilidade.

`performElementAction` não fazia leitura extra antes: nele não há ganho, e o `pin` é um custo novo. A linha "antes" vem da mutação abaixo, que também relê nesse caso.

## Testes

- **Mutação:** numa cópia, o executor voltou a procurar o id numa leitura nova. Seis dos oito testes de `ApprovedTargetTests` ficaram vermelhos (34 falhas). Com a correção, os oito passam.
- **Suíte completa:** tudo verde. `AppShellTests.successiveSessionsResubscribeToUserInputAndRestartAudio` falhava antes desta mudança, por causa da regra nova da issue #59 (mouse e teclado só interrompem em `acting`). A pedido do orquestrador, o teste agora cobre essa regra: clicar durante a escuta não interrompe; durante a ação, interrompe. Com a regra antiga, ele fica vermelho.
- **`scripts/check-portable.sh`:** passou.
- **Não verificado:** o `pin` do leitor real contra um aplicativo de verdade. O teste existe (`pinReturnsALivePrivateHandleAndRefusesAnotherIdentity`), mas foi pulado aqui, porque exige a permissão de Acessibilidade.

## Para o orquestrador

- **Contrato:** `AccessibilityReader` ganhou `pin(_:)` e `StepExecutor.executeStep` ganhou um parâmetro. Aprovado pelo orquestrador em 20/12/2026 e registrado no `contratos.md`. Leitores que não implementam `pin` recusam a ação por padrão.
- **`ActionExecutorConfiguration.snapshotQuery` foi removido:** ninguém mais o usava.

## Limites e achados (não mexi)

- **Linhas recicladas:** se uma lista reaproveita o mesmo botão "Apagar" para outra linha, na mesma posição, ele passa na conferência. Só comparar o conteúdo da linha resolveria.
- **Janela restante:** entre a conferência e a ação sobra um intervalo curto, que a API de acessibilidade não permite fechar.
- **Foco depois de pedir:** ao digitar num elemento, o foco é pedido, mas não é conferido antes das teclas nem entre blocos. É o item 4 da lista da pesquisa.
- **Desfazer:** `ActionJournal.undoAction` devolve `setValue` com o id antigo. Hoje ninguém o executa. Quando for ligado, o executor vai recusá-lo até receber um elemento aprovado.

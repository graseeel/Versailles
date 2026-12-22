# Roteador de turno

`Sources/VersaillesRuntime/Routing/`: `RouteDecision.swift` (tipos), `DecisionBatchBuilder.swift` (monta e interpreta o lote) e `TurnRouterEngine.swift` (fluxo).

## Fluxo

1. O FastPath decide sobre a transcrição final: executa local ou ignora.
2. Se o caso pede decisão, vai **um único** `DecisionRequest` com todas as perguntas, nunca uma chamada por pergunta. A resposta vira passos, planejador ou "ignorar".
3. Caso contrário, o planejador em streaming.

Para clicar, a decisão devolve uma caixa normalizada (`target_box`), convertida em ponto global com a geometria do **mesmo** quadro que gerou a imagem. Sem caixa válida (finita, dentro de [0, 1], não invertida) ou sem geometria, o turno vai ao planejador. Nunca se chuta um clique. A imagem só é enviada a provedores que a aceitam.

## Falhas

- A decisão tem orçamento de tempo. Estourado, a chamada é abandonada sem esperar um provedor que ignore cancelamento (`DecisionRaceGate`) e o turno cai no planejador.
- Sem gerador, a resposta é "não consigo decidir". Sem chave nenhuma, o modo é só local, e nada é promovido a execução local.
- Cancelamento de quem chamou propaga; um `.cancelled` espontâneo do provedor é falha comum.

## Especulação

Sobre a transcrição parcial roda só o FastPath, que nunca executa; o pedido à decisão ou ao planejador pode ser pré-montado. O reaproveitamento exige texto normalizado idêntico ao final: completar o último token não é seguro, porque o payload embute o parcial. A fração do enunciado já falada não é medida em produção.

## Privacidade no lote de decisão

- Campo seguro ou oculto é detectado pela união dos sinais (metadados da observação, política de valor do observador, classificador de superfície, redator). Dele nunca saem `value`, `placeholder` nem `help`.
- Todo texto enviado passa pelo `PrivacyRedactor`, inclusive nome do app e enunciado.
- Aspas e quebras de linha são escapadas, para um rótulo não forjar uma linha de elemento.

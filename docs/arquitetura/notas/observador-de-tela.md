# Observador de tela

`Sources/VersaillesRuntime/Observation/`. `ScreenObserver` é um actor portátil sobre `AccessibilityReader` e `ScreenSource`; a porta detalhada é `DetailedObserver`.

## Geração e assentamento

- Cada observação publicada tem uma geração. Depois de uma ação, a anterior é invalidada antes de qualquer espera, e uma captura em andamento iniciada antes não publica geração velha.
- `@eN` de geração antiga, geração `0` ou janela de assentamento é rejeitado.
- A interface é considerada assentada pelo primeiro sinal entre quadro reduzido estável (menos de 1% de mudança após 30 ms quietos) e notificação de acessibilidade, com teto de 450 ms. Sinais anteriores à ação não contam. Um quadro quase igual também pode ser efeito que ainda não começou.
- Fora de sessão a captura fica em repouso e para depois de 30 s.
- O cancelamento de um interessado não cancela a captura compartilhada; só o do último.

## Valores de campos

`ObservationValuePolicy` falha fechado. `value` de elemento editável só sai se o papel estiver na lista branca (`AXTextField`, `AXTextArea`, `AXSearchField`, `AXComboBox`) e não houver sinal de segredo no elemento, em ancestrais ou vizinhos (nos dois sentidos, em árvore plana). Campo sem rótulo alfabético ou de papel desconhecido também é ocultado, como `<hidden len=N>`.

A garantia vem do papel e da lista branca. A leitura de rótulos (vários idiomas, com NFKC, remoção de caracteres invisíveis, homóglifos comuns e letras soltas) é defesa em profundidade: um rótulo adversarial fora dessas classes pode passar.

Desempenho: classificar 5.000 elementos caiu de 2,27 s para 19 ms em debug (19/12/2026), com cache por texto e passadas lineares.

## UI própria e hit-test

- O snapshot do planejador exclui os elementos do Versailles e seus descendentes, e a captura exclui as janelas próprias.
- Como isso esconderia do gate um botão próprio sob o ponteiro, `hitTest(_:)` consulta o snapshot **cru** e devolve só fatos (dono, papel, UI própria, campo seguro, geração), nunca `value`. Vence o elemento de menor área; nos empates, o mais restritivo.
- Os metadados levam ao gate fatos brutos (app em foco, elemento focado, dono por elemento), não decisões prontas.
- O app em primeiro plano é `.external`, `.ownProcess` ou `.unknown`. Como a consulta começa antes do snapshot, um `.ownProcess` acompanhado de snapshot externo é consultado de novo.

Sobre pedidos AX ao próprio processo, ver [`acessibilidade-no-proprio-processo.md`](acessibilidade-no-proprio-processo.md).

# Captura de tela e leitura de acessibilidade

## Captura (`ScreenCaptureKitSource`)

- A geometria usa pontos globais com origem no canto superior esquerdo, a mesma convenção de AX e `CGEvent`.
- `maxDimension` é um orçamento de pixels de saída; a captura nunca amplia além do nativo.
- O próprio Versailles é excluído da imagem.
- `idleFPS = 0` vira 0,2 fps, porque o ScreenCaptureKit não tem zero fps de verdade.
- A sessão precisa reter o `SCStreamOutput`: o `SCStream` não o retém, e sem isso nenhum quadro chega.
- Falha na partida do fluxo chega ao consumidor como erro, não como fim limpo.

## Acessibilidade (`AXAccessibilityReader`)

- Um snapshot cobre uma janela raiz (focada, principal ou a primeira). App sem janela devolve snapshot vazio.
- Os IDs (`@e1`, `@e2`…) são atribuídos antes da poda e valem só até o próximo snapshot. Snapshots são serializados.
- O orçamento é de 150 ms de ponta a ponta, contado desde antes de resolver o app e de esperar o lock; cada chamada AX recebe o menor entre 80 ms e o tempo restante. O teto de varredura é de 2.000 nós. O corte é sinalizado em `truncated`.
- Em consultas só de interativos, a leitura de ações é pulada em papéis passivos (texto estático, imagem, barra de rolagem etc.).
- `focus` só funciona quando `AXFocused` é configurável.
- Os observadores de mudança são best-effort: depois de uma mudança relevante, tire outro snapshot.

## Medições (19/12/2026)

| Cenário | p50 | p95 | Nós / elementos |
|---|---:|---:|---|
| Janela complexa, Mac Apple Silicon M1 8 GB, macOS 27.2.1 (truncado) | 147,2 ms | 152,2 ms | 244 / 48 |
| Janela pequena, Mac de desenvolvimento, macOS 27.3 | 3,9 ms | 16,7 ms | 6 / 3 |

Poda pura de um fixture de e-mail, 1.000 iterações no M1 8 GB: p50 0,06 ms (só CPU, sem IPC de acessibilidade).

## Limitação do ScreenCaptureKit no macOS 27.3

A primeira captura ou fluxo de um processo retém para sempre a primeira `NSWindow` visível naquele instante. Não há correção dentro da captura. A mitigação é do ciclo de vida do app: a primeira janela visível deve ser barata e reutilizada (o painel do overlay). No macOS 27.2.1 o comportamento não apareceu.

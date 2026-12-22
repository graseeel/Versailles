# Execução de ações, entrada sintética e diário

## Executor (`Sources/VersaillesRuntime/Execution/`, portátil)

- Clique primário simples prefere a ação de acessibilidade (`AXPress` por padrão) quando o elemento a declara; se o elemento não a oferece ou a recusa, clica no centro do frame. Botão direito, do meio ou clique múltiplo vão direto para coordenadas.
- `drag` sempre tenta soltar o botão, mesmo com falha ou cancelamento depois do `mouseDown`. O `mouseUp` roda fora do cancelamento cooperativo, para o botão não ficar preso.
- `typeText` com alvo foca via acessibilidade e cai para clique em coordenadas se o foco falhar. Se o elemento sumiu, falha: o que estiver na posição antiga não foi aprovado.
- `setValue` guarda o valor anterior para permitir desfazer.
- `wait` coopera com o cancelamento em fatias de 25 ms.
- O executor não consulta o `SafetyGate`: a composição é feita por quem o chama.

## O que interrompe uma ação

Mouse e teclado reais só interrompem enquanto o Versailles está agindo. Ouvindo, pensando ou aguardando confirmação, mexer no mouse não cancela nada. Esc duas vezes e a voz continuam interrompendo; num laço contínuo, o primeiro Esc já para.

## Entrada sintética (`CGEventInputDriver`)

- Eventos usam `CGEventSource` privado e levam a marca `0x5645_5253_0000_0001` em `eventSourceUserData`, para o app não se interromper com a própria entrada.
- O texto é digitado em fatias de até 20 unidades UTF-16, sem partir pares substitutos.
- O `CGEventTap` é `.listenOnly`, iniciado no primeiro assinante e encerrado no último, e reativado se o sistema o desligar.
- O mapa de teclas usa os códigos virtuais ANSI. Em teclados não ANSI (ABNT2, por exemplo) a pontuação pode diferir; a digitação por Unicode contorna isso.
- Sem permissão de Acessibilidade, a execução falha com `permissionDenied`.

## Diário e desfazer (`Sources/VersaillesCore/Journal/`)

- O diário não guarda o passo cru nem texto digitado: só identificador, origem, risco e uma linha sanitizada (por exemplo, `type (23 chars) @e7`).
- O valor anterior de um `setValue` fica apenas em memória, embrulhado em `Secret`, com teto de 4096 bytes por entrada. Acima disso não há desfazer.
- Desfazer: `setValue` restaura o valor anterior; `typeText` usa Command+Z, que depende de o app de destino aceitar o atalho no mesmo campo.
- O diário tem teto de entradas e de bytes e descarta as mais antigas.
- Se o cancelamento chega depois de o efeito já ter sido aplicado, a entrada registra isso e mantém o desfazer.

## Ativação de apps

Ao ativar um processo por PID, o bundle ID (ou o nome) é conferido antes: um PID reciclado não ativa outro app.

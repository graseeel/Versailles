# Atalho só com modificadoras e tecla Fn (🌐)

Duas ou mais modificadoras juntas (Fn + Control, Control + Option etc.) formam um atalho global, disparado quando a última é solta (issue #58). Uma modificadora sozinha e Fn + tecla comum são recusadas. Nas teclas F e de navegação o Fn é ignorado, porque o teclado o liga sozinho.

## Como o atalho é observado

| Caminho | Medido no macOS 27.3 (20/12/2026) | Decisão |
|---|---|---|
| `RegisterEventHotKey` só com modificadoras | retorna sucesso e nunca dispara | só para atalhos com tecla |
| Monitor global `NSEvent` de `flagsChanged` | recebe Fn e Control sem permissão, mas não vê teclas comuns | descartado: ⌃⌥V pareceria ⌃⌥ |
| O mesmo, com `CGEventSource.counterForEventType` | o contador só é publicado a cada 500 ms | reprovado na medição |
| `CGEventTap` só de escuta | vê tudo em ordem, inclusive teclas consumidas por outro app | **escolhido** |

- O tap usa o Monitoramento de Entrada, que o onboarding já pede; nenhuma permissão nova.
- `ModifierChord` (puro) cancela o acorde se entrar outra modificadora, tecla, clique, rolagem ou tecla de mídia. `ModifierChordMonitor` ignora os eventos gerados pelo próprio Versailles.
- De uma tecla comum, o código usa só o fato de ter sido pressionada.
- O tap só existe com um atalho desse tipo ativo ou durante uma gravação.

## Limites

- Se o macOS usa o 🌐 para outra coisa, o app avisa o caminho (Ajustes do Sistema › Teclado › "Pressionar a tecla 🌐 para" › "Não Fazer Nada"). Ele só lê esse ajuste (`AppleFnUsageType`, chave não documentada pela Apple).
- O macOS não informa se outro app observa as mesmas modificadoras.
- Com o VoiceOver ligado, ⌃⌥ é a tecla dele: prefira Fn + Control.
- Uma versão antiga do app não lê um estado salvo com `Fn+Control`.

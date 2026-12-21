# Animação de acionamento do Versailles: referência (orquestrador, 19/12/2026)

Pedido do Gabriel (nota Backlog): inspirar-se na animação de acionamento da Siri no iPadOS 27.
O vídeo de referência fica no Mac dele. Os quadros da Apple não entram no repositório.

## O que acontece na referência (análise quadro a quadro)
1. **Gota:** do centro da borda superior da tela nasce uma gota de "vidro líquido", que parece escorrer da moldura.
   - Nas laterais, a junção com a borda é côncava, como tensão superficial (efeito metaball/goo).
   - A gota cresce enquanto o dedo puxa para baixo.
2. **Separação:** a gota escurece, se desprende da borda e se transforma numa pílula escura arredondada.
3. **Expansão:** a pílula se alarga e vira a barra "Search or Ask", com campo de texto e ícone de microfone. O fundo desfoca e o teclado sobe.
4. **Saída:** o caminho inverso. A pílula encolhe, volta a ser gota e é "sugada" pela borda superior.
5. A duração é curta (menos de 1 s por transição), com mola suave e sem exagero.

## Tradução para o Mac (proposta)
- **Origem:** o notch do MacBook, ou o centro da barra de menus nos Macs sem notch (iMac, Mac mini com monitor externo). A gota "pinga" do notch.
- **Gatilhos:** palavra de ativação, atalho ou clique no ícone da barra de menus.
  - Por voz, a gota já nasce "ouvindo" e mostra a onda da voz dentro da pílula.
  - Por atalho, ela expande até o campo de texto.
- **Estados da pílula:** ouvindo, pensando e agindo (como as pílulas do Benson), com transições do tipo morph entre eles, nunca troca seca.
- **Durante a ação:** a pílula pode encolher e voltar para perto do notch, para não cobrir a tela que o agente está usando. Ela nunca aparece nas capturas do próprio agente.
- **Requisitos:**
  - SwiftUI e AppKit com Liquid Glass do macOS 26.
  - Fallback com material e blur no macOS 14 e 15.
  - Respeitar "Reduzir movimento" (vira um fade simples).

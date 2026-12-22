# Dobra · Uma flecha de vidro

Abra [index.html](index.html) no Safari do Mac. Mantenha os três arquivos de estilo e script ao lado do HTML. O protótipo funciona direto do disco. Para comparar, abra a [primeira versão](../onboarding/index.html) em outra aba.

A ideia começa no gesto de apontar. A flecha já está em movimento quando entra em cena. Ao frear, a ponta gira primeiro. A cauda passa por trás dela e revela a face mais escura do vidro. Por um instante as duas faces formam o V. A fita sobe, toca o centro da barra e deixa uma gota. É dessa gota que surge a janela.

## Como experimentar

- A abertura dura cerca de 4,5 s. Clique na cena ou pressione Esc para pular. Arraste pelo cabeçalho e passe o ponteiro sobre a borda do painel.
- A barra inferior reúne **Repetir abertura**, **Modo escuro**, **Reduzir movimento**, **Reduzir transparência** e **Som**. O som começa desligado. Para ouvir a abertura, ligue o som antes de repetir. Se o sistema já reduz movimento, desligue a redução no protótipo e repita para ver o voo.
- Tab e Shift-Tab percorrem os controles. Use Espaço ou Retorno em um botão. Esc volta do editor ou do menu de provedores e fecha a janela nas etapas. O botão de repetir reinicia só a demonstração.
- Conceda os três primeiros acessos para continuar. Se quiser ver a onda em movimento, conceda também o microfone e escolha **Experimentar a voz**. Experimente baixar, cancelar e usar o Parakeet Ultra.
- Em **Decisão**, abra o Jev e salve a configuração de exemplo. A outra opção é seguir no modo local. Em **Texto**, use **+** para adicionar um provedor. Arraste a alça ou, com o foco nela, pressione ↑ e ↓.
- Pressione ⌥ e Espaço ou clique nas teclas desenhadas. No teste, escolha **Testar “abre a Calculadora”**. Depois do resultado, escolha **Concluir** e deixe a janela voltar sozinha ao notch.

Tudo acontece na memória da página. Permissões, microfone, download de 630 MB, modelos, chaves, conexões, atalho e Calculadora são simulações. O campo da chave é somente de leitura. Mesmo o segundo teste do Jev é gratuito e offline aqui. A página não captura a tela, não ouve o microfone e não altera o Mac.

## Direção para a implementação nativa

| Momento | O que se vê | Como reproduzir no Mac |
| --- | --- | --- |
| Fundo | Dobras acinzentadas com nervuras e grão fino dão referências para enxergar a refração. | Desenhar a cena em um Canvas e guardar uma textura por tamanho e aparência. Essa paisagem pertence à demonstração. No desktop, usar o material do sistema para o fundo real. |
| Voo e dobra, 0 a 2,1 s | A haste reta encurva, o verso aparece e um reflexo percorre a fita. Sete fios muito finos registram posições anteriores. | Animar os pontos de controle de dois Paths da Dobra com a mesma mola amortecida de `flight`. Compor frente, espessura e verso em camadas Core Animation. Usar perspectiva, uma máscara de brilho móvel e amostras atrasadas de `track` para o rastro. |
| Pouso, 2,1 a 3 s | A fita ganha distância e desaparece sob a barra. O contato faz uma ondulação curta. | Converter o centro do notch para as coordenadas do painel pelo overlay existente. Em telas sem recorte usar o centro da barra. Animar a ondulação no espaço disponível logo abaixo da âncora. |
| Gota, 3 a 4,53 s | Uma ponte de vidro afina até soltar uma gota. Largura e altura se estabilizam com tempos ligeiramente diferentes. | Usar a geometria da gota do Versailles. Interpolar centro, semieixos e raio do contorno. No Metal, unir as distâncias à borda e à gota com mínimo suavizado. Ancorar o vidro da janela com `GlassEffectContainer` e `glassEffectID`. |
| Óptica | A borda aumenta e desloca o fundo. O reflexo segue o ponteiro. O centro preserva a leitura. | Em macOS 26 usar `glassEffect`. Nos 14 e 15, material de `NSVisualEffectView`. Sobre arte própria, portar o fragmento de `glass.js` para `ShaderLibrary` e `layerEffect` com três amostras deslocadas pela normal da borda. Usar `onContinuousHover` para a direção da luz. Manter o texto fora do shader. |
| Mudança de etapa | A face anterior recua e a seguinte se alinha. O vidro se comprime e recupera a forma. Marca, indicador e ação permanecem no painel. | Compor duas faces em ZStack com `rotation3DEffect`, opacidade e mola. Usar a mesma identidade para os elementos compartilhados. Deformar só o desenho do vidro enquanto a moldura da janela fica imóvel. |
| Boas-vindas | O cursor vira quinta em sexta e acerta o relógio para as 10h. | Girar a página pelo topo, com verso oculto, e sincronizar os ponteiros com um `KeyframeAnimator`. Aplicar paralaxe discreta ao conjunto. |
| Permissões | O selo acende e o anel ganha um segmento a cada concessão. | Animar `trim` no arco e escala no selo só ao receber a confirmação do estado pelo fluxo. Manter rótulos de estado para VoiceOver. |
| Voz | Linhas de fases diferentes fazem uma onda líquida. O cartão mostra o andamento do download e separa baixar de usar. | Desenhar no Canvas com amplitude suavizada do microfone autorizado. Consumir `ParakeetModelManager.states` e habilitar **Usar** apenas em `.ready`. Preservar a atribuição do modelo. |
| Provedores | Alternar a função reorganiza o conteúdo. A alça move o principal e as reservas. | Usar `groupedForUI()` e `move(providerID:toIndex:)` com arraste, teclado e ações de acessibilidade. Ligar os dois formatos compatíveis, presets e lista de modelos ao Runtime. Para o Jev, reservar a chamada tarifável ao clique explícito com aviso de custo. |
| Atalho | As teclas caem com 115 ms de diferença. O curso da tecla diminui a sombra. | Desenhar faces e laterais em SwiftUI. Usar `KeyframeAnimator` na entrada e eventos locais de pressionar e soltar durante essa etapa. |
| Teste | O cursor toca 6, ×, 7 e =. O visor responde com 42. | Animar pelos centros das teclas da ilustração. No app, apresentar a recompensa conforme o resultado do teste real do fluxo. Manter as regras de conclusão do Runtime. |
| Saída | Depois do selo, o painel retorna à gota em cerca de 1,16 s. O último toque no notch fecha o movimento. | Percorrer a mesma função da abertura ao contrário, partindo da posição atual da janela. Encerrar a superfície temporária e deixar a pílula existente pronta. |
| Som opcional | Tons breves marcam contato, toque e resultado. | Sintetizar envelopes curtos com AVAudioEngine, desligados por padrão. |

O shader web amostra exclusivamente o desenho local. No Mac, a refração de outras janelas cabe ao sistema. O Metal do app só deve amostrar camadas que o próprio Versailles desenhou. A aparência sobre a Mesa varia com o material e o fundo do usuário.

## Tamanho, acessibilidade e verificação

A composição mede 864 × 554 pontos de referência e diminui para caber na área disponível. Apenas a região entre cabeçalho e rodapé rola. No app, limitar o painel pela `visibleFrame` da tela e separar o ScrollView das ações. O tamanho do conteúdo expandido não deve redimensionar a janela.

O protótipo lê as preferências de movimento e transparência quando disponíveis. A redução de movimento troca o voo por um fade curto, suprime a paralaxe e mostra a demonstração do calendário já resolvida. A redução de transparência torna o painel sólido. Sem WebGL 2 há um material CSS simplificado. Os controles conservam semântica de botão e campo, foco visível e rótulos acessíveis.

A paisagem só é regenerada quando muda a aparência ou o tamanho. O WebGL limita o desenho à região da lente e sua sombra. O relógio da cena para em repouso. Ao ocultar a aba, o protótipo suspende as animações e o áudio. Na versão nativa, usar a visibilidade do painel para suspender o desenho contínuo.

Quadros conferidos em WKWebView com arquivos locais, em claro e escuro, com WebGL 2 e com a alternativa CSS. O ensaio em 940 × 610 incluiu nove provedores adicionais, rolagem até a última reserva, posição fixa do rodapé, teclas simuladas e as duas reduções. O ensaio por quadros não mede a taxa de atualização em um M1 nem substitui uma sessão com VoiceOver.

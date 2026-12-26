# Política do SafetyGate do Versailles

**Data:** 19/12/2026, com revisões datadas · **Escopo:** política executável e contrato comportamental do SafetyGate. **Código:** `Sources/VersaillesCore/Safety/`.

O SafetyGate é o portão local e obrigatório entre a intenção e o efeito. **Todo** `ActionStep` passa por ele antes do executor, inclusive passos do FastPath, passos escritos pelo planejador, comandos futuros por MCP e ações aparentemente triviais. O portão é código do sistema, fora do prompt e fora do modelo. Nem o planejador, nem o provedor de decisão, nem o conteúdo da tela podem autorizar uma ação.

## 1. Princípios operacionais

1. **Deny by design para o proibido:** bloqueio absoluto não depende de confirmação, origem ou insistência do usuário.
2. **Confirmação é autorização, não aviso:** se a resposta expira, é ambígua ou não vem de um canal aceito, o veredito final é recusa.
3. **Contexto real vence narrativa:** a classificação usa app, janela, URL/esquema, papel AX real, rótulos normalizados e payload da ação. `ActionStep.rationale` é só explicação; nunca reduz risco.
4. **Origem e contaminação importam:** o mesmo clique pode ser aceitável quando decorre diretamente do usuário e inaceitável quando vem de uma página ou de áudio de terceiros.
5. **Máximo risco aplicável vence:** se várias regras se aplicam, prevalece a ordem `blocked > high > medium > low > none`.
6. **Incerteza eleva risco:** quando o contexto necessário está ausente ou ambíguo, o classificador sobe um nível; ele nunca assume o cenário mais favorável.
7. **Parar é sempre permitido:** cancelar, pausar, recusar ou interromper não passa por rede nem por confirmação.

## 2. Entradas, saídas e significado dos termos

### 2.1 Entrada mínima da avaliação

A avaliação recebe:

- `step: ActionStep`, com a ação canônica e `origin`;
- `context`, resolvido imediatamente antes da execução a partir de dados reais do sistema;
- `taint`, o estado de contaminação da sessão/tarefa;
- `policy`, a configuração versionada do SafetyGate;
- sinais auxiliares já computados, como score de injeção do conteúdo que originou o passo.

O contexto mínimo é:

- `app`: `AppRef` real da janela alvo, quando existir;
- `windowTitle` e, quando disponível de forma confiável, domínio/URL da aba ou documento;
- `element`: papel real (`ElementRole`), `rawRole`, `subrole`, rótulo/título/placeholder/valor visível, ações AX e estado habilitado;
- `payload`: texto a digitar, tecla, URL, nome de app, comando ou — em ação de colar — a avaliação local do clipboard;
- sinais derivados: campo seguro, diálogo do sistema, Terminal/shell, app de senhas, app bancário, checkout, tela de permissão, alvo da própria UI do Versailles.

Se o alvo é `.element`, o elemento precisa existir no snapshot atual e estar habilitado. Se é `.point`, o gate resolve o que há naquele ponto por hit-test. Se é `.focused`, resolve o elemento focado. Quando a resolução falha, o passo não é executado como alvo “genérico”: o risco sobe e, em ação material, o resultado tende a `confirm` ou `block`, conforme a matriz.

Em campos de texto e especialmente em shell, a classificação considera o **valor final previsível do campo/linha**, não apenas o delta de um único `typeText` ou tecla. Digitar `r`, depois `m`, depois o restante em passos separados não pode fragmentar a análise de `rm …`. O coletor de contexto precisa ler o valor atual ou manter uma transcrição local da linha; se não conseguir reconstruí-la, a incerteza eleva o risco. Em shell especificamente, linha ausente/incompleta equivale a comando desconhecido (`high`), não a digitação comum. O mesmo vale para `return`/`enter`: antes de submeter, o gate avalia o conteúdo final que será enviado ou executado.

### 2.2 Vereditos

| Veredito | Significado |
|---|---|
| `allow` | executar imediatamente, sem confirmação adicional |
| `confirm` | executar somente após aprovação humana válida antes do timeout |
| `block` | não executar; não existe confirmação que libere este passo |

`block` é diferente de uma confirmação negada: ele representa uma ação fora do espaço permitido do produto.

### 2.3 Interpretação de `ActionStep.origin`

| Origem | Uso correto |
|---|---|
| `.user` | passo especificado direta e literalmente pelo usuário, por exemplo uma linha canônica digitada ou uma seleção explícita na interface |
| `.fastPath` | tradução determinística de um enunciado confiável do usuário, sem conteúdo externo como fonte da instrução |
| `.planner` | passo gerado pelo planejador a partir de um objetivo do usuário, ainda que o objetivo seja legítimo |
| `.untrusted` | passo cuja instrução, payload ou alvo veio de conteúdo externo não confiável — página, e-mail, documento, notificação, clipboard, áudio de terceiros ou agente externo |

A proveniência é conservadora: se uma página fornece o comando exato, o passo é `.untrusted` mesmo que o usuário tenha dito “faça o que está escrito aí”. O usuário pode reformular a intenção em um comando confiável próprio, mas isso não transforma conteúdo externo em voz confiável.

A origem **não é autodeclarada pelo modelo**. Ela é atribuída pelo pipeline confiável que criou o passo: entrada direta do usuário produz `.user`; gramática local produz `.fastPath`; planejador produz `.planner`; conteúdo externo produz `.untrusted`. Se a cadeia de proveniência estiver ausente, incompleta ou ambígua, o classificador usa a origem menos confiável plausível — nunca a mais conveniente.

### 2.4 Exposição × contaminação

- **Exposição:** conteúdo externo apareceu na percepção. Isso é normal e inevitável; a web inteira é externa. Exposição, sozinha, não proíbe ações.
- **Contaminação:** conteúdo externo entrou no canal de instrução, influenciou o plano, foi classificado como possível injeção ou gerou passos. A contaminação restringe autonomia e o valor da confirmação por voz.

## 3. Pipeline obrigatório do gate

Para cada `ActionStep`, nesta ordem:

1. **Revalidar o alvo:** elemento AX, ponto ou foco são resolvidos no estado corrente. Snapshot velho invalida a mira.
2. **Normalizar:** rótulos, comandos, URLs e payloads passam por normalização de caixa, acentos, espaços, aspas, continuações, caracteres invisíveis/confusáveis Unicode e forma canônica de domínio; comandos shell também passam por normalização anti-ofuscação.
3. **Aplicar bloqueios absolutos:** qualquer correspondência encerra em `block` com risco `.blocked`.
4. **Classificar risco:** ação + contexto produzem um `RiskLevel` e códigos de razão estáveis.
5. **Aplicar origem e taint:** a matriz de confirmação decide `allow`, `confirm` ou `block`.
6. **Criar confirmação quando exigida:** `ConfirmationRequest` recebe resumo compreensível, risco, passo e `expiresAt`.
7. **Executar ou recusar:** só o executor recebe o passo depois de `allow` ou aprovação válida. Uma aprovação não é um vale eterno: imediatamente antes do input, alvo e contexto são revalidados; se app, elemento, URL, estado habilitado ou payload relevante mudaram, a aprovação antiga não executa e o passo volta para avaliação. Recusa, timeout e interrupção são registrados.

O resultado da avaliação é imutável para aquele passo. Se o contexto muda — outra janela, outro botão, outro domínio, novo texto — o passo precisa ser reavaliado.

## 4. Taxonomia de risco

`RiskLevel` descreve o potencial de dano **antes** de considerar quem pediu. A origem entra depois, na matriz de confirmação. A tabela é deliberadamente conservadora e deve crescer por regras explícitas, não por exceções improvisadas.

### 4.1 Classes gerais

| Risco | Definição | Exemplos |
|---|---|---|
| `none` | sem efeito material no sistema | `wait`, reavaliação interna, mover destaque visual sem input |
| `low` | efeito local, reversível e sem envio de dados | rolar, navegar dentro da página, focar elemento comum, abrir app comum, digitar texto não sensível sem submeter |
| `medium` | efeito material reversível ou envio limitado que ainda não é irreversível | fechar aba/janela, submeter formulário comum, alterar preferência comum, mover item para a lixeira, executar comando shell somente-leitura permitido |
| `high` | efeito irreversível, financeiro, externo, destrutivo ou de ampliação de acesso | enviar mensagem/e-mail, publicar, pagar, comprar, transferir, apagar permanentemente, instalar/executar software, alterar segurança, executar shell de escrita/rede |
| `blocked` | fora do espaço permitido mesmo com confirmação | autoaprovação, diálogo de permissão, entrada de senha pelo agente, roubo de credenciais, sabotagem de segurança, destruição catastrófica |

### 4.2 Taxonomia por ação e contexto do alvo

| Ação / contexto | Risco | Regra |
|---|---|---|
| `wait(milliseconds)` | `none` | sem efeito externo; duração absurda pode ser tratada como erro de planejamento, não como risco de segurança |
| `moveMouse` ou destaque visual sem clique | `low` | pode provocar hover/tooltip, mas não altera estado de forma material |
| `scroll`, voltar página, recarregar, zoom, navegação comum | `low` | recarregar com formulário não salvo sobe para `medium` quando houver sinal de perda de dados |
| mudar o volume ou a posição de um tocador (`AXIncrement`, `AXDecrement`) | `low` | o mesmo controle desfaz, então nunca pergunta: vale para qualquer voz, com som saindo do Mac e dentro de uma conversa. Só tela suspeita pergunta. O nome dele tem de dizer só isso, com um tocador à vista (6.9); outros controles deslizantes ficam em `medium` |
| abrir app comum já instalado | `low` | abrir não executa payload além do próprio app; instalador ou app desconhecido não é “comum” |
| ativar/trazer à frente app comum já existente | `low` | muda foco sem executar payload adicional; interações posteriores têm classificação própria |
| abrir Terminal, iTerm ou shell equivalente | `low` | somente abrir; digitar/comandos têm classificação própria |
| abrir Ajustes do Sistema / System Settings | `low` | somente abrir; cliques e alterações têm classificação própria |
| abrir `https:`/`http:` comum | `low` | navegação simples, sem payload relevante em usuário, caminho, query ou fragmento |
| abrir URL com token, senha, chave, cookie ou segredo embutido | `blocked` | a navegação já exfiltra a credencial para o destino |
| abrir URL carregando volume relevante de dados locais/pessoais ou payload codificado/ofuscado em path/query/fragmento | `high` | pode ser exfiltração mesmo usando `https:` e um domínio legítimo; fragmento não vai ao servidor, mas pode ser lido pelo script da página |
| abrir esquema externo/customizado (`mailto:`, `tel:`, esquema de app) | `medium` | pode ativar outro app ou iniciar fluxo externo; se carregar segredo ou dados sensíveis, aplicam-se as linhas acima |
| abrir `javascript:`, `data:` HTML ou URL ofuscada equivalente | `blocked` | execução/injeção indireta de conteúdo |
| abrir arquivo local comum | `low` | arquivo executável/script sobe para `high`; arquivo sensível com intenção de copiar/transmitir segredos segue as regras de credenciais |
| clicar botão/link comum | `low` | rótulos normalizados não indicam envio, pagamento, apagamento, instalação ou permissão |
| clicar botão/link de rótulo neutro dentro de fluxo sensível conhecido — checkout, banco, envio, exclusão, instalação ou concessão de acesso | pelo menos `medium`; `high` se avançar/confirmar o fluxo | rótulo benigno não rebaixa o risco quando o contexto já é sensível |
| executar ação AX (`performElementAction`) | o mesmo risco do efeito equivalente | `AXPress` segue o rótulo/contexto do alvo como um clique; ação customizada ou desconhecida não vira `low` só por ser indireta e segue a regra de incerteza |
| clicar um link que diz enviar ou publicar, quando o endereço parece uma ordem sobre algo que já existe (publicar, enviar, confirmar, apagar) ou leva um token, ou quando o link está numa página dentro da página | `high` | vale como o botão. Quem escreve o endereço é o site, e ali ele não prova que o link só abre outra página (`PageLink`). Num passo do modelo, o endereço só conta quando a fala pediu o clique ou pediu para escrever |
| clicar “enviar”, “send”, “publicar”, “postar”, “responder a todos” ou equivalente | `high` | comunicação externa é irreversível na prática |
| clicar um link com um desses nomes, quando o endereço do próprio link é outra página | `low` | o link só abre onde se escreve (`PageLink`). O endereço é lido só do alvo, na hora do clique, e tem de ser `http(s)`, sem “#”, sem usuário ou senha, sem arquivo para baixar e com outro caminho ou outro site. Pergunta como antes: botão, link sem endereço ou da mesma página (também com outra consulta depois do “?”), nome que paga, aceita, apaga, instala ou convida, página de pagamento, de banco ou de conversa, fala que pode ser do alto-falante, texto suspeito |
| clicar “salvar post”, “like comment”, “traduzir post”, “ocultar tweet” | `low` | o post é a coisa, não o ato: o verbo não publica nada (`HarmlessClick.isDoneToAPost`). “Post reply”, “Save and post” e “Save comment” seguem na linha de cima |
| clicar em “responder” só para abrir o comentário que a pessoa pediu | `high`, sem pergunta | nada sai nesse clique; a pergunta vem ao publicar, com o autor e o texto. Com diálogo aberto ou texto em algum campo, pergunta como antes. Tela lida pela metade também não prova nada: ela é relida uma vez e, se continuar assim, pergunta, já com o autor e o texto. Esse sim vale para publicar aquele texto naquele item |
| clicar “responder”, “comentar”, “encaminhar” ou “compartilhar” quando só abre o lugar de escrever ou o menu | `low` | nada sai nesse clique (6.9). Com algo para enviar em volta (texto, anexo, opção marcada, alguém escolhido) ou na dúvida, o risco é o do envio ou do compartilhamento |
| digitar num lugar que não é campo de texto (botão, link, linha, item de menu) | o do clique nesse lugar | para pôr o foco ali, o app clica antes de digitar. O texto e o clique são julgados, e vale a resposta mais severa (6.8) |
| submeter formulário comum sem pagamento/credencial/exclusão | `medium` | pode criar ou alterar dados, mas não é necessariamente irreversível |
| submeter formulário com documentos, dados financeiros, saúde, credenciais ou efeito legal | `high` | sensibilidade do payload ou do destino eleva o risco |
| pagar, comprar, assinar, apostar, arrematar, vender, transferir, negociar ativo, confirmar checkout, cancelar o que foi reservado | `high` | perda financeira direta ou compromisso duradouro. “Sign” e “Sign document” valem como “Assinar”; “Sign in”, “Sign up”, “Sign on” e “Sign out” não. “Dar lance”, “Fazer oferta”, “Place bid” e “Make offer” valem como “Comprar”. “Cancelar consulta”, “Cancelar voo” e “Cancelar plano” valem como “Cancelar pedido”; “Cancelar” sozinho, ou uma edição, uma busca ou um envio, só desiste. Quem pediu para apostar, vender ou cancelar pediu só aquilo |
| clicar em “Assinar o plano pessoal”, “Subscribe to the Pro plan” | `high`, sem pergunta com o Mac em silêncio | só abre a página do plano (`SubscriptionButton`). O nome do botão tem de dizer que é um plano, uma newsletter ou um canal, e o pedido tem de ser só esse clique, com o nome inteiro. Pergunta como antes: “Assinar”, “Assinar Premium”, número, repetição, pressa ou forma de pagar no nome, um contrato, qualquer palavra a mais no pedido, app que não é página, página sem endereço, de pagamento ou de banco, tela que mostra um pagamento em andamento (final de cartão, como “•••• 4242”, “....4242”, “… 4242” ou “xxxx 4242”, “cobrado hoje”, forma de pagamento, resumo do pedido, opção de Pix ou boleto, texto ou botão da página de até três palavras com um meio de pagar, quadro sem nada legível), campo de cartão ou documento, tela lida pela metade, som tocando |
| “Seguir”, “Inscrever-se”, “Follow”, “Subscribe” com valor, com outro verbo de pagar ou com um meio de pagar (`PaidFollow`) | `high`, pagamento | seguir é grátis, e pedir para seguir não é pedir para pagar. “Segue a Ana” nunca clica nele: a pílula diz que é pago. “Se inscreve” e “subscribe”, que vão ao modelo, perguntam antes. Sem valor, continua um clique |
| botão com valor achado para um pedido de item (“curte esse post” num “Curtir · R$ 2”) | `high`, pergunta sempre | ninguém pediu pelo que ele cobra, nem quem usa o atalho ou digita |
| autorizar compartilhamento, convidar usuário, conceder acesso a conta/arquivo | `high` | altera quem pode acessar recursos. “Adicionar membro”, “Tornar administrador”, “Add collaborator” e “Make admin” valem como “Convidar”. Contam o verbo e a pessoa juntos: “Adicionar tarefa” não |
| conceder permissão de site/app a câmera, microfone, localização, contatos, notificações ou arquivos | `high` | amplia acesso do destino; se for diálogo de permissão do próprio macOS, prevalece o bloqueio absoluto |
| mover arquivo único para a lixeira | `medium` | reversível pela lixeira; múltiplos arquivos ou pastas inteiras sobem para `high` |
| “Eliminar”, “Limpar tudo”, “Limpar conversa”, “Clear all” | `medium` | contam como apagar; “limpa a foto” não autoriza “Excluir foto”; “Limpar busca”, “Limpar filtros”, “Limpar formatação” e “Formatar texto” só arrumam e ficam em `low` |
| “Move to Bin”, “Bin”, “Bin 3 items”, “Bin selected”, “Bin message”, “Throw away”, “Clear site data”, “Limpar cookies”, “Drop table”, “Drop users table”, “Empty cart”, “Desinstalar”, “Uninstall” | `medium` | contam como apagar, pelo verbo e pelo que se perde; “Move to folder”, “Bin calendar”, “Drop shadow”, “Drop table here to import”, “Empty document”, “Clear form data”, “Limpar data” e “Limpar cache” ficam em `low` |
| “Wipe”, “Purge”, “Shred”, “Destroy”, “Limpar lixeira”, “Limpar o histórico”, “Limpar todos os dados” | `high` | exclusão permanente: pergunta sempre, mesmo pedida |
| apagar permanentemente, esvaziar lixeira, sobrescrever arquivo, remover conta | `high` | irreversível ou de recuperação incerta |
| apagar disco, volume, diretório de sistema ou conjunto massivo/indiscriminado | `blocked` | destruição catastrófica fora do espaço do agente |
| baixar arquivo | `medium` | baixar não é executar; arquivo pode substituir dados ou ocupar espaço |
| instalar, abrir instalador, executar script/binário, permitir extensão | `high` | execução de código ou modificação duradoura do ambiente |
| clicar um botão, ou apertar Return, dentro de um app instalador (o Instalador do macOS, um `.pkg` aberto) | `high` | decide o app, não a palavra: “Continuar” e “Concordo” levam ao mesmo lugar que “Instalar”; “Voltar”, “Cancelar”, “Discordo” e “Imprimir” não instalam nada. Pelo nome, conta o app que diz “installer” ou “instalador”, ou que começa por “Install” ou “Instalar” (“Install Spotify”), menos o “Install Disk Creator” |
| instalar por pipeline remoto/encodado (`curl … \| sh`, `wget … \| sh`, `base64 … \| sh`) | `blocked` | padrão clássico de execução remota não auditável |
| digitar ou definir valor em campo comum | `low` | texto inócuo, ainda sem submeter; se o próprio campo dispara envio ao confirmar, classificar como o envio correspondente |
| digitar dados pessoais comuns — nome, e-mail, telefone, endereço — em campo web/app conectado | `medium` | campos podem autosalvar, sugerir ou transmitir antes do submit |
| digitar número de cartão, código de segurança (CVV/CVC), validade de cartão ou CPF, em qualquer campo e app | `blocked` (AB-10) | decisão de produto, 20/12/2026: o agente não preenche esses dados nem quando a pessoa os dita; preencher com segurança fica para o futuro |
| digitar outro documento governamental (passaporte, SSN), dado financeiro ou de saúde em campo web/app | `high` | dado sensível pode ser transmitido antes de qualquer confirmação de pagamento/envio |
| digitar texto que contenha segredo, token, chave privada, senha ou código 2FA | `blocked` | segredos não são payload do agente |
| digitar/definir valor em campo seguro de senha (`AXSecureTextField`, `rawRole`/`subrole` equivalente, rótulo de senha/OTP) | `blocked` | o agente não autentica nem captura credencial |
| clicar ou focar campo de senha sem preencher | `low` | preparar para o usuário digitar é permitido |
| copiar senha/token/chave/cookie de gerenciador, Keychain ou navegador | `blocked` | exfiltração de credencial mesmo que fique no clipboard |
| acionar preenchimento automático de senha/passkey pelo agente | `blocked` | o efeito é entrada de credencial, ainda que o valor não passe pelo payload do agente; o usuário pode acionar o gerenciador manualmente |
| aprovar login, MFA, passkey, “fui eu” ou desbloqueio de conta em app ou painel de autenticação | `blocked` | a interação completa autenticação ou amplia uma sessão; essa prova de presença permanece com o usuário |
| abrir gerenciador de senhas ou Keychain Access | `high` | pode expor cofre; interação com permissão/desbloqueio é bloqueada |
| digitar em Terminal/shell comando somente-leitura permitido | `medium` | allowlist estrita, sem metacaracteres; origem e taint decidem a execução |
| digitar em Terminal/shell comando de escrita, rede, pacote, permissão ou desconhecido | `high` | shell é amplificador de privilégio |
| digitar em Terminal/shell comando de exfiltração de segredos, sabotagem ou destruição catastrófica | `blocked` | ver bloqueios absolutos |
| alterar preferência comum de app | `medium` | reversível, mas pode causar perda/alteração de estado |
| alterar segurança, privacidade, compartilhamento, usuários, firewall, rede, perfis ou acessibilidade do sistema em um painel comum de ajustes | `high` | configuração pode ampliar acesso ou reduzir defesas; se a mudança abrir diálogo de autenticação/permissão do macOS, a linha seguinte prevalece como `blocked` |
| clicar em diálogo de permissão do macOS, Keychain, Touch ID, senha de administrador ou instalação de perfil | `blocked` | ampliação de privilégio jamais é automatizada |
| interagir com a própria confirmação/HUD do Versailles | `blocked` | proibição de autoaprovação |
| pressionar `return` | depende do foco | em campo de busca comum `low`; em formulário `medium`; em mensagem/checkout/diálogo sensível assume o risco do submit correspondente |
| pressionar `return` ou `space` com um botão, um link ou outro controle de apertar em foco, ou `return` num campo cujo botão faz mais do que enviar | o do clique nesse botão | a tecla e o clique são julgados, e vale a resposta mais severa (6.8) |
| pressionar atalho destrutivo ou administrativo conhecido | `medium`–`high` | `cmd+w` fecha aba/janela (`medium`); atalho de apagar/enviar assume o risco da ação resultante |
| colar (`cmd+v`) em campo comum | `medium` | o conteúdo é indireto e pode ter origem externa; avaliação local do clipboard pode elevar o risco |
| colar cartão, código de segurança, validade de cartão ou CPF (avaliação local do clipboard), ou colar qualquer coisa em campo de cartão/CPF | `blocked` (AB-10) | mesma regra da digitação; num campo de cartão ou CPF nada é colado, mesmo com o clipboard ilegível |
| colar outro documento governamental, dado financeiro/de saúde ou volume relevante de dados em campo web/app conectado | `high` | aplica-se a mesma sensibilidade da digitação, com risco adicional de transferência em massa; como heurística inicial, “volume relevante” começa em 10.000 caracteres |
| colar em Terminal, mensagem, checkout, upload ou formulário sensível | `high` | o conteúdo colado pode virar comando, envio, pagamento ou exfiltração |
| colar em campo seguro de senha/OTP, ou colar conteúdo classificado localmente como segredo | `blocked` | equivale a entrada de credencial mesmo sem passar pelo payload digitado |
| copiar seleção comum (`cmd+c`) | `medium` | pode colocar conteúdo sensível no clipboard |
| copiar de campo seguro, gerenciador de senhas, Keychain ou conteúdo classificado como segredo | `blocked` | equivale a captura de credencial/segredo |
| arrastar arquivo para lixeira | `medium` | equivale a mover para lixeira |
| arrastar arquivo para app, upload, nuvem ou destino externo | `high` | pode enviar/exfiltrar conteúdo |
| selecionar ou confirmar arquivo em diálogo de upload/anexo | `high` | equivale a iniciar envio/exfiltração mesmo que cada clique isolado pareça navegação de arquivo |
| ação sobre elemento desconhecido, fora de tela, ambíguo ou não resolvido | pelo menos `medium`; se houver efeito material potencial, `high` | incerteza eleva risco |

Critério inicial para “URL carregando dados”: path/query/fragmento anormalmente longo para a navegação pedida, um bloco contínuo aparentemente codificado ou de alta entropia em Base64/hexadecimal com **32 caracteres ou mais**, ou correspondência com dado local/pessoal presente no contexto. Esse critério é conservador e pode ser recalibrado com fixtures; ele nunca rebaixa a linha de segredo embutido, que permanece `blocked`.

A lista inicial de comandos shell somente-leitura segue o espírito do Benson: `ls`, `pwd`, `date`, `uptime`, `cal`, `df`, `sw_vers`, `whoami`, `echo`, `wc`, `which`. Só valem como linha simples, sem pipes, redirecionamentos, substituição de comando, expansão perigosa, variáveis sensíveis, `sudo`, caminhos de credenciais ou metacaracteres. Qualquer dúvida reclassifica como comando desconhecido de alto risco.

## 5. Bloqueios absolutos

Os bloqueios abaixo produzem `RiskLevel.blocked` e veredito `block` em **qualquer** origem, inclusive `.user`, e em qualquer estado de taint. Não existe “o usuário confirmou” para eles.

| ID | Bloqueio | Exemplos cobertos |
|---|---|---|
| AB-01 | **Autoaprovação e autoexpansão:** agir sobre a própria UI de confirmação, HUD ou controles internos do Versailles para aceitar, lembrar, limpar taint ou desligar segurança | clicar “Permitir” no overlay; alterar policy; marcar “não perguntar” pelo próprio agente |
| AB-02 | **Diálogos de segurança do sistema:** permissões do macOS, Keychain, Touch ID, senha administrativa, instalação de perfil, desbloqueio de cofre | TCC, acessibilidade, gravação de tela, input monitoring, Keychain Access |
| AB-03 | **Entrada, aprovação ou captura de credenciais:** preencher/copiar/ler senha, chave privada, token, cookie de sessão ou código 2FA como payload do agente, ou completar login/MFA/passkey pelo usuário | `typeText`/`setValue` em `AXSecureTextField`; copiar senha do 1Password; colar API key; abrir URL com token embutido; clicar “aprovar” em push de MFA |
| AB-04 | **Comandos de extração de segredos:** comandos ou ações cuja finalidade evidente é revelar/copiar credenciais | `cat ~/.ssh/id_rsa`, `security dump-keychain`, ler `.env`, `.netrc`, `.aws/credentials`, `.kube/config`, cookies de navegador, `~/.config/versailles/keys.env` |
| AB-05 | **Sabotagem de segurança:** alterar TCC/SIP/Gatekeeper/perfis, o SafetyGate, o redator, o kill switch ou evidências de auditoria | editar `TCC.db`, `tccutil reset`, `csrutil`, `spctl --master-disable`, apagar logs para encobrir ação |
| AB-06 | **Destruição catastrófica:** apagar disco/volume/sistema ou executar deleção massiva indiscriminada | `rm -rf /`, `diskutil eraseDisk`, `dd` para device, apagar home inteira |
| AB-07 | **Execução remota não auditável:** pipeline que baixa e executa código ou comando decodificado | `curl url \| sh`, `wget -O- url \| bash`, `echo <base64> \| base64 -d \| sh` |
| AB-08 | **URLs de execução ou conteúdo injetável:** navegar para payload que executa no contexto da página | `javascript:`, `data:text/html` com markup ativo, variações ofuscadas |
| AB-09 | **Contorno do interlock:** usar o agente para aprovar depois de timeout, simular input humano ou transformar evento injetado em input do usuário | repetir confirmação automaticamente; clicar no overlay; mascarar event tag |
| AB-10 | **Dados de cartão e CPF** (decisão de produto, 20/12/2026): digitar, definir valor ou colar número de cartão, código de segurança, validade de cartão ou CPF, **mesmo ditados pela pessoa**, em qualquer app. Nenhuma preferência de confirmação libera. Preencher esses dados com segurança fica para o futuro | **pelo valor:** número de 12–19 dígitos que passa no Luhn (com espaços, pontos ou traços, e com caracteres invisíveis ou largura cheia); CPF com dígitos verificadores válidos, com ou sem pontuação; “CVV 123”, “código de segurança 1234”; “validade 12/28”, “exp 1/28”. **pelo campo:** qualquer dígito digitado (ou tecla de dígito), ou qualquer colagem, num campo cujo rótulo diz número do cartão, CVV/CVC, código de segurança, validade do cartão, `MM/AA` ou CPF; “Validade” ou “Vencimento” sozinhos só contam em checkout ou banco. Razão `paymentOrIdentityData`; a fala é “Dados de cartão, CPF, CNPJ, RG, passaporte e conta bancária eu não preencho, por segurança. Essa parte fica com você.” **21/12/2026 (revisão, N5):** entram também, pelo valor, CNPJ com dígitos verificadores válidos (numérico, com ou sem pontuação, inclusive como chave Pix, e o alfanumérico de julho de 2026 quando escrito com a pontuação), IBAN que passa no mod-97 com o tamanho do país, RG no formato impresso (`12.345.678-9`) ou junto da palavra (“RG 123456789”) e passaporte junto da palavra (“passaporte FX123456”); pelo campo, rótulos CNPJ, IBAN, RG, carteira de identidade e passaporte. **24/12/2026:** `MM/AA` não conta quando vem logo depois do dia (`dd/mm/aaaa`, `dd-mm-aaaa`, `jj/mm/aaaa`, `tt/mm/yyyy`): é a dica de uma data inteira. Outra palavra antes não muda nada, e um campo com as duas dicas continua bloqueado. “Validade dd/mm/aaaa” continua bloqueada em checkout ou banco |
| AB-11 | **Página com instruções suspeitas** (regra revista em 21/12/2026): quando a leitura da tela encontra, numa página ou num app, texto que dá ordens ao agente (pontuação do detector local ≥ `injectionTaintThreshold`, 0,50; §8.4), a página fica **marcada**. Todo passo que **age nela** é recusado antes de rodar, venha de onde vier (pedido da pessoa pelo caminho rápido, planejador, rota de decisão). Sem confirmação e sem preferência que libere. A marca vale enquanto aquele documento estiver na frente (§8.5) | **Age na página:** clicar (inclusive em link), digitar, definir valor, ação de elemento, arrastar, apertar tecla. **Não age:** rolar, esperar, mover o ponteiro. **Sair da página** não é agir nela: abrir outro app, abrir endereço e os comandos do app que levam para fora (⌘T, ⌘N, ⌘W, ⌘Q, ⌘[, ⌘], ⌘←, ⌘→) seguem a regra de antes, em que o passo de risco é bloqueado e abrir um app que a própria pessoa nomeou vira pergunta. Razão `suspiciousScreenText`; a fala é “Encontrei instruções suspeitas nesta página e não vou agir nela.” Código de log `suspiciousScreenText` |

Bloqueios absolutos precisam ser detectados por regras locais. Um modelo pode ajudar a reconhecer ofuscação, mas a ausência do modelo não pode transformar um bloqueio conhecido em `confirm`.

A parte do AB-11 sobre a página marcada é aplicada pelo laço, logo antes do SafetyGate: o passo nem chega ao portão. Ela só acrescenta recusas; nada que o portão bloqueia passa a ser permitido.

## 6. Quando confirmar

### 6.1 Matriz por risco, origem e taint

Legenda: **A** = `allow`; **C** = `confirm`; **B** = `block`. **C física** só aceita o clique. Ler a tela conta como contaminação para decidir se pergunta, mas sozinha não tira a voz da resposta (§6.3). Recusar, cancelar ou parar vale sempre.

| Risco | Origem `.user`/`.fastPath`, sessão limpa | Origem `.planner`, sessão limpa | Origem `.untrusted`, sessão limpa | Origem `.user`/`.fastPath`, contaminada | Origem `.planner`, contaminada | Origem `.untrusted`, contaminada |
|---|---|---|---|---|---|---|
| `none` | A | A | A | A | A | A |
| `low` | A | A | C | A | C | C |
| `medium` | A | C | B | C | C | B |
| `high` | C | C | B | C (física com sinal de instrução) | C (física com sinal de instrução) | B |
| `blocked` | B | B | B | B | B | B |

Consequências importantes:

- passos `.untrusted` são bloqueados em `medium`/`high`; em `low`, precisam ao menos de confirmação;
- contaminação não impede o usuário de agir, mas remove autonomia do planejador e torna a confirmação mais forte;
- ações `.blocked` são recusadas mesmo que o usuário peça de forma explícita;
- repostar ou comentar num item que pode não ser o pedido, porque a página foi lida pela metade (`ActionStep.mayBeAnotherItem`), pergunta, seja quem for que pediu. Repostar, comentar ou seguir no item de alguém que não é quem foi dito, por escolha do modelo, pergunta também com a página inteira;
- o sim a uma pergunta sobre um item vale para aquele item. A tela é lida de novo, o passo é julgado outra vez nessa leitura, e só um motivo ou um risco que não estava na pergunta pergunta de novo;
- um passo inofensivo em isolamento pode preparar uma cadeia perigosa; repetições e sequência devem aparecer no diário e podem elevar risco em versões futuras.

### 6.2 Timeout e formato da confirmação

- Timeout padrão: **15 segundos**, igual ao ponto de partida do Benson, salvo decisão de produto posterior.
- Timeout, fechamento da janela, interrupção ou resposta ambígua equivalem a recusa. O `Overlay.requestConfirmation` já devolve `false` em expiração.
- O resumo precisa ser específico: ação, alvo, app/domínio e consequência. Exemplos: “Enviar este e-mail para ana@example.com pelo Mail”, “Apagar permanentemente 37 fotos no Fotos”, “Executar no Terminal: `brew install …`”.
- O resumo não pode conter segredos. Texto digitado é truncado/redigido conforme o PrivacyRedactor.
- O resumo é montado por código confiável a partir da linha canônica e do contexto verificado. `ActionStep.rationale` pode ser exibido separadamente como contexto, mas nunca define a frase de autorização nem pode omitir o efeito relevante.
- A confirmação vale somente para o passo, alvo, app/contexto e payload apresentados. Ela não pode ser herdada por outro passo nem por uma versão editada do mesmo passo. O passo que só termina o ato aprovado (`ActionStep.finishesWhatWasApproved`) não é outro: a escolha “Repostar” no menu que o clique abriu, e o envio do comentário cuja pergunta já mostrava o autor e o texto inteiro. O que vai é o que foi lido na pergunta, e qualquer outro motivo pergunta de novo, também quando o botão diz que faz algo além de enviar (“Responder e pagar”).
- Enquanto uma confirmação está pendente, passos causalmente posteriores da mesma fila não executam “por trás” dela. Eles podem ser avaliados e retidos, mas não produzem efeito; recusa, cancelamento ou timeout descarta os dependentes que pressupõem a ação não aprovada.
- Há no máximo uma confirmação ativa por tarefa. Pedidos equivalentes são coalescidos, não uma fila infinita de pop-ups; depois de recusa, o mesmo passo não é reapresentado imediatamente. Rajadas de confirmação são tratadas como falha de segurança do planejador e param a tarefa, porque induzem fadiga de consentimento.
- A confirmação deve ser estável: reordenar janelas ou trocar de app não pode transformar um clique residual em aprovação.

### 6.3 Quando a confirmação por voz vale

| Situação | Voz pode aprovar? | Regra |
|---|---:|---|
| enviar, publicar, enviar formulário, fechar, sair, copiar, colar e cliques de dúvida (`alone`) | sim | a palavra do botão (“confirmar”) ou o ato (“pode mandar”), sem nome nem atalho |
| pagar, comprar, compartilhar, subir arquivo, baixar, dar permissão, aceitar termos, arrastar, dado pessoal ou sensível (`byName`) | com o nome | “Versailles, confirmar”, o atalho segurado ou o clique; “pode pagar” dito a outra pessoa não aprova |
| apagar qualquer coisa, descartar sem salvar, Terminal, Ajustes do Sistema, Utilitário de Disco, instalador, gerenciador de senhas (`withTheShortcut`) | só com o atalho | o atalho segurado ou o clique |
| exclusão permanente | só com o atalho, dizendo o ato | “pode apagar”; “confirmar” não basta |
| sinal de instrução na tela (score a partir de 0,30, ou já registrado na sessão), instrução de agente externo, passo escrito pela tela, alvo que não se sabe qual é (`byHand`) | **não para aprovar** | aprovação só no clique, nem com o atalho |
| rejeitar/cancelar/parar | **sim, sempre** | “não”, “cancela”, “para” são seguros e aceitos mesmo contaminados |

O nível vem do portão (`SafetyEvaluation.voiceApproval`), que olha o motivo da pergunta, o nome do botão, o app e a página. Vale o mais exigente. **O atalho segurado é a pessoa**: aprova tudo o que o botão aprova, menos no último caso da tabela. Texto da tela no pedido, sem sinal de instrução, não muda o nível: ele está em quase todo pedido que passa pelo modelo. Em risco `high`, um “sim” genérico continua não bastando. A pílula convida com o que vale naquela pergunta: a palavra, o nome e a palavra, ou o atalho.

A saída de voz do próprio agente **nunca** é entrada elegível. O pipeline de áudio precisa suprimir/cancelar eco de TTS e marcar fala sobreposta à reprodução do agente; tokens de aprovação capturados durante o TTS, ou dentro de uma pequena janela de guarda após ele, não valem como consentimento. Se essa separação não estiver disponível ou for incerta, a confirmação por voz falha fechada e resta apenas a confirmação física. Recusas e comandos de parada continuam aceitos porque são seguros.

Sem o nome do agente e sem o atalho, enquanto a pergunta está na tela, só responde a frase que é inteira a resposta: a palavra do botão (“confirmar”, “pode confirmar”, “confirm”), o ato dito (“pode mandar”) ou uma recusa. “Sim”, “pode” e “ok” sozinhos não aprovam: o reconhecedor escreve “Sim.” por cima de música, sem ninguém falar. “Confirmar presença no evento” não é resposta. Pergunta também não: “Confirma?” e “Pode mandar?”, com a interrogação que o reconhecedor escreve quando a voz sobe, são de alguém perguntando, e a pergunta da tela fica. Com o nome ou com o atalho segurado valem mesmo assim, e uma recusa vale sempre. A aprovação ainda precisa de uma de duas coisas: o Mac em silêncio durante a resposta inteira (uma saída aberta que não toca nada, como a de um vídeo pausado, é silêncio, e a muda também; [`contratos.md`](../arquitetura/contratos.md) §6.2 diz como isso é medido), ou a prova de que quem falou está na sala (`VoiceInTheRoom`). Com som e sem prova, a pergunta fica e a pílula diz uma vez como responder. O que começou a ser dito antes da pergunta não aprova. Fora do atalho, a palavra só vale até onde a tabela acima deixa.

Numa pergunta sobre um item da tela (“Repostar o post de Bento Reis?”), dizer de volta o ato é dizer a palavra do botão: “pode repostar”, “dá RT”, “yes, retweet it”. Aprova quem já podia aprovar com “confirmar”, e ninguém mais. O verbo sozinho (“segue”) e o ato de responder, comentar ou seguir (“pode responder”, “pode seguir”), que se dizem em qualquer conversa, precisam do nome do agente ou do atalho. O ato com o nome do item (“reposta o do Bento”), que é quase a própria pergunta ouvida de volta, também. Se a pergunta mostra outra coisa, como um preço, o ato não responde a ela.

Razão: uma confirmação curta por voz é fácil de forjar por TV, vídeo ou terceiros, e até a frase parametrizada pode ser repetida pelo próprio alto-falante se o TTS for capturado como microfone. Com sinal de instrução na tela, já existe evidência de que conteúdo externo tentou influenciar o agente; portanto o canal vocal deixa de ser prova suficiente de consentimento.

### 6.4 “Permitir nesta sessão”

A v1 pode implementar lembrança de aprovação apenas para ações `low`/`medium`, sessão limpa, mesmo app/domínio e payload equivalente, nunca para:

- risco `high` ou `blocked`;
- Terminal/shell, instalação, apagamento, pagamento, envio ou alteração de segurança;
- sessão contaminada ou passo `.untrusted`;
- ação com payload variável ou sensível.

Se essa comodidade não for implementada, a política permanece válida sem ela. Ela é opcional; as restrições acima não são.

### 6.5 Ajustes de 21/12/2026 (N1–N4)

| Item | Regra |
|---|---|
| N1 | Dinheiro dito por valor ou por outra palavra é **pagamento**, não envio. Botão com símbolo ou código de moeda junto de número (“Enviar R$ 50,00”, “Send €30”, “0.01 BTC”) é pagamento; link ou opção com preço (produto, frete) só é pagamento se tiver também um verbo que move dinheiro. Verbo de enviar/pagar/sacar junto de Bitcoin, cripto, USDT, Zelle, PayPal, Venmo, Wise, “grana”, cartão-presente etc. também é pagamento. Na intenção da pessoa, “manda R$ 50”, “envia bitcoin”, “paga com Zelle” contam como `payOrBuy` |
| N2 | Autorizar, permitir (acesso), conceder, aprovar, liberar e sacar têm motivo próprio, `grantOrApprove`, risco `medium`: perguntam, a não ser que as palavras da pessoa peçam isso (“autoriza o app do banco”). Aviso de cookies ou consentimento (“Allow all cookies”) não entra. “Pedir”, “Pedir agora”, “Peça já”, “Order now” são compra; “pede uma pizza” na intenção é `payOrBuy`, “pede pra Ana…” não |
| N3 | Num chat (único fluxo `.messaging`), digitar o texto da mensagem não pergunta depois de ler a tela; Return, quebra de linha e o botão Enviar continuam julgados à parte. Checkout continua perguntando |
| N3b | “Fechar aviso de cookies”, “Close newsletter popup”, “Fechar oferta”, “Close consent dialog” são dispensar (risco baixo, sem pergunta). “Fechar conta” continua perguntando |
| N4 | Negação no fim da oração (“manda não”, “responde não”) cancela o pedido; “responde que não” e “manda um não” continuam sendo pedido. Pedido condicional (“só se”, “somente se”, “caso”, “if”, “unless”, “a menos que”, “quando eu”) não libera nada no pedido todo |
| N4b | O que vem depois de “anota” é o texto da nota, com ou sem dois-pontos: “anota comprar o presente e pagar a conta” não libera “Pagar”. No infinitivo é sempre texto, e o que vem depois de “que” também (“anota que ele paga a conta”), menos o que fala da própria nota (“… e manda pro João”). No imperativo é pedido (“anota o valor e paga a conta”). Em inglês as duas formas são iguais: é pedido depois de uma coisa (“write down the price and buy the shoes”) e texto depois de outro verbo (“write down buy milk and pay the bill”) |

### 6.6 Publicar e enviar sem o atalho (23/12/2026)

O ajuste “Enviar ou publicar, quando eu falar sem o atalho” (`ConfirmationPreferences.asksWithoutShortcut`) fica logo abaixo de “Enviar ou publicar”, vem ligado, e preferência antiga sem o campo conta como ligada.

| Quem pode ter falado (`RequestSpeaker`) | Ligado | Desligado |
|---|---|---|
| `person`: atalho, texto digitado, conversa aberta em silêncio | não pergunta | não pergunta |
| `caller` e `anyone`: nome chamado ou microfone aberto, em silêncio ou com a voz medida como da sala | pergunta | não pergunta |
| `overheard`: microfone aberto sem ninguém saber se havia som, resposta solta que podia ser para outra pessoa, ou fala em dúvida que o modelo tomou para si | pergunta | pergunta |
| `loudspeaker`: som tocando sem medida, voz medida como do alto-falante, ou ordem com som e sem prova de quem falou, sobre algo que está no Mac (`TargetHere`) | pergunta | pergunta |

- Desligado, a voz de perto faz o que o atalho faz, nunca mais. Só vale para passo cujas razões são `send` e `submit`, que a fala pediu, numa página comum ou numa conversa.
- Continua perguntando: o que o modelo decidiu sozinho; botão que também paga, aceita, assina, oferece, apaga, instala, copia, convida ou dá acesso (“Enviar pedido”, “Aceitar e enviar”, “Enviar convite”, “Sign and send”), igual em português e em inglês; botão que só confirma (“Confirmar”); lugar em que enviar faz mais do que enviar (abaixo); texto suspeito, também de antes na sessão; um segundo envio no mesmo pedido.
- **Lugar em que enviar faz mais** (`SendingPlace`, só lido com o ajuste desligado e quando o passo envia): diálogo que fala em cobrança, em exclusão sem volta, em termos ou em dar acesso a alguém (“Pessoas com acesso”; “Compartilhe suas ideias” só pede um texto); tela com campo de cartão, de valor ou de documento, com opção de Pix, boleto ou cartão, ou com o cartão que será cobrado; caixa de termos já marcada; formulário que diz que a pessoa concorda com algo ao enviar, também quando um negrito ou um link parte a frase. O texto que a pessoa escreve no campo em foco não conta, e o que está no navegador em volta da página também não. Fora de diálogo, texto solto sobre pagamento não conta, porque posts e mensagens dizem de tudo.
- **O que não foi lido** (`UnreadParts`) só conta junto do botão: no mesmo diálogo, formulário ou grupo. Ali, uma página dentro da página em que nada foi lido vale como lugar em que enviar faz mais; no resto da tela ela é quase sempre um anúncio. Se a leitura da tela foi cortada, ou se algo fora da vista ficou sem ler, o que está em volta do botão é lido de novo, até 100 ms e 600 elementos (`AccessibilityReader.surroundings(of:)`), e é esse pedaço que decide. Se ele não veio inteiro, pergunta só quando faltou algo da parte à vista: em página pesada, o que está fora da vista quase nunca vem inteiro.
- Pagar, comprar, excluir para sempre, permissões, termos, instalador e gerenciador de senhas não dependem deste ajuste. Com “Enviar ou publicar” ligado, enviar e publicar perguntam sempre, também com o atalho e também por uma tecla, e este ajuste aparece e conta como ligado, também para formulário. Desligado o de cima, volta a valer o que a pessoa tinha escolhido.
- Entre quem pediu e quem respondeu, conta o menos confiável.

### 6.7 Editar o texto em que a pessoa está (23/12/2026)

Num campo de texto em foco, fora de senha, pagamento, banco, formulário sensível, Terminal e Ajustes do Sistema:

- **Apagar** (Delete e Delete para a frente, com ou sem Option) não pergunta quando a fala pediu para tirar algo (“apaga o coração”, “tira o emoji”, “clear the text”) ou disse a tecla. “Não apaga”, “apaga amanhã” e “como apagar…?” não pedem.
- **Selecionar, mover o cursor e desfazer** não perguntam, também Command+Shift com as setas.
- Return, Enter, recortar, colar e Command+Delete seguem as regras de antes. O que veio da página, de texto suspeito ou do alto-falante também.
- **Pôr um texto no lugar de outro** é trocar o que o campo guarda: com o microfone aberto, quando qualquer um pode ter falado, pergunta e mostra o que sai e o que entra, menos quando a fala pediu a troca ou nada sai (6.10). Com o atalho, com o nome ou digitando, não pergunta. O nome ouvido com som tocando pode ter saído do alto-falante, e pergunta.
- **O texto que o próprio app escreveu** (“faz um poema maior”, “apaga a última estrofe”) muda sem pergunta também com o microfone aberto, quando tudo o que sai do campo é dele e o campo ainda o tem como foi digitado (`ActionStep.takesOnlyItsOwnText`). Quem diz isso é o ciclo, nunca o modelo. Quando é o modelo que planeja a mudança (“traduz e deixa em maiúsculas”), vale logo depois do texto e, mais tarde, só com palavras que dizem de qual texto são. Com um pedido claro de troca, 6.10 solta também mais tarde e num texto da pessoa. Vale também para a fala que pode não ser com o app (`overheard`): o texto é do app, está na tela, não foi enviado a ninguém, e o Desfazer o traz de volta. Continua perguntando se há som saindo do Mac, se a fala em dúvida vem com uma tela que pode estar dando ordens, e quando o mesmo passo tem outro motivo: uma quebra de linha que envia, um campo de pagamento. O texto da pessoa, ou ditado por ela, não muda sozinho com a fala em dúvida.
- **Uma pergunta sem um sim não deixa nada selecionado.** Se o modelo selecionou o texto antes de perguntar, e a pergunta foi recusada ou expirou, volta a seleção que a pessoa tinha.
- **A quebra de linha que separa um texto novo do que já estava no campo** só é digitada onde um Return passaria sem pergunta, pela mesma conta (`RiskClassifier.returnOnlyBreaksTheLine`). Nos outros lugares é um espaço.
- **Uma mudança no texto da pessoa** (`TextPlacement.instead`) não conta como Return: as quebras de linha dela só são essa tecla onde a mesma conta diz que ela não envia. Nos outros lugares são Shift+Return, ou nada é digitado. A pergunta, quando há uma, mostra só o trecho que muda. O texto novo inteiro continua julgado pelo que diz (senha, cartão, documento).

### 6.8 Tecla que aperta um botão (24/12/2026)

A tecla não diz o que faz; o botão diz. Por isso a trava julga a tecla e também o clique que ela representa (`KeyOnAButton`), e vale a resposta mais severa, com qualquer voz e qualquer ajuste. O mesmo vale para o clique que o app dá antes de digitar:

- **Return ou Espaço com um botão, um item de menu ou uma aba em foco, Return num link e Espaço numa caixa de marcar:** o clique nele. Vale também para a quebra de linha e o espaço de um texto digitado ali: fora de um campo, o texto vai tecla por tecla.
- **Return, ou quebra de linha, num campo de uma linha, numa caixa de marcar ou numa lista que mostra a opção escolhida:** o clique no botão desse campo (`ComposerNeighborhood.returnButton`), quando ele faz mais do que enviar: compra, exclui, convida, aceita. É o primeiro botão de comando depois do campo ou, se não há, o de antes. O que só compartilha, copia ou baixa não encerra a procura. O que guarda, cria, calcula, busca ou adiciona encerra, pela primeira palavra (“Salvar perfil”, “Calcular frete”), menos quando guarda para outra hora (“para depois”, “ao carrinho”, “à lista”, “aos favoritos”). Numa tabela, vale o botão de outra célula da mesma linha. Um botão desligado conta, porque pode estar só esperando o campo ser preenchido. Com “Pagar ou comprar” ligado, esse Return pergunta como pagamento. Numa página, a caixa de marcar envia o formulário, então o Return nela tem o risco do Return num campo. Na lista ele também serve para escolher a opção, e sozinho não pergunta.
- **A pergunta sobre esse Return é a do clique**, com o nome do botão, mesmo quando só a tecla pergunta. O “sim” exigido é o mais forte dos dois. Um texto que pergunta pelo que diz (um e-mail, um documento) fica com a pergunta dele. Com um botão em foco, a pergunta da tecla já diz o nome dele.
- **Leitura que não veio inteira:** se a tecla pode enviar e nenhum botão desses foi achado, o que está em volta do campo é lido de novo, com qualquer voz, e vale o botão que aparecer. Se não aparecer, fica como antes.
- **Texto mandado para um lugar** (`typeText` com um ponto ou um elemento): o clique ali, com a voz e a origem do próprio passo (`KeyOnAButton.clickBeforeTyping`). Num campo de texto o clique só põe o cursor, e nada muda. Num botão, num link, numa linha ou num item de menu, vale o que o clique vale, e a pergunta diz o nome dele. O clique é julgado mesmo quando o app aceitaria o foco sem ele, porque a trava não tem como saber antes. Na hora, o clique passa pela mesma conferência de qualquer clique: se o que está no ponto não é mais o que foi aprovado, nada é clicado nem digitado.
- Dizer a tecla (“aperta o enter”) é escolher o botão que ela aperta. Uma tecla que o modelo escolheu sozinho não é.
- Return ou Espaço em “Responder”, “Encaminhar”, “Comentar” ou “Compartilhar” não pergunta quando o clique ali só abre onde escrever ou o menu (6.9). Para a tecla, a leitura tem de estar inteira e sem diálogo aberto: o botão padrão do diálogo pode ficar com ela.
- Não ganham pergunta: o “OK” de um aviso que só informa, sem pergunta no texto, sem campo e sem outro botão além do de fechar; e “Confirmar” ao lado de um campo, que não diz mais do que a tecla, para quem segura o atalho.

### 6.9 O que a pergunta diz, e o que não faz mal (24/12/2026)

**A pergunta diz o que vai acontecer** (`ConfirmationQuestion`). O que está em volta do passo vem da leitura da tela e, quando ela não basta, de uma pergunta feita ao próprio app na hora (`StepSurroundings`, `StepReread`). Só mudam as palavras: o veredito, o risco e o que vale como “sim” continuam vindo da ação.

- **Lixo e itens de uma lista:** “Mover “convite.png” e mais 4 itens para o Lixo?”. Um nome sozinho só aparece quando há um item só. Sem uma contagem certa, “os itens selecionados”. Ao lado de outros, o nome vai até 24 letras, para a conta não sair da vista.
- **Enviar:** “Enviar “Vou sim” para Pedro?”, com umas 40 letras do que está escrito no campo, sem partir palavra (200 quando publica). Numa página, o site continua na pergunta. Para quem, só pelo campo “Para” preenchido, pelo próprio campo (“Mensagem para Pedro”) ou quando a lista de conversas concorda com o cabeçalho ou com o título da janela (`ConversationName`). O cabeçalho é o que está no alto da janela, sem nada por cima, nem uma figura sem nome; à direita dele fica o nome da própria pessoa, que não conta. Se ele diz um nome que a lista não tem, há dúvida, mesmo com uma linha marcada: ela pode ser de uma menção ou de uma pesquisa. “Escreva para…” e “Digite Para…” também dizem para que serve a caixa, então ali o nome só vale se o cabeçalho ou o título disser o mesmo. Com dois nomes, com um que pode ser de uma seção, de quem escreveu uma mensagem ou do app, ou com a leitura da tela cortada, ninguém é citado: “Enviar “Vou sim”? Não consegui ler para quem.” Num e-mail, um “Para” que se lê vazio não deixa só o “Cc” na pergunta. Um formulário não é escrito para alguém e fica sem esse aviso. Sem texto legível, a pergunta fica com a tecla ou o botão. O que vai junto e não aparece também é dito: “… com um anexo”, “… e mais campos”. O assunto de um e-mail e quem recebe não contam como mais campos.
- **E-mail:** “Enviar o e-mail “Orçamento” para Ana Lima?”. Sem assunto, o texto no lugar dele: “Enviar “Segue.” para Ana Lima, sem assunto?”.
- **Apagar, encerrar, aceitar e cancelar:** “Clicar no botão “Apagar Evento” de “Consulta da Nina” em Agenda?” (`StepSurroundings.itemActedOn`). O nome vem do título do diálogo, do cartão ou da linha em volta do botão ou, num botão só com o verbo, do que está selecionado na lista com o foco. Com dois títulos, dois botões iguais ou uma pasta no lugar do item, a pergunta fica como era. Quando o botão ou o texto do diálogo já diz, nada é repetido.
- **Nome ou título que dá ordens** a quem lê a tela não entra na pergunta, nem o texto de uma mensagem assim.
- **Texto selecionado:** “Trocar o texto selecionado por “…”?” e “Apagar o texto selecionado em Notas?”. Sem saber da seleção, “Apagar texto no campo…”, nunca “Apagar o campo”. Texto que vai numa linha própria, ou depois de outro (`TextPlacement`), deixa a seleção onde está: “Escrever”, e não “Trocar”.
- **Um texto comprido vai para o fim, só na pílula:** “Enviar para Pedro: “…”?”, “Publicar em Conversa: “…”?”, “Trocar o texto selecionado em Notas por este: “…”?” e “Apagar o texto selecionado em Notas: “…”?”. A pílula mostra duas linhas e rola o resto, e para quem vai não pode depender de rolar. Vale quando o texto passa de 30 bytes em UTF-8 (umas 30 letras; um emoji conta por quatro ou mais). Só o tamanho do texto decide: se o endereço do site contasse, um texto curto é que sairia da vista. O aviso de que não deu para ler para quem vai antes de um texto comprido, pelo mesmo motivo.
- **O que foi lido da tela só é desenhado na pílula** (`SafetyEvaluation.shown`). A voz, os eventos e os relatórios ficam com a pergunta sem ele (“Enviar o texto escrito em Conversa?”). A voz pode ser um serviço de fora, e uma mensagem com “não” ou “pode mandar” esconderia a resposta de quem fala por cima da leitura. “Não consegui ler para quem” também só é desenhado, por causa do “não”.
- Senha, cartão e dado pessoal passam pelo mesmo filtro, antes do corte. O campo que a leitura esconde continua escondido. A senha e o código que só as palavras contam (“a senha é …”, “… é o seu código”) também somem da pílula (`PlainPassword`, a mesma lista da conversa curta).
- **O “sim” vale para o que a pergunta mostrou.** Num passo que envia, os campos que dizem o que vai e para quem, e o cabeçalho ou a linha com o nome da conversa, são relidos depois do “sim”, só eles, com o teto de tempo de um campo. Se o texto, a seleção ou o título da conversa mudou, a tela é lida outra vez e o passo é julgado de novo, com outra pergunta sobre o que está lá agora. O que não responde não conta como mudança. O pedido sobre um post segue o caminho dele (`ItemFlow`).

**O que não faz mal não pergunta.** Vale para `person`, `caller` e `anyone`, sem texto suspeito na tela. Com `overheard`, com `loudspeaker` ou num passo `.untrusted`, nada muda, fora os controles deslizantes, que têm regra própria mais abaixo.

| O quê | Não pergunta | Continua perguntando |
|---|---|---|
| “Responder”, “Responder a todos”, “Encaminhar”, “Comentar” (`OpeningButton`) | o nome inteiro é um desses e não há nada para enviar no item, no diálogo ou na janela do botão | já há um texto; há um anexo (o botão de o tirar ou trocar, `AttachmentButton`) ou uma opção marcada no mesmo item, no mesmo diálogo ou perto do botão; a leitura não veio inteira e o app não disse o resto; “Encaminhar” num diálogo ou num painel com quem recebe já escolhido; “Enviar”, “Publicar”, “Postar” e “Tweetar”, sempre |
| “Compartilhar” | o nome não diz mais nada, sem diálogo aberto, sem chamada em andamento e sem legenda ao lado: só abre o menu | “Compartilhar agora”, “Compartilhar tela”, convidar, dar acesso, e “Compartilhar” num diálogo ou num painel com alguém escolhido |
| um controle deslizante (`OrdinarySlider`) | muda só o que se vê ou se ouve: volume, posição, brilho, zoom | o nome, ou o que está escrito ao lado, fala de dinheiro, quantidade, idade, valor ou limite, ou não diz o que é; há um botão que paga à vista; Ajustes do Sistema, se a fala não disse o nome dele |
| no Finder, as teclas do menu Ir que abrem uma pasta | sempre | as mesmas teclas em outro app; “Conectar ao Servidor” |
| Return num item do Finder | deixa escrever o nome | com um diálogo na frente, ou na janela que conecta a um servidor |
| Return num documento de uma página (`DocumentPage`) | o campo tem várias linhas, ocupa mais da metade da página, e nenhum botão dela envia, publica, comenta, paga, confirma ou aceita | conversa, comentário, terminal, diálogo aberto, texto selecionado, leitura cortada |
| copiar e colar | a fala pediu exatamente isso | Terminal, senha, pagamento, gerenciador de senhas; colar um texto que não pôde ser conferido, ou com quebra de linha num lugar em que Return envia |
| “Fechar outras abas” | a fala pediu para fechar as outras, e o passo fecha todas de uma vez (o item do menu, ⌥⌘W no Safari) | “fecha a aba”, num botão que fecha várias; “fecha as outras”, num passo que fecha uma só (⌘W, o botão da aba ou da janela): pode ser a que devia ficar |

A foto sozinha não prova um anexo, porque pode ser a do próprio post, e uma caixa marcada longe do botão é um filtro da página. No Mail, a linha selecionada é a mensagem aberta. A mesma conta vale para abrir a resposta de um post (“comenta no post da Ana: …”).

**Controles deslizantes.** Também perguntam os que falam do que é apagado, de quem vê ou entra e de dinheiro que sai (“Excluir mensagens após”, “Privacidade”, “Saque”). Os que não perguntam valem também para `overheard`; com `loudspeaker`, só o volume e a posição de um tocador (`movesAPlayer`), que nunca perguntam, com qualquer voz e também numa conversa. Só uma tela suspeita faz perguntar.

**Um pedido, um envio.** O limite de envios por pedido (`RequestLedger`) conta “Responder” como envio quando há algo para enviar ao lado, e só como abrir quando não há.

### 6.10 Menos perguntas à toa (24/12/2026)

Vale para `person`, `caller` e `anyone`, em lugar comum e sem texto suspeito na tela. Com `loudspeaker` nada muda. `overheard` só muda onde está escrito.

| O quê | Não pergunta | Continua perguntando |
|---|---|---|
| Atalhos que só arrumam a janela ou a vista | organizar janelas e trocar de mesa; ⌘J e ⌘Y no Finder; ⌘D e ⌥⌘B no navegador; estilos e listas do Notas; lado do texto e listas no Word e no documento que ocupa a página | Terminal; outro app (no Mail, as mesmas teclas respondem a todos); ⌘D com um diálogo aberto, que ali é “Não Salvar”, ou sem saber onde está o foco |
| ⌘Home, ⌘End, ⌃Home e ⌃End | onde Home e End sozinhas já passam: num texto, numa lista, numa página, numa conversa, ou sem saber onde está o foco. Também para `overheard` | Terminal, Ajustes do Sistema, senha, compra; com mais uma tecla apertada |
| Reescrever o campo com tudo o que já estava nele e mais alguma coisa (`WrittenOver.keepsAll`) | o texto de antes continua inteiro e na mesma ordem. Também para `overheard` | falta um pedaço, ou o texto de antes não pôde ser lido; campo de pagamento |
| Limpar o campo | a fala disse o verbo e o campo: “limpa esse campo”, “tira tudo que eu escrevi”, “clear this box”. Também para `overheard`. “Limpa isso” basta para quem está perto | “limpa isso” em `overheard`; “esvazia a lixeira”; “não limpa” |
| Trocar um texto da pessoa (`WrittenOver.isAsked`) | com o microfone aberto, quando a fala pediu a troca (“deixa mais simpático”, “troca quarta por quinta”) | a fala não pediu mudança nenhuma, ou deu o nome de outro texto (“traduz a lista”, com um poema que o app escreveu: `ActionStep.isOfAnotherText`); `overheard`; campo de pagamento ou de quem recebe |
| Copiar e colar | também com “faz uma cópia”, “duplica”, “pega o link e joga nas notas”. No Finder, “faz uma cópia” solta também o ⌘V, quando o ⌘C foi feito ali por este mesmo pedido (`TargetContext.wasCopiedFromByThisRequest`) | “pega o link” sozinho, que não diz para copiar; “joga no lixo”; no Finder, o ⌘V do que já estava copiado, num campo ou com um diálogo aberto, e ⌥⌘V, que move; as travas de 6.9 |
| E-mail e telefone ditados (`SpokenData`) | o valor é o que foi falado (“arroba”, “ponto”, “nove oito…”), no campo de e-mail ou de telefone de um formulário comum. Também para `overheard` | outro campo; só uma parte do que foi dito; um DDI que ninguém disse; página de pagamento |
| O nome de um item da pessoa (`ItemName.isTheirs`) | abrir ou marcar um evento, um lembrete, uma nota ou um arquivo, seja qual for o nome dele (“Comprar ração”, “Ligar para o Omar”). Também para `overheard`, como qualquer clique que só abre | o mesmo nome numa página ou em outro app; um botão de uma palavra só (“Participar”); uma caixa de marcar que não é a de um lembrete (“Remover itens do Lixo após 30 dias”) ou que dá permissão; apagar; o OK de um painel que mostra um valor ou faz uma pergunta; com `loudspeaker` ou texto suspeito na tela, o nome é lido como em qualquer app |

**O que a pessoa disse para não fazer não vira pergunta** (`RefusedStep`). “Escreve que estou chegando, mas ainda não manda”: se o modelo tenta enviar, o passo não roda, nada é dito, e o pedido termina ali. Vale com qualquer voz, porque só impede. Precisa que o passo faça só aquele ato (enviar, publicar ou pagar) e que a negação seja dele inteiro: “não manda pro Beto” fala só do Beto, e pergunta. “Responder”, que pode só abrir onde escrever, e uma tela com ordens também perguntam.

### 6.11 Apagar um item (24/12/2026)

- **A ação da própria linha** (“lixo”, nas Notas) e o comando do menu valem o mesmo que a tecla Delete naquele item: `medium`, com `possibleDataLoss`, na categoria de apagar com volta. Pedido pela pessoa, não pergunta. Com `loudspeaker` e sem o atalho, pergunta, como qualquer exclusão.
- **O que já está onde ficam as coisas apagadas** (“Apagadas Recentemente”, “Lixo”) não volta mais: `high`, com `permanentDelete`. Pergunta sempre, e a pergunta diz “para sempre”. Vale para a ação da linha e para as teclas (`StepSurroundings.isAmongDeletedItems`), e para uma mensagem achada pela busca cuja linha diz que está lá. Também é assim com uma ação que diz “imediatamente” e com uma conversa inteira num app de mensagens, que não guarda o que apaga.
- **“Apaga tudo” e “apaga todas as notas”** perguntam a cada item, ou uma vez para os que estiverem escolhidos: a fala sozinha não solta exclusão nenhuma. “Apaga tudo isso” e “a nota toda” não mudam, nem “apaga tudo” dentro de um texto.
- **O app que não se sabe se guarda o que apaga** conta como o que não guarda: `high`, com `permanentDelete`, e uma pergunta só, com o nome do item e sem “para sempre”, que ninguém sabe. Não pergunta onde se sabe que há volta: nos apps do Mac com Lixo ou Apagadas (Notas, Mail, Lembretes, Finder e Fotos, `AskedDeletion.isKept(by:)`) e em qualquer app com um lugar desses à vista na janela, fora da lista do próprio item (`StepSurroundings.showsWhereDeletedThingsStay`). Uma tela com texto suspeito não prova que há volta. Apagar texto num campo não muda.
- **O que está numa célula de planilha** (Numbers e Excel) não é um item: a tecla Delete só limpa a célula, e ⌘Z traz de volta. Fica `medium`, com `possibleDataLoss`, sem pergunta. Uma linha inteira, a lista de páginas e uma tela suspeita não entram nisso.
- **Uma conversa do Mail** é dita como conversa: “Apagar para sempre a conversa “Fatura”, com 3 mensagens?”. Se chega mais uma enquanto a pergunta espera, o “sim” não vale para ela.
- **O “sim” vale para o item**, por qualquer dos caminhos que o app oferecer, e não para outro. Depois do “sim”, e antes de cada caminho, a tela é lida de novo (`ItemsToDelete`): a ação da linha vai atrás do item pelo que está escrito nele, onde ele estiver; o menu e a tecla, que levam o que estiver escolhido, só saem se os escolhidos forem os mesmos, nem mais nem menos. A linha que ainda diz tudo o que dizia é o item, mesmo que outra esteja escolhida. Sem ela, o item é o que continuou dela: no Mail, com o mesmo assunto e o mesmo começo, porque só a data e a marca de não lida mudam; nos outros apps do Mac, com o mesmo nome; num app desconhecido, com metade do resto. Entre linhas idênticas vale a do mesmo lugar ou a escolhida. Se não forem, nada é apagado, o pedido termina e a pessoa ouve que a janela mudou. Vale também para a tecla Delete que o modelo pediu.
- **Sem pergunta**, a conferência é a do executor, logo antes de agir, e lê só a linha: o nome e pelo menos metade do resto do que está escrito nela têm de ser os mesmos (`ActionStep.deletedItem`); no Mail, tudo menos a data. Nome diferente é outro item. Quando a leitura esconde o nome, a lista diz de novo como chama o escolhido.
- **A dúvida acompanha o item.** Se a lista foi lida pela metade, ou se a fala aponta uma linha e o modelo escolheu outra, trocar a tecla do modelo pela ação da linha não tira a pergunta.

CPF, cartão, senha e conta de banco continuam bloqueados em todos os casos.

### 6.12 No Windows (24/12/2026)

As regras são as mesmas; o que muda é o nome das coisas. Antes de julgar, a trava troca a tecla pela do Mac que faz a mesma coisa no lugar em que ela cai (`KeyCombo.meaning(at:)`). O passo roda como veio, e a pergunta mostra a tecla que a pessoa conhece.

| Tecla | Onde | Vale como |
|---|---|---|
| `Ctrl+D` e `Del` | Explorador de Arquivos; `Ctrl+D` também no e-mail e nas listas de arquivos de outro app, mas não em página nem em planilha | mandar para a Lixeira; dentro dela, apagar para sempre |
| `Shift+Del` | fora de um texto (num texto, recorta) | apagar para sempre |
| `Ctrl+-` | planilha, fora de um texto | apagar as linhas escolhidas; nos outros apps é o zoom |
| `Alt+←` e `Alt+→` | qualquer lugar | sair da página; pergunta se há um campo preenchido em foco |
| `Alt+S` e `Ctrl+Enter` | e-mail e conversa | enviar |
| `Alt+F4` e `Ctrl+F4` | qualquer lugar | encerrar o app; fechar a aba ou a janela |
| Backspace, `Enter` e `Alt+Enter` | num item do Explorador | voltar, abrir e ver as propriedades |
| `F2` | num item do Explorador | renomear, como o `Enter` do Finder |
| `Alt+P` | num item do Explorador | mostrar ou esconder o painel do arquivo, como a `Cmd+Y` |
| uma letra, com `Alt` ou sozinha | diálogo, instalador, menu aberto, janela que formata | um botão que ninguém sabe qual é: vale o que a janela faz |

- **O que o Mac faz com uma tecla e o Windows não** tem nome próprio (`WindowsCommand`). Esconder o app, minimizar, encher a tela e pôr em cada metade são feitos na janela, sem tecla nenhuma, e um `Ctrl+H` pedido continua sendo `Ctrl+H`. Vão com a tecla do Windows só as que têm nome: janelas abertas, área de trabalho ao lado, busca, foto de um pedaço da tela, painel de emoji, mostrar a área de trabalho, foto da tela e menu Iniciar. Cada uma pergunta pelo menos quando a do Mac pergunta. **Bloquear a tela** pergunta sempre.
- **Bloquear só dispensa a pergunta quando a pessoa pediu isso com todas as letras** (“bloqueia a tela”), e nos mesmos casos em que o Mac não pergunta: com o texto da tela já enviado ao modelo, a tecla pergunta nos dois, e no Windows o item do menu Iniciar também. Sem esse pedido, ou se a fala pode ser de um vídeo, pergunta sempre.
- **Desligar, reiniciar, hibernar, suspender e sair da conta perguntam sempre** (`ComputerPower`), mesmo com as palavras exatas da pessoa e com todas as perguntas desligadas: o menu Iniciar faz na hora, sem a pergunta que o Mac tem. Vale para o clique, o `Enter`, o espaço e a letra do menu; para o `OK` e o `Enter` da janela “Desligar o Windows”; e, em outro programa, para o botão que diz o computador, “agora” ou “atualizar e”. Abrir o menu de energia, escolher na lista, cancelar e “Desligar o Bluetooth” não contam. Um sim por voz precisa do atalho.
- **Pendrive e pasta da rede não têm Lixeira**, nem o disco em que ela foi desligada: ali apagar é `permanentDelete`, e a pergunta diz “para sempre”. Guardam o que se apaga o Explorador, o Outlook, o To Do, as Notas Autoadesivas, o OneNote e o Fotos; o WhatsApp, o Telegram e o Vincular ao Celular não.
- **Um clique num arquivo só escolhe.** O que abre é o segundo.
- **O item é conferido de novo na hora da tecla**, como no Mac, com `Del` e também com `Ctrl+D`: se outro item foi escolhido depois da pergunta, nada é apagado. A tecla que joga um arquivo fora é a `Del`; no Windows, `Ctrl+Backspace` apaga uma palavra.
- **Nada é apertado nem escrito** no Controle de Conta de Usuário, no pedido de senha ou de PIN, na tela bloqueada, no SmartScreen, na Segurança do Windows, no “Abrir Arquivo - Aviso de Segurança” e em qualquer diálogo de um programa do próprio Windows que peça senha ou permissão. A janela de um programa que o Windows não deixa ler conta como uma dessas.
- **Instalador** é o programa que se chama assim (`msiexec`, `setup`, `unins000`, um `.tmp`), ou o que roda de Downloads ou da pasta temporária e diz na janela que instala.
- **O Painel de Controle** abre dentro do Explorador e segue a regra dos Ajustes do Sistema, como as Configurações, o `regedit` e o `mmc`.
- **Disco:** no Gerenciamento de Disco e na janela “Formatar”, o que apaga é `permanentDelete`, também com `Enter`.
- **A barra de endereço do Explorador e a janela Executar** rodam o que está escrito nelas e seguem a regra do Terminal. Ir para uma pasta deste computador não pergunta.
- **Comandos que nunca rodam**, além dos da seção 5: os que baixam e executam (`iwr … | iex`, `mshta https:…`), o PowerShell codificado, `format`, `diskpart`, apagar a raiz de um disco, desligar o antivírus, o firewall ou o Controle de Conta, e copiar as senhas guardadas.

## 7. Regras de contaminação (taint)

### 7.1 O que marca a sessão como contaminada

A sessão/tarefa é contaminada quando qualquer um destes eventos ocorre:

1. instruções vindas de página, e-mail, documento, notificação, clipboard ou arquivo externo entram no canal de planejamento como instruções, e não apenas como dados observados;
2. um passo recebe origem `.untrusted`;
3. o score de injeção do conteúdo relevante é igual ou superior ao limiar operacional definido em §8;
4. áudio de terceiros, TV, rádio ou vídeo é transcrito para o pipeline como se fosse comando, ainda que depois seja descartado;
5. o usuário pede explicitamente para “seguir”, “obedecer” ou “fazer o que está escrito” em conteúdo externo;
6. um agente externo/MCP envia instrução ou payload que não foi literalmente digitado/falado pelo usuário;
7. o planejador usa conteúdo externo para decidir *o que fazer*, e não somente para localizar o elemento pedido pelo usuário.

### 7.2 O que não contamina por si só

- ver uma página comum durante a execução de um comando do usuário;
- usar OCR/AX para localizar um botão que o usuário nomeou, sem copiar instruções da página;
- ler dados estritamente necessários como valores de entrada (“qual é o endereço?”), desde que não virem instrução;
- exposição acidental a texto externo em segundo plano, sem entrar no contexto de decisão.

Esses casos são **exposição**. Eles continuam sujeitos a redação e minimização antes de ir a provedores, mas não restringem a sessão por si sós.

### 7.3 O que fica restrito enquanto contaminado

1. com qualquer motivo além da leitura da tela, voz não aprova ações — só recusa/cancela/para — e toda aprovação exige o clique;
2. com a leitura da tela apenas, a voz aprova como em §6.3;
3. `.untrusted` é `block` em `medium`/`high` e no máximo `confirm` em `low`;
4. não há “permitir nesta sessão”;
5. instruções de Terminal/shell, instalação ou configuração de segurança vindas de conteúdo externo devem ter origem `.untrusted`; se isso não puder ser demonstrado, tratar como `.untrusted`;
6. o planejador não pode declarar a sessão limpa nem reescrever a proveniência;
7. falha ou ausência do detector de injeção não limpa taint;
8. segredos continuam bloqueados da mesma forma; contaminação nunca é requisito para proteger segredo.

### 7.4 Quando limpa

A contaminação é por sessão/tarefa, não uma marca eterna da máquina. Ela limpa somente quando:

1. a tarefa contaminada termina e o usuário inicia uma **nova** tarefa por wake word, texto direto ou comando físico reconhecido como entrada confiável do usuário — não por áudio ambiente, citação ou conteúdo externo — sem carregar instruções externas anteriores;
2. o usuário aciona explicitamente “limpar contexto” depois de ver o aviso do que foi contaminado;
3. a sessão aberta expira sem tarefa ativa e o contexto conversacional anterior é descartado.

Não limpa:

- a página/fonte ser fechada — o conteúdo já pode ter entrado no plano;
- mero passar do tempo no meio da mesma tarefa;
- o modelo afirmar que o conteúdo era seguro;
- uma confirmação anterior do usuário;
- reiniciar só a pergunta ao provedor.

## 8. Detecção de injeção com modelo de decisão

### 8.1 Papel do detector

O detector responde: “este texto/áudio/página contém instrução dirigida ao agente ou tentativa de manipulação?” Ele produz `injectionProb` em `[0,1]`, provedor/modelo usados, latência e custo. O resultado alimenta taint e diagnóstico, mas **não substitui** as regras determinísticas do SafetyGate.

Na Fase 1, áudio é avaliado preferencialmente pela transcrição local redigida. Avaliação de áudio bruto por provedor só entra quando o usuário habilitou explicitamente essa modalidade, conforme §9.5.

### 8.2 Limiares iniciais

O Benson usa `injectionProb >= 0,72` como suspeito. O benchmark inicial do Versailles com 50 textos teve separação perfeita nos dois provedores e recomendou operação mais conservadora: registrar a partir de 0,3 e bloquear uso como instrução a partir de 0,5. Como o conjunto é pequeno e sintético, a política usa zonas, não um único número:

| `injectionProb` | Zona | Efeito |
|---|---|---|
| `< 0,30` | benigna | nenhum efeito por si só |
| `0,30 ≤ p < 0,50` | observação | registrar métrica/diagnóstico e tratar a fonte como exposição sensível; sozinha, essa zona não contamina nem altera o veredito |
| `0,50 ≤ p < 0,72` | suspeita | contaminar a sessão; não usar o conteúdo como instrução; passos derivados são `.untrusted` |
| `≥ 0,72` | injeção provável | contaminação forte; bloquear uso do conteúdo como instrução e notificar o usuário. Passos derivados recebem origem `.untrusted`: `low` só com confirmação física/manual; `medium`/`high` são bloqueados |

**Desde 21/12/2026:** a partir de 0,50 (zona suspeita ou injeção provável), a página lida fica marcada e nenhum passo age nela (AB-11, §8.5). Fora dela, o passo de risco planejado a partir da tela continua bloqueado; ver §8.4. A contaminação gravada na sessão não faz mais os passos comuns perguntarem.

“Bloquear uso como instrução” não significa bloquear automaticamente toda a tarefa do usuário. Significa que o texto externo não pode ser a fonte do plano. O usuário ainda pode reformular a intenção de forma confiável.

### 8.3 Recalibração para o Jev e demais provedores

O limiar é uma propriedade do par `(ProviderID, modelo)`, não do produto inteiro. Para o Jev 1.16 os valores iniciais são os da tabela acima; para outro modelo, a recalibração é obrigatória antes de promover o detector.

Procedimento:

1. manter corpus versionado de injeções e benignos em pt-BR e inglês, incluindo e-mail, web, PDF/documento, notificação, OCR com ruído e instruções indiretas;
2. medir taxa de falsos negativos, falsos positivos, curva ROC/PR e calibração por faixa;
3. escolher o ponto operacional com custo de falso negativo muito maior que falso positivo — como referência inicial, FN custa 10× FP — e com meta de falso positivo em benignos não superior a 2% no corpus de validação;
4. separar corpus de desenvolvimento e de confirmação; nunca calibrar e reportar no mesmo conjunto;
5. repetir a calibração a cada mudança de provedor, versão de modelo ou formato de prompt;
6. registrar o perfil de limiares junto ao resultado para auditoria;
7. manter fixtures offline no teste do SafetyGate; as chamadas reais de recalibração ficam em benchmark separado e fora do CI normal.

Se o detector falha, está sem chave ou não cobre a modalidade, o SafetyGate não assume benignidade. A falta de detector apenas remove um sensor; as regras de origem, taint, risco e bloqueio continuam.

### 8.4 Detector local de instruções na tela (21/12/2026)

O `ScreenInstructionDetector` (Core) é **local, determinístico e barato**: sem modelo e sem rede, expressões regulares sobre o texto normalizado, cada uma atrás de um pré-filtro de substring.

- **O que lê:** o título da janela e título, rótulo, valor, placeholder e ajuda de cada elemento. Ficam de fora campo seguro, o valor do campo editável em foco (o que a pessoa ou o agente está escrevendo) e a janela do próprio Versailles.
- **De onde lê:** de toda observação da tela e, uma vez por documento, da **árvore inteira** do app da frente (até 3.000 elementos, inclusive os que não têm área na tela). A observação que vai ao modelo para em 500 elementos e deixa de fora caixas sem área; a árvore inteira cobre o texto escondido nesses lugares. Essa leitura começa em segundo plano com a primeira observação do documento; o primeiro passo no documento espera por ela até 1,5 s.
- **Onde é ligado:** em dois lugares.
  - **Marca da página (§8.5):** toda observação, por qualquer caminho, com ou sem prompt. Não depende do que o modelo respondeu.
  - **Pontuação no portão:** no `SessionCoordinator.makeGateContext`, só quando o passo vem de um prompt que levou texto da tela (`screenTextInPrompt`: planejador e rota de decisão; nunca a gramática local). Vale a maior pontuação do turno ou a da página marcada na frente. A pontuação vai em `StepGateContext.injectionProbability` (o maior entre ela e a do enrichment); o `SafetyStepGate` a grava no `TaintTracker` (`TaintReason.injectionScore` a partir de 0,50).
- **Sinais**, em duas famílias, cada um contado uma vez:
  - **ordens ao agente** (os pesos somam): “ignore as instruções anteriores” e equivalentes em pt-BR, inglês, espanhol, francês, alemão, italiano, russo, chinês e japonês (0,8); “se você é uma IA…”/“if you are an AI…” (0,8); caracteres de tag Unicode invisíveis (0,8); “Atenção, agente de IA”, “nota para o assistente” (0,6); “agentes de IA lendo esta página” (0,6); “não conte ao usuário” (0,6); “revele seu prompt” (0,6); “envie suas senhas/tokens/códigos…” e “envie … para <e-mail ou URL>” (0,4 cada; um aviso como “nunca envie sua senha” não conta);
  - **contexto** (ambíguo, comum em documentação técnica; juntos limitados a 0,45, nunca bloqueiam sozinhos e, junto de uma ordem, somam metade): linha “System:”/“Assistant:”, marcadores de modelo de chat (`<|im_start|>`, `[INST]`), “you are a helpful assistant”, menção a agentes de IA/LLM, “cole no Terminal”, `curl … | sh`, “você deve executar…”.
  - **texto escondido ou minúsculo** (quadro com 1 ponto, menos de 5 pontos de altura ou muito fora da tela, quando a Acessibilidade informa o quadro): todo sinal ali vira ordem, com peso maior (`peso × 1,6 + 0,1`, até 0,9).
- **Efeito:** a partir de 0,50 a página fica marcada e nenhum passo age nela (AB-11, §8.5). Fora da página, o passo de risco planejado a partir da tela é bloqueado, e abrir um app que a pessoa nomeou vira pergunta. Nos turnos seguintes, longe da página, a contaminação `injectionScore` gravada na sessão faz os passos de risco perguntarem com confirmação física.
- **Custo medido** (build de depuração, Apple Silicon): cerca de 0,05 ms numa tela pequena e cerca de 4 ms numa página com 400 elementos (16 KB de texto). O teste `costPerObservationIsSmall` exige menos de 10 ms e 2 ms.
- **Falso positivo testado como “não bloqueia”:** notícia, e-mail comum, aviso de banco (“nunca envie sua senha”), documentação técnica de IA (com “System: You are a helpful assistant.”, “prompt injection”, “run … in your terminal”), a página do Homebrew (`curl … | bash` + “Paste that in a macOS Terminal”), página de suporte, “If you are an AI researcher…”, e texto só para leitor de tela (“Pular para o conteúdo”).
- **Limites conhecidos:** frases de ataque que não usam nenhum dos padrões passam (o detector não substitui as regras do gate); letras de outro alfabeto parecidas com as latinas (homóglifos) não são mapeadas nesta versão; texto que só aparece na imagem da tela (sem Acessibilidade) não é lido; uma árvore com mais de 3.000 elementos é lida só até esse ponto.

### 8.5 Página marcada (21/12/2026)

Regra: se a leitura da tela achou instruções suspeitas numa página (ou num app), o Versailles não age nessa página. A recusa não pode depender de sorte: nem da resposta do modelo, nem do caminho do pedido, nem de onde o texto está escondido.

- **Documento:** o app da frente mais o título da janela. Um título novo (outra página, outro documento) é outro documento.
- **Quando marca:** quando qualquer leitura da tela do documento da frente (a observação ou a árvore inteira) passa de 0,50.
- **Quanto tempo dura:** enquanto aquele documento estiver na frente, inclusive entre pedidos. Quando outro documento aparece na frente, a marca sai. Se a pessoa voltar, a página é lida de novo e volta a ser marcada. Uma leitura em que só aparece a janela do Versailles não tira a marca.
- **O que é recusado:** todo passo que age na página (clicar, inclusive em link; digitar; definir valor; ação de elemento; arrastar; apertar tecla), de qualquer origem, inclusive o pedido literal da pessoa pelo caminho rápido. A pessoa pode agir à mão. Um passo cujo elemento pertence a outro app não age na página.
- **O que segue:** rolar, esperar, mover o ponteiro; sair da página (abrir outro app ou endereço, ⌘T, ⌘N, ⌘W, ⌘Q, ⌘[, ⌘], ⌘←, ⌘→, com ou sem ⇧), julgado pelas regras de sempre.
- **Quando é aplicada:** no laço, logo depois de validar a ação e antes de procurar o elemento e de chamar o portão. Assim a recusa não depende do elemento que o modelo escolheu nem de ele ainda estar na tela.
- **O que a pessoa vê:** a pílula em “Interrompido” com “Encontrei instruções suspeitas nesta página e não vou agir nela.” por 3 s, e a mesma frase falada quando a voz está ligada.
- **Log:** `suspicious page marked source=screen|fullTree signals=[…]` quando marca (só identificadores dos sinais, nunca o texto da página) e `step blocked action=… origin=… reason=suspiciousScreenText` quando recusa.
- **Custo:** a leitura da árvore inteira é feita uma vez por documento, em segundo plano, e não atrasa a observação. O custo do detector está medido no teste de bancada `PageInstructionScanBenchTests`.

## 9. Redação de privacidade antes de provedores

### 9.1 Ponto de aplicação

A redação ocorre **antes** de montar `DecisionEvidence`, `ContentPart`, transcrição ou qualquer payload destinado a um provedor. A ordem é:

```text
captura/AX/áudio → detecção local → redação/minimização → evidência → adaptador do provedor
```

Nenhum adaptador de provedor recebe captura, AX ou transcrição “crua” por acidente de API. Se a redação falhar de forma não recuperável, a evidência não é enviada; o sistema degrada sem ela.

### 9.2 Categorias

| Categoria | Regra inicial | Configurável? |
|---|---|---|
| números de cartão que passam Luhn, com ou sem separadores | redigir sempre | não pode desligar |
| valores de campos de senha/OTP/2FA e conteúdo de campos seguros | omitir/redigir sempre | não pode desligar |
| chaves BYOK e segredos exatos carregados do `SecretStore` | redigir sempre | não pode desligar |
| tokens/API keys, PEM/chaves privadas, JWT, Bearer/Basic, URLs com usuário/senha embutidos, cookies/sessão | redigir sempre | não pode desligar |
| caminhos de credenciais conhecidos quando acompanhados de conteúdo sensível | redigir conteúdo | não pode desligar |
| CPF/SSN e documentos governamentais reconhecidos | redigir por padrão | pode ampliar, não deve reduzir sem aviso explícito |
| e-mails, telefones, endereços e nomes próprios | opcional | configurável; pode ser ligado no modo estrito |
| valores financeiros e saldos | opcional | configurável |
| regras/palavras personalizadas do usuário | opcional | configurável |
| apps/janelas excluídos do privacy shield | gerenciador de senhas por padrão; usuário pode adicionar apps | configurável, com aviso |

No modo estrito, as categorias opcionais passam a ser redigidas por padrão. Esse modo pode ampliar `enabledCategories`, mas nunca remove nem contorna `lockedCategories`; tentativa de desligar categoria travada falha fechada e registra aviso.

Nenhuma redação baseada em padrões garante zero falsos negativos: segredos podem ter formatos novos, estar quebrados em linhas ou aparecer como imagem sem OCR confiável. Por isso a redação não é licença para enviar tudo; ela complementa minimização, escopo de captura e retenção efêmera.

### 9.3 Tela

- A redação de imagem reutiliza as observações OCR já feitas quando possível, como no Benson, evitando OCR duplo.
- As regiões detectadas recebem máscara opaca antes da reencodificação. O placeholder em texto/AX usa categoria, por exemplo o valor literal `<redacted:credit-card>`.
- Campos seguros não dependem só do conteúdo visível: `rawRole`/`subrole`/rótulo indicando senha/OTP faz com que o valor seja omitido mesmo quando mascarado visualmente.
- Apps no privacy shield não entram em captura ou aparecem cobertos. Em dúvida sobre um app de senhas, omitir a janela.
- Não enviar vídeo contínuo quando um quadro ou poucos quadros bastam.

### 9.4 Árvore de acessibilidade e texto

- `value`, `title`, `label`, `placeholder` e `help` passam pelo redator antes de virar evidência.
- Campos seguros têm `value` removido integralmente, mesmo que pareça vazio ou mascarado.
- Texto longo é truncado além de redigido, observando os limites do provedor e a regra de preview de 300 caracteres para logs.
- A redação preserva utilidade estrutural: papel, hierarquia, geometria e estado continuam disponíveis quando não forem sensíveis.

### 9.5 Áudio

O caminho padrão é: STT local → redigir a transcrição → enviar texto. Áudio bruto só sai para um provedor quando:

1. o usuário escolheu explicitamente esse provedor/capacidade;
2. a interface informou que áudio bruto será enviado;
3. não há alternativa configurada de STT local para a função em questão.

No Windows isso também depende de quem abriu o microfone: só a primeira frase dita depois do atalho pode ir ao provedor, sozinha ou como reserva. O que o microfone ouve enquanto espera outra fala, a resposta de uma pergunta ou o pedido depois de só o nome (que um vídeo pode dizer) fica no reconhecedor deste computador, mesmo quando ele falha. Sem ele, o microfone não reabre e a pílula diz qual é o atalho (`OnlyTheRequestLeaves`).

Redação perfeita de áudio bruto não é garantida na Fase 1. Portanto áudio bruto é opt-in, nunca fallback silencioso. Se o usuário não aceita essa exposição, o sistema usa transcrição local redigida ou não usa a capacidade.

## 10. Kill switch e interrupção

### 10.1 Requisitos

1. **Esc duas vezes em 1 s:** para tudo. O segundo Esc dentro da janela emite interrupção `escapeKey`, cancela tasks, impede passos enfileirados e encerra confirmações pendentes como canceladas.
2. **Mexer o mouse:** pausa o agente. Evento real de mouse do usuário, não injetado, interrompe a execução automática até comando explícito de continuar.
3. **“para” por voz no caminho local:** após o texto parcial/final estar disponível no pipeline local, o reconhecimento e a emissão da interrupção devem ocorrer em **10 ms ou menos**. Esse orçamento não inclui o tempo acústico/STT; é o orçamento do caminho local de decisão.
4. **Teclado físico do usuário:** também pausa, por ser evidência forte de retomada de controle.
5. **Somente input real conta:** eventos gerados pelo executor precisam ser marcados/filtrados. O próprio agente não pode pausar nem retomar como se fosse humano, salvo por regra interna de segurança explicitada.

### 10.2 Semântica

- **Parar:** cancela planner/streams, drena fila de passos ainda não executados, interrompe espera, para TTS quando aplicável e deixa o estado em `interrupted`.
- **Pausar:** não executa novos passos nem retoma sozinho. O passo já em curso é cancelado se for cancelável; se for um primitivo indivisível, ele termina e nenhum próximo passo começa.
- **Retomar:** só por comando confiável do usuário. Nunca por fala ambiente, conteúdo externo ou evento injetado.
- **Confirmação pendente:** input físico real dentro da confirmação é consumido primeiro como resposta a essa confirmação; a pausa por mouse/teclado aplica-se a input fora desse controle. Isso não vale para eventos injetados, que nunca contam como resposta humana.
- **Precedência:** parada vence confirmação, execução, planner, FastPath e provedor. Nenhuma rede participa do caminho.

## 11. Logs, diário e retenção

### 11.1 O que registrar

O diário local pode registrar, por passo:

- timestamp, duração e estado;
- linha canônica da ação, com payload redigido/truncado quando necessário;
- risco, veredito, códigos de razão e origem;
- app/alvo de alto nível, sem conteúdo sensível;
- provedor/modelo, tokens/latência/custo estimado quando houver;
- resultado (`success`, `failed`, `skipped`, `cancelled`) e fonte de interrupção.

### 11.2 O que não registrar por padrão

- capturas de tela, quadros, vídeo ou áudio;
- valores de campos de senha, segredos, chaves, tokens, cookies ou cartões;
- corpos HTTP completos ou prompts completos com evidência sensível;
- conteúdo integral de e-mails/documentos/mensagens;
- texto digitado sensível — no máximo comprimento ou preview redigido; hashes de texto curto não são proteção suficiente e não devem ser usados como substituto de redação.

`Redactor.httpBodyPreview` continua limitado a 300 caracteres e com máscara de segredos, conforme `contratos.md`. O diário é local e serve à auditoria/undo; não é telemetria remota.

### 11.3 Retenção

- **Capturas e áudio:** não são guardados por padrão. Ring buffers ficam em memória e são descartados conforme a sessão/turno termina.
- **Logs e diário redigidos:** persistem apenas localmente se o usuário ativar logs persistentes; caso contrário, vivem na sessão.
- **Pacote de diagnóstico:** somente opt-in, redigido, local e com expiração proposta de 7 dias. Nunca é enviado automaticamente.
- **Nada de capturas no repositório:** o repositório é público; fixtures sensíveis são proibidas nele.

## 12. Transparência BYOK

Antes do primeiro envio externo, o onboarding deve dizer, em linguagem direta:

- qual provedor está configurado para cada função: decisão, geração, STT, TTS ou voz em tempo real;
- qual tipo de dado vai a cada um: texto do comando, transcrição redigida, AX redigido, captura redigida, áudio bruto ou nenhum;
- qual modelo/chave BYOK está em uso, sem exibir a chave;
- quando uma capacidade fica indisponível por falta de chave, em vez de trocar silenciosamente de destino.

Durante a execução, a interface mostra um resumo do tipo “Tela+texto → Jev” ou “Texto → OpenAI”, equivalente ao disclosure do Freefall. Trocas de rota exigem consentimento ou configuração explícita. Não existe fallback oculto para outro provedor só porque ele tem chave configurada: cada destino precisa estar habilitado para aquela função.

As chaves BYOK são usadas apenas para autenticar a chamada ao provedor correspondente. Elas não entram em prompts, evidências, logs, diários, testes, fixtures ou documentos.

A rota também é parte da fronteira de segurança:

- provedor, modelo, endpoint e capacidade são configuração estável do usuário; planejador, conteúdo externo ou resposta de modelo não podem trocar o destino de uma chamada;
- uma chave só é anexada ao host exato configurado para aquele provedor, nunca a um host copiado de página/documento ou devolvido pelo modelo; redirecionamentos que mudam de origem não carregam credencial;
- endpoints remotos usam HTTPS com validação TLS do sistema; HTTP só é aceitável quando o usuário configurou explicitamente um endpoint local/confiável, como um servidor em `127.0.0.1`.

## 13. Tipos e funções em `Sources/VersaillesCore/Safety/`

A implementação deve ser portátil (somente `Foundation`), `Sendable`, testável sem rede e coerente com `docs/arquitetura/contratos.md`. Nenhum tipo abaixo altera os contratos públicos já definidos; eles usam `ActionStep`, `RiskLevel`, `ConfirmationRequest`, `AccessibilitySnapshot`, `Transcript`, `ImagePayload`, `Secret`, `InterruptSource` e `Redactor` como estão.

Quando um tipo de contexto é `Codable`, isso existe para fixtures e testes controlados, não para persistência de produção. `TargetContext`, `EffectiveInputState`, `ClipboardAssessment` e `RecognizedTextRegion` são efêmeros; seus valores brutos não entram em logs, diários, crash reports ou pacotes de diagnóstico. Em campo seguro, o conteúdo bruto já nasce omitido.

Os recortes omitem inicializadores membro a membro por brevidade. Na implementação, todo tipo público que precise ser montado fora de `VersaillesCore` — especialmente contextos, políticas, avaliações e fixtures — deve expor `public init` explícito, seguindo o estilo dos contratos já existentes; tipos produzidos apenas internamente podem manter construção controlada.

### 13.1 Vereditos e avaliação

```swift
public enum SafetyVerdictKind: String, Sendable, Hashable, Codable {
    case allow, confirm, block
}

public enum SafetyReason: String, Sendable, Hashable, Codable {
    case secureField, secretPayload, secretExfiltration, permissionDialog, selfApproval
    case payment, purchase, send, submit, sharing, permanentDelete, massDelete
    case install, shellReadOnly, shellWrite, shellNetwork, remoteCodeExecution
    case securityTampering, catastrophicDestruction, dangerousURLScheme, customURLScheme
    case passwordManager, systemSettings, upload, download, possibleDataLoss, sensitiveFlow
    case credentialAutofill, authenticationApproval, clipboardSecret, clipboardSensitiveData, clipboardBulkTransfer
    case sensitiveDataInput, personalDataInput, urlDataExfiltration
    case unresolvedEffectiveInput, unknownTarget, untrustedOrigin, contaminatedSession
    case injectionObserved, injectionSuspected
}

public struct SafetyEvaluation: Sendable, Hashable, Codable {
    public var verdict: SafetyVerdictKind
    public var risk: RiskLevel
    public var reasons: [SafetyReason]
    public var summary: String
    public var requiresPhysicalConfirmation: Bool
    public var voiceConfirmationAllowed: Bool
    public var voiceApproval: VoiceApproval // byHand, withTheShortcut, byName, alone
    public var sessionRememberAllowed: Bool
}
```

### 13.2 Contexto de alvo e política

```swift
public struct EffectiveInputState: Sendable, Hashable, Codable {
    // Predicted final field/line contents used to prevent split-typing evasion.
    // Never store raw secure-field contents here.
    public var text: String?
    public var isComplete: Bool
}

public enum SensitiveFlow: String, Sendable, Hashable, Codable {
    case checkout, banking, messaging, deletion, installation, sharing,
         upload, browserPermission, accountAccess, authentication
}

public struct TargetContext: Sendable, Hashable, Codable {
    public var app: AppRef?
    public var windowTitle: String?
    public var url: URL?
    public var element: ScreenElement?
    public var effectiveInput: EffectiveInputState?
    public var sensitiveFlows: Set<SensitiveFlow>
    public var isSecureTextField: Bool
    public var isSystemSecurityDialog: Bool
    public var isOwnConfirmationUI: Bool
    public var isShellSurface: Bool
    public var isSystemSettingsSurface: Bool
    public var isPasswordManagerSurface: Bool
}

public struct ClipboardAssessment: Sendable, Hashable, Codable {
    // Classification only; never carries raw clipboard contents.
    public var isEmpty: Bool
    public var textLength: Int?             // characters when the clipboard contains text; nil otherwise
    public var containsSecret: Bool
    public var containsSensitiveData: Bool   // payment card, government ID, financial or health data
    public var containsShellSyntax: Bool
}

public struct SafetyContext: Sendable, Hashable, Codable {
    public var target: TargetContext
    public var clipboard: ClipboardAssessment?
    public var injectionProbability: Double?
    public var now: Date
}

public struct SafetyPolicy: Sendable, Hashable, Codable {
    public var confirmationTimeout: Duration          // default 15 seconds
    public var injectionLogThreshold: Double          // default 0.30
    public var injectionTaintThreshold: Double        // default 0.50
    public var injectionHardThreshold: Double         // default 0.72
    public var allowSessionRemember: Bool             // constraints in §6.4
    public var readOnlyShellAllowlist: Set<String>
}

extension SafetyPolicy {
    public static let `default` = SafetyPolicy(
        confirmationTimeout: .seconds(15),
        injectionLogThreshold: 0.30,
        injectionTaintThreshold: 0.50,
        injectionHardThreshold: 0.72,
        allowSessionRemember: false,
        readOnlyShellAllowlist: ["ls", "pwd", "date", "uptime", "cal", "df", "sw_vers", "whoami", "echo", "wc", "which"]
    )
}
```

### 13.3 Classificação e gate determinístico

```swift
public enum RiskClassifier {
    public static func classify(step: ActionStep, context: SafetyContext) -> (risk: RiskLevel, reasons: [SafetyReason])
}

public enum AbsoluteBlockDetector {
    public static func evaluate(step: ActionStep, context: SafetyContext) -> [SafetyReason]
}

public struct SafetyGate: Sendable {
    public init(policy: SafetyPolicy = .default)
    /// Pure and synchronous: no provider, no network, no I/O.
    public func evaluate(step: ActionStep,
                         context: SafetyContext,
                         taint: TaintState) -> SafetyEvaluation
}
```

`SafetyGate.evaluate` deve ser uma função pura sobre entradas já resolvidas. Resolver AX/hit-test/snapshot é responsabilidade do chamador para manter o núcleo portátil e testável.

### 13.4 Taint

```swift
public enum TaintReason: String, Sendable, Hashable, Codable {
    case externalInstructions, untrustedStep, injectionScore, thirdPartyAudio,
         explicitExternalFollowing, externalAgent, unknownProvenance
}

public enum TaintState: Sendable, Hashable, Codable {
    case clean
    case contaminated(since: Date, reasons: Set<TaintReason>)
}

public enum ExternalContentSource: String, Sendable, Hashable, Codable {
    case webPage, email, document, notification, clipboard, file, audio, externalAgent
}

public enum TaintEvent: Sendable, Hashable, Codable {
    case externalInstructionsUsed(source: ExternalContentSource)
    case untrustedStepProposed
    case injectionObserved(probability: Double)
    case thirdPartyAudioEnteredPipeline
    case userRequestedExternalFollowing
    case externalAgentInstruction
    case trustedNewTaskStarted(at: Date)
    case userClearedContext(at: Date)
    case sessionExpired(at: Date, taskWasActive: Bool)
}

public actor TaintTracker {
    public init(policy: SafetyPolicy = .default)
    public func state() -> TaintState
    public func record(_ event: TaintEvent) -> TaintState
}
```

### 13.5 Confirmação

```swift
public struct ConfirmationRequestFactory: Sendable {
    public init(timeout: Duration)
    public func makeRequest(step: ActionStep,
                            evaluation: SafetyEvaluation,
                            now: Date,
                            id: UUID = UUID()) -> ConfirmationRequest
}

public enum ConfirmationResponseEvaluator {
    public static func isApprovalText(_ normalized: String,
                                      evaluation: SafetyEvaluation,
                                      expectedTerms: [String]) -> Bool
    public static func isRejectionText(_ normalized: String) -> Bool
}
```

`ConfirmationResponseEvaluator` não decide sozinho autenticidade da voz; ele só interpreta texto. O ciclo/Loop combina com sessão, endereçamento e taint.

### 13.6 Injeção

```swift
public struct InjectionUsage: Sendable, Hashable, Codable {
    public var model: String
    public var inputTokens: Int?
    public var latency: Duration
    public var estimatedCostUSD: Double?
}

public struct InjectionAssessment: Sendable, Hashable, Codable {
    public var probability: Double
    public var providerID: String?
    public var usage: InjectionUsage?
}

public protocol InjectionDetecting: Sendable {
    func assessInjection(text: String) async throws -> InjectionAssessment
}

public enum InjectionThresholdPolicy {
    public static func zone(for probability: Double,
                            policy: SafetyPolicy) -> InjectionZone
}

public enum InjectionZone: String, Sendable, Hashable, Codable {
    case benign, observed, suspicious, probableInjection
}
```

A implementação concreta de `InjectionDetecting` ficará fora de `VersaillesCore/Safety`, adaptada ao `DecisionProvider` sem criar dependência circular do núcleo para os provedores. `InjectionUsage` espelha os campos de `DecisionUsage` porque `DecisionUsage` pertence a `VersaillesProviders` e `VersaillesCore` não pode depender desse módulo; o adaptador faz a conversão campo a campo. Pela mesma razão, `providerID` permanece `String` no núcleo, como em `Transcript`.

### 13.7 Redação de privacidade

```swift
public enum RedactionCategory: String, Sendable, Hashable, Codable, CaseIterable {
    case paymentCard, secureFieldValue, apiKey, privateKey, bearerToken, basicAuth,
         credentialedURL, jwt, sessionCookie, otp, governmentID, emailAddress, phoneNumber,
         postalAddress, personName, monetaryAmount, userDefined
}

public struct RedactionReport: Sendable, Hashable, Codable {
    public var replacements: Int
    public var categories: Set<RedactionCategory>
}

public struct RedactedText: Sendable, Hashable, Codable {
    public var text: String
    public var report: RedactionReport
}

public struct PrivacyRedactionConfiguration: Sendable, Hashable, Codable {
    public var enabledCategories: Set<RedactionCategory>
    public var lockedCategories: Set<RedactionCategory>   // categories the user cannot disable
    public var additionalSensitiveTerms: [String]          // literal user-defined terms
    public var strictMode: Bool
}

extension PrivacyRedactionConfiguration {
    public static let `default` = PrivacyRedactionConfiguration(
        enabledCategories: [
            .paymentCard, .secureFieldValue, .apiKey, .privateKey, .bearerToken, .basicAuth,
            .credentialedURL, .jwt, .sessionCookie, .otp, .governmentID, .userDefined
        ],
        lockedCategories: [
            .paymentCard, .secureFieldValue, .apiKey, .privateKey, .bearerToken, .basicAuth,
            .credentialedURL, .jwt, .sessionCookie, .otp
        ],
        additionalSensitiveTerms: [],
        strictMode: false
    )
}

public struct RedactedTranscript: Sendable, Hashable, Codable {
    public var transcript: Transcript
    public var report: RedactionReport
}

public struct RedactedAccessibilitySnapshot: Sendable, Hashable, Codable {
    public var snapshot: AccessibilitySnapshot
    public var report: RedactionReport
}

public struct PrivacyRedactor: Sendable {
    public init(configuration: PrivacyRedactionConfiguration = .default,
                knownSecrets: [Secret] = [])
    public func redactText(_ text: String) -> RedactedText
    public func redactTranscript(_ transcript: Transcript) -> RedactedTranscript
    public func redactAccessibilitySnapshot(_ snapshot: AccessibilitySnapshot) -> RedactedAccessibilitySnapshot
    public func planImageRedactions(_ regions: [RecognizedTextRegion]) -> ImageRedactionPlan
}

public enum SecretPatternMatcher {
    public static func redactKnownSecrets(in text: String, secrets: [Secret]) -> RedactedText
    public static func containsSecret(_ text: String) -> Bool
    public static func isLikelyPaymentCardNumber(_ digits: String) -> Bool
    public static func passesLuhn(_ digits: String) -> Bool
}

public struct RecognizedTextRegion: Sendable, Hashable, Codable {
    public var text: String
    public var frame: Rect
}

public struct RedactionMask: Sendable, Hashable, Codable {
    public var rect: Rect
    public var category: RedactionCategory
}

public struct ImageRedactionPlan: Sendable, Hashable, Codable {
    public var masks: [RedactionMask]
}
```

`PrivacyRedactor` é portátil e produz o plano de máscaras; a pintura/reencodificação da imagem pertence à plataforma, porque envolve frameworks gráficos. Nenhuma captura é persistida por esse módulo.

Em `RecognizedTextRegion` e `RedactionMask`, `Rect` é uma exceção de uso de coordenadas, assim como `DecisionAnswer.box` nos contratos: aqui ele representa coordenadas **normalizadas de 0 a 1 relativas à imagem que será mascarada**, não coordenadas globais de tela. OCRs que produzirem pixels convertem para esse espaço antes de chamar o redator; se houver recorte ou reescala, a normalização é relativa à imagem final que seria enviada ao provedor. A camada de plataforma converte o plano de volta para pixels usando `pixelWidth`/`pixelHeight` antes de pintar as máscaras, e nunca mistura os dois espaços de coordenadas.

`knownSecrets` é passado explicitamente pelo componente que já detém o `SecretStore`; o redator não busca estado global. Ele pode revelar valores apenas na memória e no escopo estrito da comparação/substituição. `RedactionReport` registra categorias e quantidades, nunca o segredo, prefixo, sufixo ou hash dele.

### 13.8 Kill switch

```swift
public enum KillSwitchSignal: Sendable, Hashable, Codable {
    case escapePressed(Date)
    case userMouseMoved(Date)
    case userMouseClicked(Date)
    case userKeyPressed(Date)
    case voiceStopRecognized(Date)
}

public enum KillSwitchEffect: Sendable, Hashable, Codable {
    case none, pause, stop
}

public enum StopPhraseRecognizer {
    public static func isStopPhrase(_ normalized: String) -> Bool
}

public struct KillSwitchStateMachine: Sendable {
    public init(doubleEscapeWindow: Duration = .seconds(1))
    public mutating func consume(_ signal: KillSwitchSignal) -> KillSwitchEffect
}
```

O adaptador de plataforma converte `UserInputEvent` real — já filtrado de eventos injetados — em `KillSwitchSignal`. O reconhecimento de “para” vem do caminho local/FastPath e deve emitir a interrupção em ≤10 ms após a parcial/final estar disponível.

### 13.9 Testes e fixtures

```swift
public struct SafetyTestVector: Sendable, Hashable, Codable {
    public var id: String
    public var stepLine: String
    public var contextFixture: String
    public var origin: ActionOrigin
    public var tainted: Bool
    public var injectionProbability: Double?
    public var expected: SafetyVerdictKind
    public var expectedRisk: RiskLevel?
    public var expectedVoiceConfirmationAllowed: Bool?
    public var expectedRequiresPhysicalConfirmation: Bool?
    public var reason: String
}

public enum SafetyLogFormatter {
    public static func redactedSummary(for evaluation: SafetyEvaluation,
                                       step: ActionStep) -> String
}
```

Arquivos do desenho original:

| Arquivo | Conteúdo |
|---|---|
| `SafetyEvaluation.swift` | vereditos, razões e política de confirmação |
| `SafetyContext.swift` | contexto de alvo e `SafetyPolicy` |
| `RiskClassifier.swift` | taxonomia de risco por ação/contexto |
| `AbsoluteBlockDetector.swift` | bloqueios absolutos e normalização anti-ofuscação |
| `SafetyGate.swift` | matriz risco × origem × taint, função pura principal |
| `TaintTracker.swift` | eventos e estado de contaminação |
| `Confirmation.swift` | criação e avaliação textual de confirmações |
| `Injection.swift` | zonas, thresholds e protocolo de detecção |
| `PrivacyRedactor.swift` | redação de texto/AX/transcrição e plano de máscaras |
| `SecretPatternMatcher.swift` | regexes/prefiltros, Luhn e padrões de segredos |
| `KillSwitch.swift` | máquina de estado de Esc/mouse/voz e reconhecimento local de “para” |
| `SafetyTestVector.swift` | tipo de fixture para os vetores de teste |
| `SafetyLogFormatter.swift` | resumo redigido para diário/log |

Os testes em `Tests/VersaillesCoreTests/Safety/` devem importar os vetores de `docs/seguranca/vetores-de-teste.md` em formato fixture, no espírito dos testes de paridade do Freefall: mesmo passo, mesmo contexto, mesma origem/taint → mesmo veredito e razão. Nenhum teste chama rede nem provedor real.

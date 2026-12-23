# Relatar falha: serviço intermediário

> **Atualização:** o serviço existe em [`relay/`](../../relay/README.md). Ficou mais simples do que
> a proposta abaixo: um servidor Node sem pacotes, limite por endereço de rede (sem identificador
> por instalação) e uma chave do GitHub que só mexe em Issues. Onde houver diferença, vale o `relay/`.

## O que já está pronto no app

A parte portátil fica em `Sources/VersaillesRuntime/FailureReporting/`:

- o registro local começa **desligado** e só grava depois de aceite explícito;
- no Mac, a pasta será injetada como `~/Library/Logs/Versailles/`;
- há no máximo três arquivos de 512 KB, com rotação; desligar a opção apaga esses arquivos;
- cada registro tem data, versão, área, código e mensagem curta, já sem dados pessoais;
- o pacote junta versão do app e do sistema, idioma, modelo do Mac (nunca número de série), últimos erros, comentário opcional limpo e anexo de log limitado;
- o pacote também diz como está a escuta (`voice`): modelo da Apple (`reserved`, `ready`, `missing`, `unsupported`), falhas seguidas do reconhecedor, os níveis do filtro (ruído, mínimo, maior voz ouvida) e o microfone (tipo, taxa e canais). Nunca o nome do aparelho nem o que foi dito;
- `PreparedFailureReport.preview()` mostra exatamente os bytes JSON que serão enviados;
- `FailureReportSending` e `HTTPFailureReportSender` enviam somente depois dessa confirmação, para um endereço configurável, com limite de 256 KB e **nenhum token no app**. A sessão HTTP é efêmera, sem cache ou cookies, e recusa autenticação e redirecionamentos.

O serviço intermediário descrito abaixo é uma proposta e ainda não existe. O app não envia telemetria automática e não abre o GitHub no computador da pessoa.

## Fluxo proposto

1. A pessoa aceita guardar erros localmente ou mantém a opção desligada.
2. Quando quer relatar uma falha, o app monta o pacote e mostra todo o conteúdo.
3. Só depois de “Enviar”, o app faz um `POST` HTTPS para o relay. Não há `Authorization`, cookie ou chave de API nesse pedido. Se for escolhida a opção de limite por instalação, o identificador aleatório será mostrado na revisão antes do envio.
4. O relay limpa os campos de novo, aplica limites e cria a issue no repositório por meio de uma credencial que fica **somente no servidor**.
5. O relay devolve uma referência e, se for adequado, o endereço público da issue. O app mostra a confirmação.

Formato mínimo do pedido: o JSON de `FailureReportPackage`, esquema versão 1. O relay deve rejeitar campos desconhecidos, corpos acima do limite e textos acima dos limites por campo. A resposta mínima é `{"reference":"...","issueURL":"..."}`.

## Proteções necessárias no relay

- **Limpeza independente:** repetir a remoção de e-mails, telefones, números longos, tokens, chaves, URLs com credenciais, caminhos pessoais e conteúdo de fala/digitação/tela. Se houver dúvida, descartar o campo, não publicar o texto original.
- **Sem dados de conta:** não pedir login do GitHub nem e-mail à pessoa. Não guardar IP, user agent ou identificadores em logs de aplicação. O provedor de hospedagem naturalmente vê dados de rede; isso precisa entrar na decisão de privacidade.
- **Limite por aparelho sem criar identificador pessoal:** no app, gerar um ID aleatório por instalação, guardado localmente, só para o relay limitar envios. Esse ID é pseudônimo e deve ser descrito na tela de revisão. Alternativa mais privada: limite por IP no relay, com a ressalva de que várias pessoas podem compartilhar o mesmo IP. A escolha fica pendente.
- **Limites sugeridos:** 3 envios por instalação a cada 24 horas e no máximo 10 por semana; 256 KB por pedido; tempo de retenção técnico mínimo, sem guardar o conteúdo depois de criar a issue.
- **Permissão mínima:** uma GitHub App instalada somente no repositório do Versailles, com permissão **Issues: read and write** (ou apenas a capacidade de criar issue oferecida pela hospedagem). Sem acesso a código, conteúdos, ações, segredos ou administração.
- **Antiabuso:** limite de taxa, rejeição de corpo grande e validação de esquema. Sem CAPTCHA inicialmente; se houver abuso, rever a política antes de coletar mais dados.
- **Segredo:** chave privada da GitHub App em segredo do provedor, nunca no repositório público nem no binário. Rotação e registro de acesso administrativos, sem registrar o conteúdo dos relatos.

## Opções de hospedagem

### Opção A — worker pequeno em plataforma de edge

Um único endpoint HTTPS executa a limpeza, o limite e a chamada à API do GitHub. A chave da GitHub App fica no segredo da plataforma.

- **Vantagens:** pouca operação, resposta rápida, custo baixo para volume pequeno; várias plataformas têm nível gratuito suficiente para começar.
- **Desvantagens:** limites de tempo e de tamanho do provedor; menos controle sobre retenção de logs de rede; a limpeza precisa caber em uma execução curta.
- **Custo estimado:** pode começar em US$ 0/mês dentro da cota gratuita; depois, normalmente alguns dólares por mês em volume baixo. Confirmar a cota e o preço antes de decidir.

### Opção B — serviço mínimo em VPS

Um processo pequeno, com HTTPS, fila curta e uma rotina de criação de issues.

- **Vantagens:** controle maior de logs, retenção, limite por instalação e dependência; fácil inspecionar o serviço.
- **Desvantagens:** exige atualizar sistema, monitorar, fazer backup da configuração e responder a incidentes.
- **Custo estimado:** aproximadamente US$ 5–10/mês em um VPS pequeno, mais tempo de manutenção.

### Opção C — função em nuvem com GitHub App

Uma função HTTP sob demanda, com segredos gerenciados e uma fila para repetir falhas temporárias do GitHub.

- **Vantagens:** paga principalmente por uso, escala sem servidor fixo e separa segredo do app.
- **Desvantagens:** mais peças para operar; filas podem reter conteúdo sensível se forem configuradas sem cuidado. Não usar fila persistente no início.
- **Custo estimado:** possível começar em US$ 0/mês na cota gratuita; em volume baixo, geralmente poucos dólares por mês. Confirmar cobranças de requisições, rede e segredos.

**Recomendação para começar:** opção A, sem fila e sem banco de conteúdo. Se houver necessidade de controle de retenção ou limite por instalação mais forte, reavaliar B.

## O que precisa ser decidido

1. Qual das três hospedagens usar e quem cuidará de atualizações e incidentes.
2. Se o limite por aparelho usará um ID aleatório por instalação (mais preciso, porém pseudônimo) ou somente limite por IP (menos dados, mais sujeito a compartilhamentos e troca de IP).
3. Quantos envios são razoáveis por dia/semana e qual texto explicar isso à pessoa.
4. Se a resposta mostrará o link público da issue; recomendável mostrar somente a referência, para não incentivar dados pessoais nos comentários públicos.
5. Qual política de retenção do provedor é aceitável, inclusive logs de IP e rede.
6. Quem será responsável pela GitHub App, pela rotação da chave e pela revisão das issues recebidas.
7. Se relatos sem nenhum log local também poderão ser enviados; a implementação atual permite pacote com comentário e sem anexo.

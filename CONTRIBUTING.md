[Read in English](#contributing)

# Como contribuir

O Versailles está em pré-alfa e muda várias vezes por dia. Uma pessoa só decide o que entra.

## O que ajuda mais agora

- Testar em Macs diferentes, em português e em inglês, e contar o que falhou. O menu do app tem **Relatar falha**, que
  mostra o que vai e abre a issue por você (num app compilado do código, ele só copia ou salva o relatório).
- Consertar frases que ele entende errado. Os pedidos resolvidos sem modelo estão em `Sources/VersaillesCore/FastPath/`.
- Novas línguas: hoje o app só fala português e inglês, e já pediram chinês. Combine antes.
- Apontar apps e sites em que ele não acha o botão: qual, o que você pediu e o que aconteceu.

## Antes de começar

- **Direto no PR:** conserto de erro com um teste, texto errado, tradução, documentação, teste que faltava.
- **Antes, uma issue e um "pode fazer":** recurso novo, mudança no visual, provedor novo, permissão nova, mudança nas
  regras de segurança e outro sistema (Windows, Linux). Hoje o Versailles é só para Mac, e ainda não está decidido se
  outros sistemas ficam neste repositório.
- Um PR grande sem combinar pode ser fechado sem revisão: é uma pessoa só revisando, e conversar antes poupa trabalho.
- Falha de segurança também vai por issue: conte o que acontece sem publicar o passo a passo nem dados pessoais, e a gente continua dali.

## Como compilar e testar

Precisa do Xcode 27 ou mais novo (Swift 6.4), completo; o teste automático usa o 27.3. Como referência, num Mac M1 de
8 GB com macOS 27.3 e Xcode 27.1, a compilação usou 1,8 GB de disco e levou os tempos abaixo na primeira vez.

```sh
git clone https://github.com/graseeel/Versailles   # para mandar PR, clone o seu fork
cd Versailles
scripts/check-portable.sh   # 6 segundos
scripts/test.sh             # compila (5 min na primeira vez) e testa; aceita --filter VersaillesCoreTests
scripts/package-app.sh      # monta o app: 9 min na primeira vez
```

Na tela de login, sem sessão aberta, alguns testes falham.

Sem identidade da Apple, o `package-app.sh` cria um certificado local num chaveiro próprio e assina o app com ele. O
Gatekeeper responde `rejected`: é esperado, o app não é notarizado. Ele fica em `~/.versailles-build/app-local/`. Para
usar, `scripts/package-app.sh --install` e `open ~/Applications/Versailles.app`. Feche antes a versão baixada, se tiver.

## Como mandar o PR

- Um PR, um assunto. Até umas 400 linhas é fácil de revisar. Mudou a tela? Mande imagem ou vídeo curto, sem dado pessoal.
- Issue e PR em português ou inglês. Código e commits em inglês: `fix(overlay): keep confirmation prompt visible`.
- Os testes do PR só começam depois que alguém do projeto olha o código. É proteção, não erro. Rodam no GitHub.
- Sem prazo de resposta. A `main` anda rápido: podemos pedir para atualizar, ou terminar nós mesmos, com o seu nome no commit.
- Pode usar IA, se você leu, testou e sabe explicar o que mandou. Diga numa linha qual ferramenta usou.
  O agente de código lê o [AGENTS.md](AGENTS.md).
- O que você manda entra com a licença do projeto, Apache 2.0. Não há termo para assinar.

## O que não entra

- Dependência de terceiros, telemetria, chave ou dado pessoal no código ou nas imagens.
- Gravação de voz, imagem ou som de terceiros.
- Frase de teste fixa no produto: o app não pode ter resposta pronta para um pedido específico.
- O que gaste CPU ou memória com o app parado, ou afrouxe o que é sempre bloqueado: senha, cartão, texto suspeito de página.
- Mudança em `.github/workflows` que não seja o assunto do PR.

# Contributing

Versailles is pre-alpha and changes several times a day. One person decides what goes in.

## What helps most right now

- Trying it on different Macs, in Portuguese and English, and telling us what failed. The app menu has **Report a
  problem**, which shows what goes and opens the issue for you (an app built from source only copies or saves it).
- Fixing phrases it gets wrong. Requests handled without a model live in `Sources/VersaillesCore/FastPath/`.
- New languages: today the app only speaks Portuguese and English, and people have asked for Chinese. Ask first.
- Pointing out apps and sites where it can't find the button: which one, what you asked for and what happened.

## Before you start

- **Straight to a pull request:** a bug fix with a test, wrong text, translation, documentation, a missing test.
- **First an issue and a "go ahead":** a new feature, a visual change, a new provider, a new permission, a change to the
  safety rules, and another system (Windows, Linux). Today Versailles is Mac only, and it is not decided yet whether
  other systems live in this repository.
- A large pull request nobody agreed on may be closed without review: one person reviews, and talking first saves work.
- A security flaw also goes in an issue: say what happens without posting the step by step or personal data, and we take it from there.

## Build and test

You need the full Xcode 27 or newer (Swift 6.4); CI uses 27.3. For reference, on an M1 Mac with 8 GB, macOS 27.3 and
Xcode 27.1, the build used 1.8 GB of disk and took the times below on a first run.

```sh
git clone https://github.com/graseeel/Versailles   # to send a pull request, clone your fork
cd Versailles
scripts/check-portable.sh   # 6 seconds
scripts/test.sh             # builds (5 min the first time) and tests; takes --filter VersaillesCoreTests
scripts/package-app.sh      # assembles the app: 9 min the first time
```

At the login window, with no one logged in, some tests fail.

Without an Apple identity, `package-app.sh` creates a local certificate in its own keychain and signs the app with it.
Gatekeeper answers `rejected`: that is expected, the app is not notarized. It is left in `~/.versailles-build/app-local/`.
To use it, `scripts/package-app.sh --install`, then `open ~/Applications/Versailles.app`. Quit the downloaded one first.

## Sending the pull request

- One pull request, one subject. Up to about 400 lines is easy to review. Screen changes need an image or short video,
  with no personal data.
- Issues and pull requests in Portuguese or English. Code and commits in English: `fix(overlay): keep confirmation prompt visible`.
- Tests on your pull request only start after someone from the project reads the code. That is a protection, not an error.
  They run on GitHub.
- No reply deadline. `main` moves fast: we may ask you to update, or finish it ourselves, with your name on the commit.
- You may use AI if you have read and tested what you send and can explain it. Say in one line which tool you used.
  A coding agent reads [AGENTS.md](AGENTS.md).
- What you send comes in under the project's license, Apache 2.0. There is nothing to sign.

## What does not go in

- Third-party dependencies, telemetry, keys or personal data in code or images.
- Recordings of other people's voice, image or sound.
- A fixed test phrase in the product: the app must not have a canned answer for one request.
- Anything that uses CPU or memory while idle, or loosens what is always blocked: passwords, cards, suspicious page text.
- Changes to `.github/workflows` that are not the subject of the pull request.

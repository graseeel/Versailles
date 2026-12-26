# Como publicar uma versão

Para quem mantém o projeto. Mac e Windows saem **sempre juntos**: um lançamento no GitHub, com
o mesmo número e estes cinco arquivos:

| Arquivo | O que é | Quem faz |
|---|---|---|
| `Versailles-<versão>.dmg` | o app do Mac, assinado e notarizado | `scripts/release.sh`, no Mac |
| `Versailles-<versão>.dmg.sha256` | o resumo dele | `scripts/release.sh`, no Mac |
| `Versailles-Setup-<versão>.exe` | o instalador do Windows | `scripts/package-windows.ps1`, no Windows |
| `Versailles-Setup-<versão>.exe.sha256` | o resumo dele | `shasum`, no Mac |
| `Versailles-Setup-<versão>.exe.sha256.sig` | a assinatura do resumo | `scripts/sign-windows-update.sh`, no Mac |

O `.dmg` abre em Macs com chip Apple e macOS 14 ou mais novo sem aviso de segurança. Nenhum
script publica nada: a publicação é o último passo, à mão.

## Uma vez por máquina

1. **Ferramentas.** Xcode 27 (Swift 6.4) ou mais novo, completo (só as Command Line
   Tools não compilam o app), e o `gh` autenticado. Para
   incluir a camada óptica da interface: `xcodebuild -downloadComponent MetalToolchain`.
2. **Certificado.** É preciso participar do Apple Developer Program e ter no chaveiro um
   certificado **Developer ID Application** (Xcode › Settings › Accounts › Manage
   Certificates). Certificados "Apple Development" não servem para distribuir.
3. **Identidade.** Fica fora do repositório, em `~/.config/versailles/signing.env`:

   ```sh
   VERSAILLES_SIGN_IDENTITY="Developer ID Application: <nome> (<TEAMID>)"
   ```

   Também vale a impressão digital do certificado (os 40 caracteres que
   `security find-identity -v -p codesigning` mostra), desde que seja de um
   **Developer ID Application**.

   O mesmo arquivo é usado pelo `package-app.sh`. Para não mudar a identidade das
   compilações locais (o que faria o macOS pedir as permissões de novo), passe a variável
   só no ambiente, na hora de publicar.
4. **Perfil de notarização.** Crie uma senha específica de app na conta Apple e rode:

   ```sh
   xcrun notarytool store-credentials versailles-notary
   ```

   Responda às perguntas no próprio comando; assim a senha não fica no histórico do
   shell. Ela é guardada no chaveiro. Outro nome de perfil: `VERSAILLES_NOTARY_PROFILE`.
5. **Chave da atualização do Windows.** A privada fica só com quem publica, trancada com
   senha, em `~/.config/versailles/atualizacao-windows.pem`. Ela nunca entra no repositório,
   no GitHub, numa máquina Windows nem numa conversa. A pública já está no código, em
   `UpdateReleaseSignature.swift`. Guarde uma cópia da privada e a senha em lugar seguro:
   quem já tem o app só aceita atualização assinada com ela. Sem ela, essas pessoas teriam de
   baixar pela página uma versão com outra chave.

## A cada versão

1. Parta do commit que vai ser publicado, já enviado ao GitHub e com a CI verde.
2. Veja se não falta nada (não altera nada):

   ```sh
   scripts/release.sh --check
   ```

3. Ensaie sem enviar à Apple. O resultado vai para `dist/dry-run/` e **não** deve ser
   distribuído:

   ```sh
   scripts/release.sh --version 0.1.0 --dry-run
   ```

4. Gere a versão. A Apple costuma responder em alguns minutos, duas vezes (app e dmg):

   ```sh
   scripts/release.sh --version 0.1.0
   ```

   Para o app oferecer "Enviar" em "Relatar falha", passe também o endereço do serviço que
   recebe os relatos (veja `relay/PUBLICAR.md`). Sem ele, o app só copia ou salva o relatório:

   ```sh
   VERSAILLES_REPORT_URL="https://<endereço>" scripts/release.sh --version 0.1.1
   ```

   Os arquivos ficam em `~/.versailles-build/release/dist/` (`.dmg` e `.dmg.sha256`).
   Outra pasta: `VERSAILLES_RELEASE_DIR`.
5. **Monte o instalador do Windows**, numa máquina Windows, a partir do **mesmo commit** e com o
   **mesmo número**. São precisos o Swift, o Visual Studio Build Tools e o Inno Setup 6:

    ```powershell
    pwsh -File scripts\package-windows.ps1 -Version 0.1.0 -ForRelease -ReportUrl "https://<endereço>"
    ```

    O endereço é o mesmo que você passou no passo 4 para o Mac. Com `-ForRelease` e sem endereço, o
    pacote para antes de montar, com a mensagem do que falta; uma compilação de teste, sem
    `-ForRelease`, continua saindo sem ele (o app só copia ou salva o relatório).

    Ele sai em `.build\dist\Versailles-Setup-0.1.0.exe`. Não publique o de `-Configuration debug`:
    ele aceita chaves de teste.
6. **Teste o instalador** no Windows antes de assinar: instale, abra e faça um pedido. Copie para
   o Mac o mesmo arquivo que você testou, na pasta do `.dmg`.
7. **Faça o resumo e assine**, no Mac. O instalador tem de estar pronto: se ele mudar depois,
   refaça os dois, nesta ordem:

   ```sh
   cd ~/.versailles-build/release/dist
   shasum -a 256 Versailles-Setup-0.1.0.exe > Versailles-Setup-0.1.0.exe.sha256
   <repositório>/scripts/sign-windows-update.sh Versailles-Setup-0.1.0.exe.sha256
   ```

   O `openssl` pede a senha da chave no terminal. O script confere a assinatura com a chave
   pública do código e só então grava o `.sig`.
8. **Confira os cinco arquivos.** O script falha se faltar algum, se um resumo não bater, se a
   assinatura não for da chave do app ou se `VERSAILLES_REPORT_URL` não estiver posto (o mesmo
   endereço do passo 5):

   ```sh
   VERSAILLES_REPORT_URL="https://<endereço>" scripts/check-release-files.sh ~/.versailles-build/release/dist 0.1.0
   ```

9. **Teste o `.dmg` como quem baixou**, de preferência em outro Mac ou em um usuário novo. Baixe o
   arquivo pelo navegador (só assim o macOS aplica a quarentena), abra o dmg, arraste para
   Aplicativos, abra, conceda as permissões e faça um pedido. Confira a janela do instalador
   no modo claro e no escuro: fundo, posição dos ícones e nomes legíveis. Teste também em um macOS 14,
   se houver.
10. Publique com o comando que o `release.sh` mostra no fim. Ele confere os cinco arquivos e cria
    um **rascunho** no GitHub: confira o texto e se os cinco estão lá, e só então clique em
    publicar. Um lançamento publicado pela metade já é visto pelos apps.

## Como a versão chega a quem já tem o app

Uma vez por dia o app lê `releases/latest` no GitHub, baixa `Versailles-<versão>.dmg` e troca a
si mesmo quando a pessoa sai ou clica em "Reiniciar e atualizar". Para isso funcionar:

- a etiqueta é `v<versão>` com três números, e o nome do `.dmg` é o que o `release.sh` gera;
- a versão está publicada como a mais recente (rascunho e pré-lançamento são ignorados);
- o app e o `.dmg` são assinados pelo **mesmo time** da versão anterior e notarizados. Se o
  time ou o identificador mudar, o app só avisa e abre a página;
- a versão é maior que a anterior. Ele nunca volta: para desfazer uma versão ruim, publique
  outra com número maior. Tirar a versão da página impede que quem ainda não trocou a receba.

No Windows a regra é a mesma, com estas diferenças:

- o app baixa `Versailles-Setup-<versão>.exe` e só o instala se a assinatura do resumo for da chave
  do app e o resumo for do instalador. Se algo não bater, ele diz o que houve e não instala nada;
- sem o `.sha256` ou o `.sig`, ele só avisa e abre a página. Sem o instalador, não oferece a versão;
- só o app instalado troca a si mesmo. Uma cópia noutra pasta só avisa e abre a página;
- versões do Windows feitas antes de a chave entrar no código também só avisam: quem as tem baixa a
  próxima pela página, uma vez.

Para provar no Mac antes de publicar, abra a versão antiga com um endereço deste Mac. Só vale arquivo
local ou `localhost`, e todas as verificações de assinatura continuam valendo:

```sh
open -n /Applications/Versailles.app --args --update-feed /caminho/feed.json
```

O `feed.json` tem o formato do GitHub, com `browser_download_url` apontando para o arquivo:

```json
{"tag_name": "v0.2.2", "assets": [{"name": "Versailles-0.2.2.dmg", "size": 12345678,
  "digest": "sha256:<resumo>", "browser_download_url": "file:///caminho/Versailles-0.2.2.dmg"}]}
```

## A janela do instalador

O `.dmg` abre numa janela com fundo próprio e o ícone do app no disco. Tudo já vai pronto no
repositório; gerar uma versão não abre o Finder nem pede instalação de nada.

- `Resources/DiskImage/background.tiff`: o fundo, em 1x e 2x. Sai de
  `scripts/dmg/draw-background.swift`.
- `Resources/DiskImage/DS_Store`: tamanho da janela, posição dos ícones e fundo. Sai de
  `scripts/dmg/make-ds-store.py`, que precisa dos pacotes `ds_store` e `mac_alias` num venv.
- `scripts/dmg/make-dmg.sh`: monta a imagem. O `release.sh` o chama; sozinho, serve para ver
  a janela sem assinar nada:

  ```sh
  scripts/dmg/make-dmg.sh <pasta>/Versailles.app teste.dmg
  ```

Para mudar o desenho, siga as instruções no começo de cada arquivo. As posições dos ícones
estão nos dois geradores e precisam bater. O nome embaixo de cada ícone é do Finder, que
o escreve em preto quando há imagem de fundo: deixe claro o que fica atrás dele.

## Se algo falhar

- **"not the pair of the public key in the code":** a chave em `~/.config/versailles/` não é a do
  app. Nada foi gravado. Procure a chave certa; não troque a do código para fazer passar.
- **"is not the digest of":** o instalador mudou depois do resumo, ou o resumo foi feito com outro
  programa. Refaça com o `shasum`, no Mac, e assine de novo.
- **"do NOT publish":** as linhas `FAILED` dizem qual dos cinco arquivos está errado.
- **`FAILED  VERSAILLES_REPORT_URL is set`:** o endereço dos relatos não foi posto ao conferir,
  ou o instalador foi montado sem ele. Ponha a variável com o mesmo endereço do passo 5; se o
  instalador saiu sem endereço, monte-o de novo com `-ForRelease -ReportUrl`, e refaça o resumo
  e a assinatura (passo 7).
- **A Apple recusou:** o script imprime o relatório da notarização, que aponta o arquivo e
  o motivo. Nenhum `.dmg` fica em `dist/`.
- **"library not inside the app":** o executável depende de uma biblioteca que só existe
  no Mac de quem compilou. O app quebraria ao abrir em outro Mac.
- **"could not create the disk image":** o motivo aparece logo acima. O script desmonta o que
  montou, mesmo quando falha.
- **`--check` acusa o perfil de notarização:** sem rede o teste também falha.
- **`--check` acusa o perfil de provisionamento:** o de `VERSAILLES_PROVISION_PROFILE` lista
  aparelhos (é de desenvolvimento) ou não pôde ser lido. Ele iria dentro do app: use um de
  Developer ID ou tire a variável.
- **"contains a path under your home folder":** sobrou no app um caminho da sua pasta pessoal,
  que mostra o nome da conta. A compilação de versão já troca esses caminhos; veja o que mudou.

## O que fica público

A assinatura do app mostra, a quem o baixar, o nome e o Team ID do certificado. O registro
do script é filtrado para não repetir esses dados, mas o arquivo distribuído os contém.
Confira o registro antes de colá-lo em um lugar público.

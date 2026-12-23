# Como publicar uma versão

Para quem mantém o projeto. O resultado é `Versailles-<versão>.dmg`, assinado e
notarizado, que abre em Macs com chip Apple e macOS 14 ou mais novo sem aviso de
segurança. O `scripts/release.sh` não publica nada: a publicação é o último passo, à mão.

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
5. **Teste como quem baixou**, de preferência em outro Mac ou em um usuário novo. Baixe o
   arquivo pelo navegador (só assim o macOS aplica a quarentena), abra o dmg, arraste para
   Aplicativos, abra, conceda as permissões e faça um pedido. Confira a janela do instalador
   no modo claro e no escuro: fundo, posição dos ícones e nomes legíveis. Teste também em um macOS 14,
   se houver.
6. Publique com o comando que o script mostra no fim. Ele cria um **rascunho** no GitHub:
   confira o texto e os dois arquivos e só então clique em publicar.

## Como a versão chega a quem já tem o app

Uma vez por dia o app lê `releases/latest` no GitHub, baixa `Versailles-<versão>.dmg` e troca a
si mesmo quando a pessoa sai ou clica em "Reiniciar e atualizar". Para isso funcionar:

- a etiqueta é `v<versão>` com três números, e o nome do `.dmg` é o que o `release.sh` gera;
- a versão está publicada como a mais recente (rascunho e pré-lançamento são ignorados);
- o app e o `.dmg` são assinados pelo **mesmo time** da versão anterior e notarizados. Se o
  time ou o identificador mudar, o app só avisa e abre a página;
- a versão é maior que a anterior. Ele nunca volta: para desfazer uma versão ruim, publique
  outra com número maior. Tirar a versão da página impede que quem ainda não trocou a receba.

Para provar antes de publicar, abra a versão antiga com um endereço deste Mac. Só vale arquivo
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

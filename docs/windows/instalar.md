# Como instalar o Versailles no Windows

O Versailles é gratuito e de código aberto — nada do que existe hoje vai ficar preso em plano pago.

O instalador do Windows **não tem certificado pago** (a assinatura digital paga que confirma para o Windows quem publicou o programa). Por isso, o navegador e o Windows mostram avisos antes de deixar o instalador abrir. Isso é normal e esperado — não quer dizer que o arquivo tenha vírus.

Siga os passos abaixo só se você baixou o instalador direto da [página oficial de versões do Versailles](https://github.com/graseeel/Versailles/releases).

**O que precisa:** Windows 10 versão 1709 ou mais novo, ou Windows 11, num computador com processador Intel ou AMD de 64 bits. Com processador ARM, precisa do Windows 11. Num computador que não serve, o instalador avisa e não instala nada.

---

## 1. Baixar o arquivo

Baixe `Versailles-Setup-<versão>.exe` e `Versailles-Setup-<versão>.exe.sha256` na página de versões.

- **No Microsoft Edge:** se aparecer um aviso dizendo que o arquivo não é comumente baixado, passe o mouse sobre ele na lista de downloads, clique em **…** (Mais ações) → **Manter** → **Mostrar mais** → **Manter mesmo assim**.
- **No Google Chrome:** se o download ficar parado com aviso de arquivo raro ou suspeito, abra os downloads (`Ctrl+J` ou o ícone de seta no canto superior direito), clique em **…** ao lado do arquivo e escolha **Manter** → **Manter mesmo assim**.

*(Se o seu navegador mostrar o aviso em inglês: **Keep** → **Show more** → **Keep anyway**.)*

## 2. Conferir o arquivo pelo SHA-256 (opcional)

Se quiser ter certeza de que o arquivo baixado é exatamente o que publicamos, abra a pasta onde ele está, clique com o botão direito num espaço vazio → **Abrir no Terminal** (ou **PowerShell**) e rode:

```powershell
Get-FileHash .\Versailles-Setup-<versão>.exe -Algorithm SHA256
```

Compare o código longo que aparecer na linha `Hash` com o código dentro de `Versailles-Setup-<versão>.exe.sha256`. Letras maiúsculas e minúsculas dão no mesmo. Se for diferente, **apague o arquivo** e baixe de novo.

## 3. Abrir o instalador

Dê um duplo clique em `Versailles-Setup-<versão>.exe`.

O Windows mostra uma tela azul com o título **"O Windows protegeu o computador"** (em inglês, **"Windows protected your PC"**).

1. Clique em **Mais informações** (*More info*).

![Aviso inicial do Windows SmartScreen (tela em inglês): "Windows protected your PC", link "More info" e botão "Don't run"](figuras/smartscreen-aviso-en.png)

2. Confira se o nome do arquivo é `Versailles-Setup-<versão>.exe`. O campo de editor aparece como **Editor desconhecido** (*Unknown publisher*) porque o instalador não tem certificado pago.
3. Clique em **Executar assim mesmo** (*Run anyway*).

![Segunda tela do aviso (em inglês): "App: Versailles-Setup-0.0.3.exe", "Publisher: Unknown publisher" e botão "Run anyway"](figuras/smartscreen-executar-en.png)

*(Se o Windows mostrar uma janela cinza mais antiga, **"Abrir arquivo – Aviso de segurança"**, dizendo "Fornecedor desconhecido", clique em **Executar**.)*

O instalador vai direto para a tela de instalar. Clique em **Instalar**. O Versailles fica só na sua conta — **não pede senha de administrador**.

## 4. Primeira abertura

Ao terminar, deixe marcada a opção **Iniciar o Versailles** e clique em **Concluir**.

- O ícone do Versailles fica perto do relógio, na barra de tarefas (pode começar atrás da setinha `^`; você pode arrastá-lo para fora para deixá-lo à vista).
- Na primeira vez que abre, ele mostra a configuração inicial.
- O atalho padrão é `Ctrl+Alt+Espaço` (segure para falar, dê um toque rápido para digitar). Você pode trocar em **Configurações › Atalho**.
- O Windows não pede permissão para o Versailles ler a tela, clicar ou digitar. Para usar a voz, basta liberar o **Microfone** (incluindo aplicativos da área de trabalho) nas configurações do Windows.

## 5. Atualizações e desinstalação

- **Atualizações:** uma vez por dia, o Versailles pergunta ao GitHub se há versão nova, sem enviar nada sobre você. Cada atualização do Windows é assinada com uma chave só do dono, e o app confere a assinatura e o código SHA-256 antes de instalar. A nova versão entra quando você sai do Versailles ou clica em **Reiniciar e atualizar**. Se algo impedir a versão nova de abrir, a anterior volta sozinha. Você pode desligar a atualização automática em **Configurações › Geral**.
- **Desinstalação:** ao desinstalar pelo Windows, o desinstalador pergunta se você quer manter as vozes baixadas, as configurações e as chaves dos provedores ou apagar tudo.

## 6. E se aparecer o "Controle Inteligente de Aplicativos"?

Em alguns computadores mais novos com Windows 11, um recurso chamado **Controle Inteligente de Aplicativos** (*Smart App Control*) vem ligado de fábrica. Segundo a [documentação oficial da Microsoft](https://support.microsoft.com/pt-br/windows/perguntas-frequentes-sobre-o-controle-inteligente-de-aplicativos-285ea03d-fa88-4d56-882e-6698afdb7003), quando ele barra um programa sem certificado pago:

- **não aparece** o botão **Executar assim mesmo**;
- **não existe** opção para liberar só um aplicativo.

Se isso acontecer no seu computador, **não desligue o antivírus nem a proteção do Windows**. Nesse computador o Versailles ainda não instala, e a gente quer saber disso: abra um aviso em [github.com/graseeel/Versailles/issues](https://github.com/graseeel/Versailles/issues).

---

*Nota sobre as figuras: as duas telas acima foram capturadas de verdade no Windows com um instalador de teste (sistema em inglês). As telas de aviso do Edge, do Chrome e do Controle Inteligente de Aplicativos não puderam ser capturadas na máquina de teste e estão descritas só em texto.*

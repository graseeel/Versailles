# Como instalar o Versailles no Windows

O Versailles **não tem assinatura digital** (um certificado pago que confirma para o Windows quem publicou o programa). Por isso, o navegador e o Windows mostram avisos antes de deixar o instalador abrir. É esperado — não quer dizer que o arquivo tenha vírus.

Siga os passos abaixo só se você baixou o instalador direto da página oficial de versões do Versailles.

**O que precisa:** Windows 10 versão 1709 ou mais novo, ou Windows 11, num computador com processador Intel ou AMD de 64 bits. Com processador ARM, precisa do Windows 11. Num computador que não serve, o instalador avisa e não instala nada.

---

## 1. Baixar o arquivo

Baixe `Versailles-Setup-<versão>.exe` e o código SHA-256 publicado junto com ele.

- **No Microsoft Edge:** se aparecer um aviso dizendo que o arquivo não é comumente baixado, passe o mouse sobre ele na lista de downloads, clique em **…** (Mais ações) → **Manter** → **Mostrar mais** → **Manter mesmo assim**.
- **No Google Chrome:** se o download ficar parado com aviso de arquivo raro ou suspeito, abra os downloads (`Ctrl+J` ou o ícone de seta no canto superior direito), clique em **…** ao lado do arquivo e escolha **Manter** → **Manter mesmo assim**.

*(Se o seu navegador mostrar o aviso em inglês: **Keep** → **Show more** → **Keep anyway**.)*

## 2. Conferir se o arquivo é o nosso (opcional)

Se quiser ter certeza de que o arquivo baixado é exatamente o que publicamos, abra a pasta onde ele está, clique com o botão direito num espaço vazio → **Abrir no Terminal** (ou **PowerShell**) e rode:

```powershell
Get-FileHash .\Versailles-Setup-<versão>.exe -Algorithm SHA256
```

Compare o código longo que aparecer na linha `Hash` com o código publicado junto com o download. Letras maiúsculas e minúsculas dão no mesmo. Se for diferente, **apague o arquivo** e baixe de novo.

## 3. Abrir o instalador

Dê um duplo clique em `Versailles-Setup-<versão>.exe`.

O Windows pode abrir uma tela azul com o título **"O Windows protegeu o computador"** (em inglês, **"Windows protected your PC"**).

1. Clique no link **Mais informações** (*More info*).

![Aviso inicial do Windows SmartScreen (tela em inglês): "Windows protected your PC", link "More info" e botão "Don't run"](figuras/smartscreen-aviso-en.png)

2. Confira se o nome do arquivo é `Versailles-Setup-<versão>.exe`. O campo de editor aparecerá como **Editor desconhecido** (*Unknown publisher*) porque o app não tem assinatura digital.
3. Clique em **Executar assim mesmo** (*Run anyway*).

![Segunda tela do aviso (em inglês): "App: Versailles-Setup-0.0.3.exe", "Publisher: Unknown publisher" e botão "Run anyway"](figuras/smartscreen-executar-en.png)

*(Se o Windows mostrar uma janela cinza mais antiga, **"Abrir arquivo – Aviso de segurança"**, dizendo "Fornecedor desconhecido", clique em **Executar**.)*

Depois disso, siga as telas do instalador normalmente. O Versailles é instalado só para a sua conta — **não pede senha de administrador**.

## 4. Primeira abertura

Ao terminar, deixe marcada a opção **Iniciar o Versailles** e clique em **Concluir**.

- O ícone do Versailles fica perto do relógio, na barra de tarefas.
- Na primeira vez que abre, ele abre a configuração inicial.

## 5. E se aparecer o "Controle Inteligente de Aplicativos"?

Em alguns computadores mais novos com Windows 11, um recurso chamado **Controle Inteligente de Aplicativos** (*Smart App Control*) vem ligado de fábrica. Segundo a [documentação oficial da Microsoft](https://support.microsoft.com/pt-br/windows/perguntas-frequentes-sobre-o-controle-inteligente-de-aplicativos-285ea03d-fa88-4d56-882e-6698afdb7003), quando ele barra um programa sem assinatura digital:

- **não aparece** o botão **Executar assim mesmo**;
- **não existe** opção para liberar só um aplicativo.

Se isso acontecer no seu computador, **não desligue o antivírus nem a proteção do Windows**. Nesse computador o Versailles ainda não instala, e a gente quer saber disso: abra um aviso em [github.com/graseeel/Versailles/issues](https://github.com/graseeel/Versailles/issues).

---

*Nota sobre as figuras: as duas telas acima foram capturadas de verdade no Windows com um instalador de teste (sistema em inglês). As telas de aviso do Edge, do Chrome e do Controle Inteligente de Aplicativos não puderam ser capturadas na máquina de teste e estão descritas só em texto.*

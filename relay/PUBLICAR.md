# Publicar na Guara Cloud

Uns 5 minutos, uma vez só. A pasta `relay` já precisa estar na `main`.

## 1. Criar a chave do GitHub

No GitHub: sua foto › **Settings** › **Developer settings** › **Personal access tokens** ›
**Fine-grained tokens** › **Generate new token**.

- **Token name:** `versailles-relatos`
- **Expiration:** até 366 dias. Anote a data: quando vencer, os relatos param.
- **Repository access:** **Only select repositories** › `Versailles`
- **Permissions:** só **Issues**, em **Read and write**

Clique em **Generate token** e copie. Ela só aparece uma vez.

## 2. Criar o serviço

1. Abra [este link](https://app.guaracloud.com/services/new?name=relatos&source=dockerfile&service_type=web&repo=graseeel/Versailles&branch=main&root=/relay&dockerfile=Dockerfile&port=3000&is_public=true&env.ADDRESS_HEADER=cf-connecting-ip&env.CHECK_ADDRESS=1).
   Ele só preenche o formulário; nada é criado ainda.
2. Se o repositório não aparecer, clique em **Conectar GitHub** e dê acesso só a ele.
3. No passo **Build**, confira: **GitHub (Dockerfile)**, branch `main`, diretório raiz `/relay`.
4. No passo **Ambiente**, adicione `GITHUB_TOKEN` e cole a chave. **Não marque BUILD.**
5. No passo **Recursos**, confira a porta `3000` e o endpoint público ligado.
6. Clique em **Criar Serviço** e espere ficar **Saudável**. Copie o endereço do serviço, que
   termina em `.guaracloud.com`.

## 3. Deixar uma instância só

Na aba **Recursos** do serviço:

- **Tamanho do pod:** **Automático** (é o que reserva menos do plano)
- **Escalonamento:** **Réplicas fixas**, `1`

Se mudou algo, clique em **Aplicar alterações**.

## 4. Testar o endereço de quem envia

No Terminal, com o endereço do seu serviço:

```sh
curl https://SEU-ENDERECO.guaracloud.com/
curl -H 'CF-Connecting-IP: 203.0.113.7' https://SEU-ENDERECO.guaracloud.com/
```

O primeiro deve mostrar o IP da sua internet. O segundo tenta mentir.

- **O segundo mostra o mesmo IP, ou é recusado (erro 403):** está certo.
- **O segundo mostra `203.0.113.7`**, ou **o primeiro mostra um IP que não é o seu** (por
  exemplo, começando com `10.`): na aba **Variáveis**, apague `ADDRESS_HEADER` e adicione
  `MAX_PER_PERSON` com `50`. Fica valendo só o limite total do dia.

## 5. Terminar

1. Na aba **Variáveis**, apague `CHECK_ADDRESS`, clique em **Salvar alterações** e em
   **Salvar e redeployar**.
2. Abra o endereço no navegador. Deve aparecer `Use POST.`
3. Empacote o app com o endereço:

   ```sh
   VERSAILLES_REPORT_URL="https://SEU-ENDERECO.guaracloud.com/" scripts/package-app.sh
   ```

4. No app, abra **Relatar falha…**, envie um teste e feche a issue que ele criar.

## Depois

- **Builds:** com o diretório raiz em `/relay`, só mudanças nessa pasta publicam de novo; o
  resto da `main` não gasta minutos. Para publicar só à mão, desligue **Deploy automático** na
  seção **Fonte** e use o botão **Deploy**.
- **Trocar a chave:** aba **Variáveis**, novo valor em `GITHUB_TOKEN`, **Salvar alterações**.
- **Os relatos pararam:** veja os logs do serviço. `relay: status 401` é chave vencida ou errada;
  `403` ou `404`, chave sem acesso a Issues deste repositório.
- **Domínio próprio:** o teste do passo 4 vale para o endereço `.guaracloud.com`. Se adicionar
  outro domínio, apague `ADDRESS_HEADER`: por ele o cabeçalho pode ser inventado.

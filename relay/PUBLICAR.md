# Publicar na Guara Cloud

Uma vez só, com a pasta `relay` já na `main`.

## 1. Chave do GitHub

No GitHub: **Settings** › **Developer settings** › **Fine-grained tokens** › **Generate new token**.
Nome `versailles-relatos`, **Only select repositories** › `Versailles`, só **Issues** em
**Read and write**, até 366 dias (anote: vencida, os relatos param). Ela só aparece uma vez.

## 2. Criar o serviço

Pela API, porque o painel exige conectar o GitHub. Crie uma chave com escrita em
<https://app.guaracloud.com/api-keys>. No Terminal, rode cada `read` sozinho, cole a chave (a da
Guara, depois a do GitHub) e dê Enter; nada aparece.

```sh
read -rs GUARA
```

```sh
read -rs GH
```

```sh
guara() { printf 'X-API-Key: %s\n' "$GUARA" | curl -sS -H @- -H 'Content-Type: application/json' "https://api.guaracloud.com/api/v1/$1" "${@:2}"; }
campo() { printf '%s' "$R" | plutil -extract "data.$1" raw -o - -; }
R=$(guara projects -d '{"name":"versailles-relatos","deploy_region":"br-gru"}'); P=$(campo id)
guara projects/$P
```

Repita a última linha até ver `"status":"active"`. Então:

```sh
R=$(guara projects/$P/services -d @<(printf '{"name":"relatos","build_method":"dockerfile",
  "github_repo_url":"https://github.com/graseeel/Versailles","github_branch":"main",
  "github_root_directory":"/relay","dockerfile_path":"Dockerfile","port":3000,
  "service_type":"web","is_public":true,"auto_deploy":false,
  "env_vars":{"ADDRESS_HEADER":"cf-connecting-ip","CHECK_ADDRESS":"1","GITHUB_TOKEN":"%s"}}' "$GH"))
S=$(campo id); campo subdomain
```

Sai o endereço do app, `….guaracloud.com`, que nunca muda (o curto `.guara.me` pode mudar).
Se der erro, `echo $R` mostra o motivo.

## 3. Deixar uma instância só

```sh
guara projects/$P/services/$S/sizing -X PUT -d '{"size":{"mode":"automatic"},"scaling":{"mode":"fixed","replicas":1}}'
```

## 4. Testar o endereço de quem envia

Com o serviço **Saudável** no painel:

```sh
curl https://SEU-ENDERECO.guaracloud.com/
curl -H 'CF-Connecting-IP: 203.0.113.7' https://SEU-ENDERECO.guaracloud.com/
```

- Certo: o primeiro mostra o seu IP; o segundo, o mesmo IP ou erro 403.
- Se aparecer `203.0.113.7` ou um IP que não é seu (como `10.…`): na aba **Variáveis**, apague
  `ADDRESS_HEADER` e adicione `MAX_PER_PERSON` com `50`. Fica só o limite total do dia.

## 5. Terminar

Tire `CHECK_ADDRESS`. A lista substitui todas as variáveis (se mudou alguma no passo 4, mude aqui
também). Deve sair `200`:

```sh
guara projects/$P/services/$S/env -X PUT -o /dev/null -w '%{http_code}\n' -d @<(printf '{"variables":[{"key":"ADDRESS_HEADER","value":"cf-connecting-ip"},{"key":"GITHUB_TOKEN","value":"%s"}]}' "$GH")
unset GUARA GH R
```

De novo **Saudável**, o navegador mostra `Use POST.` no endereço. Empacote o app, envie um teste em
**Relatar falha…** e feche a issue criada:

```sh
VERSAILLES_REPORT_URL="https://SEU-ENDERECO.guaracloud.com/" scripts/package-app.sh
```

## Depois

- **Mudou `relay`:** botão **Deploy** (o automático fica desligado).
- **Trocar a chave:** aba **Variáveis**, novo `GITHUB_TOKEN`, **Salvar alterações**.
- **Relatos pararam:** nos logs, `relay: status 401` é chave vencida ou errada; `403`/`404`, sem
  acesso a Issues.
- **Domínio próprio:** apague `ADDRESS_HEADER`; por ele o cabeçalho pode ser inventado.

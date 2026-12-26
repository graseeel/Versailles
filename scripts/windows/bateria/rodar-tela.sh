#!/bin/bash
# Roda a bateria na area de trabalho interativa da maquina Windows, com a fila
# "tela" (um por vez). So roda la (precisa de /c/ferramentas/fila.sh).
#
# Uso (da sua arvore, via win.sh rodar):
#   bash ~/versailles-briefs/ferramentas/win.sh labrouste rodar 'bash scripts/windows/bateria/rodar-tela.sh labrouste -Only hora,abrir-bloco'
# O resto dos argumentos vai para bateria.ps1 (-Only, -WithModel, -AppExe...).
# BATERIA_WAIT: segundos ate desistir (padrao 900).
# Como a suite de tela (passo2.sh): tarefa agendada interativa (/it) rodando o
# .cmd que chama o PowerShell; o fim e sinalizado por arquivo em r\bateria.fim.
set -u
N="${1:?nome do agente (ex.: labrouste)}"; shift
D="/c/a/$N"; R="$D/r"; F=/c/ferramentas/fila.sh
[ -e "$F" ] || { echo "rodar-tela.sh so roda na maquina Windows (falta $F)"; exit 1; }
[ -d "$D/src" ] || { echo "falta $D/src: rode win.sh compilar antes"; exit 1; }
mkdir -p "$R"
rm -f "$R/bateria.fim" "$R/bateria.log"
ARGS="$*"
{
  echo "@echo off"
  echo "chcp 65001 >nul"
  echo "subst X: /d >nul 2>&1"
  echo "subst X: C:\\a\\$N"
  echo "cd /d X:\\src"
  echo "powershell.exe -ExecutionPolicy Bypass -File X:\\src\\scripts\\windows\\bateria\\bateria.ps1 $ARGS > X:\\r\\bateria.log 2>&1"
  echo "echo %ERRORLEVEL% > X:\\r\\bateria.fim"
  echo "cd /d C:\\"
  echo "subst X: /d >nul 2>&1"
} | sed 's/$/\r/' > "$R/bateria.cmd"
WAIT="${BATERIA_WAIT:-900}"
bash "$F" tela "$N" bash -c "schtasks /create /tn v-$N-bat /tr 'conhost.exe --headless cmd /c C:\\a\\$N\\r\\bateria.cmd' /sc once /st 00:00 /it /f >/dev/null 2>&1; schtasks /run /tn v-$N-bat >/dev/null 2>&1; for i in \$(seq $WAIT); do [ -e $R/bateria.fim ] && break; sleep 1; done; [ -e $R/bateria.fim ] || { echo 'a bateria parou no tempo esperado'; schtasks /end /tn v-$N-bat >/dev/null 2>&1; }; schtasks /delete /tn v-$N-bat /f >/dev/null 2>&1"
echo "bateria saiu $(cat "$R/bateria.fim" 2>/dev/null | tr -d ' \r')"
cat "$R/bateria.log" 2>/dev/null

#!/usr/bin/env bash
# Tests for the shared checks: build throwaway repos and assert exit codes.
set -uo pipefail
RAIZ="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
fallos=0
n=0

repo() { # new repo with one commit; $1 = name
  local d="$TMP/$1"
  mkdir -p "$d" && cd "$d" && git init -q -b main
  git config user.email prueba@example.com && git config user.name Prueba
  printf 'version = v1\nintegrados = sin-bom sin-secretos env-example autoria unho-yaml\n' >check.conf
  echo "# prueba" >README.md
  git add -A && git commit -q -m "chore: init"
}

espera() { # $1 = expected code, $2 = description, rest = command
  local esperado=$1 desc=$2
  shift 2
  n=$((n + 1))
  "$@" >"$TMP/salida.log" 2>&1
  local codigo=$?
  if [ "$codigo" = "$esperado" ]; then
    echo "ok $n - $desc"
  else
    echo "not ok $n - $desc (esperaba $esperado, salió $codigo)"
    sed 's/^/    /' "$TMP/salida.log" | tail -20
    fallos=$((fallos + 1))
  fi
}

check() { UNHO_CI_LOCAL="$RAIZ" UNHO_CI_BASE=none bash ./check.sh "$@"; }

# Green repo
repo verde
cp "$RAIZ/plantilla/check.sh" .
espera 0 "un repo limpio sale en verde" check --rapido

# Missing check.conf -> 2
mkdir -p "$TMP/sinconf" && cd "$TMP/sinconf" && git init -q -b main
espera 2 "sin check.conf es CI mal montado" bash "$RAIZ/bin/check"

# Unknown integrated check -> 2
repo desconocido
echo "integrados = no-existe" >check.conf
espera 2 "un check integrado que no existe es CI mal montado" bash "$RAIZ/bin/check"

# BOM
repo bom
printf '\xef\xbb\xbfhola\n' >con-bom.md && git add -A && git commit -q -m "docs: x"
espera 1 "un fichero con BOM falla" bash "$RAIZ/checks/sin-bom.sh"

# Control characters
repo control
printf 'a\x08b\n' >raro.txt && git add -A && git commit -q -m "docs: x"
espera 1 "un carácter de control falla" bash "$RAIZ/checks/sin-bom.sh"

comprueba() { # $1 = description; rest = a condition (command) that must hold
  local desc=$1
  shift
  n=$((n + 1))
  if "$@"; then echo "ok $n - $desc"; else echo "not ok $n - $desc"; fallos=$((fallos + 1)); fi
}

# Binary files are not text, whatever their extension (decided by content and by git).
repo binarios
printf 'RIFF\x24\x08\x00\x00WAVEfmt \x10\x00\x00\x00\x01\x00\x01\x00\x80\x3e\x00\x00\x1b\x0c' >voz.wav
printf '\x1f\x8b\x08\x00\x00\x00\x00\x00\x00\x03' >datos.sinextension
printf '%%PDF-1.7\n%%\xe2\xe3\xcf\xd3\n1 0 obj\x01\x02\x1b stream\n' >documento.pdf
printf 'tabla\tcon\ttabuladores\r\ny CRLF\r\n' >texto.txt
git add -A && git commit -q -m "feat: binarios"
espera 0 "un .wav, un binario sin extensión y un pdf no se miran como texto" bash "$RAIZ/checks/sin-bom.sh"

repo atributos
printf '*.dat binary\n' >.gitattributes
printf 'sin nulos pero \x01\x02 binario por .gitattributes\n' >tabla.dat
git add -A && git commit -q -m "feat: x"
espera 0 "un fichero marcado binary en .gitattributes se salta" bash "$RAIZ/checks/sin-bom.sh"

repo nulotarde
{ head -c 9000 /dev/zero | tr '\0' 'a'; printf '\x00\n'; } >largo.txt
git add -A && git commit -q -m "docs: x"
espera 1 "un nulo después de los primeros 8000 bytes de un texto falla" bash "$RAIZ/checks/sin-bom.sh"

repo linea
printf 'uno\ndos \x1b[0m\n' >colores.md && git add -A && git commit -q -m "docs: x"
espera 1 "un ESC en un texto falla" bash "$RAIZ/checks/sin-bom.sh"
comprueba "dice el carácter y la línea" grep -q 'colores.md tiene caracteres de control (el primero, 0x1B, en la línea 2)' "$TMP/salida.log"

repo subcarpeta
mkdir -p consola/src && printf '\xef\xbb\xbfhola\n' >consola/src/a.ts && echo bien >consola/b.ts && git add -A && git commit -q -m "feat: x"
cd consola
espera 1 "desde una subcarpeta (Ops en consola/) mira sus ficheros" bash "$RAIZ/checks/sin-bom.sh"
comprueba "nombra el fichero con BOM de la subcarpeta" grep -q 'src/a.ts empieza con BOM' "$TMP/salida.log"
cd ..

repo muchos
mkdir -p src && for i in $(seq 1 400); do echo "export const n$i = $i;" >"src/f$i.ts"; done
git add -A && git commit -q -m "feat: x"
inicio=$(date +%s)
espera 0 "400 ficheros limpios pasan" bash "$RAIZ/checks/sin-bom.sh"
comprueba "400 ficheros en menos de 5 s (antes, 40-90 s en Windows)" test $(($(date +%s) - inicio)) -lt 5

mkdir -p "$TMP/nogit" && cd "$TMP/nogit"
espera 2 "sin-bom fuera de un repo de git es CI mal montado" bash "$RAIZ/checks/sin-bom.sh"

# Secrets
repo env
echo "CLAVE=1" >.env && git add -f .env && git commit -q -m "chore: x"
espera 1 "un .env en git falla" bash "$RAIZ/checks/sin-secretos.sh"

repo token
printf 'const t = "%s";\n' "ghp_$(printf 'a%.0s' $(seq 36))" >a.ts && git add -A && git commit -q -m "feat: x"
espera 1 "un token de GitHub en el código falla" bash "$RAIZ/checks/sin-secretos.sh"

repo tokenignorado
printf 'const t = "%s"; // unho-ci: ignorar\n' "ghp_$(printf 'a%.0s' $(seq 36))" >a.ts && git add -A && git commit -q -m "feat: x"
espera 0 "un token falso marcado con «unho-ci: ignorar» pasa" bash "$RAIZ/checks/sin-secretos.sh"

repo referencia
mkdir -p documentacion-sistema && echo x >documentacion-sistema/a.md && git add -A && git commit -q -m "docs: x"
espera 1 "el material de la referencia en el repo falla" bash "$RAIZ/checks/sin-secretos.sh"

# .env.example
repo envejemplo
printf '# comentario\nCLAVE=\nOTRA=\n' >.env.example && git add -A && git commit -q -m "chore: x"
espera 0 ".env.example sin valores pasa" bash "$RAIZ/checks/env-example.sh"
printf 'CLAVE=secreto\n' >.env.example && git add -A && git commit -q -m "chore: x"
espera 1 ".env.example con un valor falla" bash "$RAIZ/checks/env-example.sh"

# Authorship
repo autoria
git commit -q --allow-empty -m "feat: x" -m "Co-Authored-By: Claude Opus <noreply@anthropic.com>"
espera 1 "un commit que nombra a Claude falla" env UNHO_CI_BASE=HEAD~1 bash "$RAIZ/checks/autoria.sh"
git commit -q --allow-empty -m "feat: y"
espera 0 "un commit normal pasa" env UNHO_CI_BASE=HEAD~1 bash "$RAIZ/checks/autoria.sh"

# unho.yaml
repo yaml
printf 'version: 1\napp: personal\nnombre: Personal\nambito: empresas\ntipo: app\nmigracion: 3\n' >unho.yaml
espera 0 "un unho.yaml correcto pasa" bash "$RAIZ/checks/unho-yaml.sh"
printf 'version: 1\napp: Personal\nnombre: Personal\nambito: personal\ntipo: app\n' >unho.yaml
espera 1 "un unho.yaml con ámbito viejo y slug en mayúsculas falla" bash "$RAIZ/checks/unho-yaml.sh"

# Fast vs full and command checks
repo modos
printf 'version = v1\nintegrados = sin-bom\nrapido.uno = true\ncompleto.dos = exit 1\n' >check.conf
espera 0 "--rapido no corre los checks completos" bash "$RAIZ/bin/check" --rapido
espera 1 "el completo sí los corre y falla" bash "$RAIZ/bin/check"
printf 'version = v1\nrapido.lento = sleep 2\nrapido.otro = sleep 2\n' >check.conf
inicio=$(date +%s)
espera 0 "dos checks de 2 s" bash "$RAIZ/bin/check" --rapido
n=$((n + 1))
if [ $(($(date +%s) - inicio)) -lt 4 ]; then echo "ok $n - los checks corren en paralelo"; else echo "not ok $n - los checks no corren en paralelo"; fallos=$((fallos + 1)); fi

# The stub needs a version
repo sinversion
cp "$RAIZ/plantilla/check.sh" . && echo "integrados = sin-bom" >check.conf
espera 2 "el stub sin version es CI mal montado" bash ./check.sh

# Keeping @unho/* up to date (bin/actualizar-unho.mjs)
repo actualizar
mkdir -p web backend
printf '{
  "name": "x",
  "workspaces": ["backend", "web"]
}
' >package.json
printf '{
  "dependencies": {
    "@unho/core": "1.1.0",
    "hono": "4.0.0"
  }
}
' >backend/package.json
printf '{
  "dependencies": {
    "@unho/ui": "1.0.0",
    "react": "19.0.0"
  }
}
' >web/package.json
VERS='{"@unho/ui":["1.0.0","1.0.1","1.1.0","1.2.0-beta.1","2.0.0"],"@unho/core":["1.0.0","1.1.0"]}'
actualizar() { UNHO_VERSIONES="$VERS" node "$RAIZ/bin/actualizar-unho.mjs" "$@"; }
espera 0 "el plan sin --escribir no toca nada" actualizar
n=$((n + 1))
if grep -q '"@unho/ui": "1.0.0"' web/package.json; then echo "ok $n - sin --escribir los ficheros siguen igual"; else echo "not ok $n - sin --escribir ha cambiado web/package.json"; fallos=$((fallos + 1)); fi
salida="$(actualizar --escribir)"
n=$((n + 1))
if grep -q '"@unho/ui": "1.1.0"' web/package.json && grep -q '"react": "19.0.0"' web/package.json && grep -q '"@unho/core": "1.1.0"' backend/package.json; then
  echo "ok $n - sube @unho/ui a la última 1.x estable (ni beta ni 2.0) y no toca lo demás"
else
  echo "not ok $n - versiones mal escritas"; cat web/package.json backend/package.json; fallos=$((fallos + 1))
fi
n=$((n + 1))
if echo "$salida" | grep -q '@unho/ui 2.0.0 es una versión mayor'; then echo "ok $n - avisa de la 2.0 sin aplicarla"; else echo "not ok $n - no avisa de la versión mayor"; fallos=$((fallos + 1)); fi
out="$TMP/github_output"
: >"$out"
GITHUB_OUTPUT="$out" UNHO_VERSIONES="$VERS" node "$RAIZ/bin/actualizar-unho.mjs" >/dev/null
n=$((n + 1))
if grep -q '^cambios=false$' "$out"; then echo "ok $n - ya al día: cambios=false"; else echo "not ok $n - esperaba cambios=false"; cat "$out"; fallos=$((fallos + 1)); fi
printf '{
  "dependencies": {
    "@unho/ui": "^1.0.0"
  }
}
' >web/package.json
: >"$out"
GITHUB_OUTPUT="$out" UNHO_VERSIONES="$VERS" node "$RAIZ/bin/actualizar-unho.mjs" --escribir >/dev/null
n=$((n + 1))
if grep -q '^mensaje=chore(deps): update @unho/ui to 1.1.0$' "$out" && grep -q '"@unho/ui": "1.1.0"' web/package.json; then echo "ok $n - un rango ^ también se sube y el mensaje del commit sale bien"; else echo "not ok $n - rango ^ o mensaje mal"; cat "$out" web/package.json; fallos=$((fallos + 1)); fi

# Checks with a database (--base) and the throwaway Postgres (bin/postgres-ci), with a fake docker
# that writes down every call: the real one is tried in this repo's own CI (.github/workflows/ci.yml).
FALSO="$TMP/docker-falso"
mkdir -p "$FALSO/estado"
cat >"$FALSO/docker" <<'FIN'
#!/usr/bin/env bash
# Fake docker for the tests. Containers are files in $FALSO/estado holding their unho.ci label.
echo "$*" >>"$FALSO/llamadas.log"
ultimo="${!#}"
case "$1" in
  run)
    [ -n "${FALSO_RUN_FALLA:-}" ] && exit 1
    nombre="$(echo "$*" | sed -n 's/.*--name \([^ ]*\).*/\1/p')"
    echo postgres >"$FALSO/estado/$nombre"
    env | grep -q '^POSTGRES_PASSWORD=.' && echo "con clave" >>"$FALSO/llamadas.log"
    echo 0123456789ab ;;
  inspect)
    [ -f "$FALSO/estado/$ultimo" ] || exit 1
    [ "$2" = "-f" ] && cat "$FALSO/estado/$ultimo"
    exit 0 ;;
  exec) [ -z "${FALSO_NUNCA_LISTO:-}" ] ;;
  port) echo "127.0.0.1:49999" ;;
  logs) echo "FATAL: algo" ;;
  rm) rm -f "$FALSO/estado/$ultimo" ;;
esac
FIN
chmod +x "$FALSO/docker"
export FALSO RAIZ
conbase() { UNHO_CI_DOCKER="$FALSO/docker" UNHO_CI_POSTGRES=docker UNHO_CI_PG_ESPERA=2 bash "$RAIZ/bin/check" --base; }

repo base
printf 'version = v1\nintegrados = sin-bom\nrapido.uno = true\nbase.pg = test "$PRUEBAS_PG_URL" = "$ESPERADA"\n' >check.conf
espera 0 "--rapido no corre los base.*" bash "$RAIZ/bin/check" --rapido
espera 0 "el completo tampoco" bash "$RAIZ/bin/check"
espera 0 "--base corre solo los base.* con la PRUEBAS_PG_URL que haya" env PRUEBAS_PG_URL=postgres://x ESPERADA=postgres://x bash "$RAIZ/bin/check" --base
comprueba "--base no corre los integrados ni los rápidos" grep -q 'Checks (base): pg$' "$TMP/salida.log"
espera 2 "--base sin ningún Postgres es CI mal montado" env -u PRUEBAS_PG_URL HOME="$TMP/casa-vacia" bash "$RAIZ/bin/check" --base
espera 2 "UNHO_CI_POSTGRES con otro valor es CI mal montado" env UNHO_CI_POSTGRES=podman bash "$RAIZ/bin/check" --base
printf 'version = v1\nrapido.uno = true\n' >check.conf
espera 2 "--base sin líneas base.* es CI mal montado" env PRUEBAS_PG_URL=postgres://x bash "$RAIZ/bin/check" --base

# With UNHO_CI_POSTGRES=docker: start, pass the URL, remove at the end, also when the checks fail.
printf 'version = v1\nbase.pg = echo "$PRUEBAS_PG_URL" | grep -Eq "^postgres://postgres:[0-9a-f]{32}@127\\.0\\.0\\.1:49999/postgres$"\n' >check.conf
: >"$FALSO/llamadas.log"
espera 0 "con docker, los base.* reciben la URL del Postgres de usar y tirar" env UNHO_CI_PG_NOMBRE=unho-ci-pg-123-1 bash -c "$(declare -f conbase); conbase"
comprueba "lo arranca con nombre, etiqueta, puerto libre en 127.0.0.1, tmpfs y sin volumen" grep -q '^run -d --rm --name unho-ci-pg-123-1 --label unho.ci=postgres -e POSTGRES_PASSWORD -p 127.0.0.1::5432 --tmpfs /var/lib/postgresql/data --entrypoint timeout postgres:17 -s INT -k 60 7200 docker-entrypoint.sh postgres' "$FALSO/llamadas.log"
comprueba "la clave va por el entorno, no en la orden" grep -q '^con clave$' "$FALSO/llamadas.log"
comprueba "no crea redes ni volúmenes ni toca otros contenedores" bash -c '! grep -Eq "network|volume|-v /|--mount|restart|daemon|unho-ci-pg-[^1]" "$FALSO/llamadas.log"'
comprueba "lo borra al acabar" grep -q '^rm -f -v unho-ci-pg-123-1$' "$FALSO/llamadas.log"
comprueba "no queda ningún contenedor" test -z "$(ls "$FALSO/estado")"

printf 'version = v1\nbase.pg = exit 1\n' >check.conf
: >"$FALSO/llamadas.log"
espera 1 "si las pruebas con base fallan, sale en rojo" bash -c "$(declare -f conbase); conbase"
comprueba "y lo borra igual (nombre propio si el CI no da uno)" grep -Eq '^rm -f -v unho-ci-pg-local-[0-9]+-[0-9]+$' "$FALSO/llamadas.log"
comprueba "no queda ningún contenedor tras fallar" test -z "$(ls "$FALSO/estado")"

printf 'version = v1\nbase.pg = sleep 8\n' >check.conf
: >"$FALSO/llamadas.log"
UNHO_CI_DOCKER="$FALSO/docker" UNHO_CI_POSTGRES=docker bash "$RAIZ/bin/check" --base >"$TMP/salida.log" 2>&1 &
pid=$!
for _ in $(seq 1 50); do [ -n "$(ls "$FALSO/estado")" ] && break; sleep 0.2; done
sleep 1
kill -TERM "$pid"
wait "$pid"
codigo=$?
comprueba "cancelado a medias (TERM) sale con 143" test "$codigo" = 143
comprueba "y aun así lo borra" test -z "$(ls "$FALSO/estado")"

: >"$FALSO/llamadas.log"
espera 2 "si docker no arranca el contenedor, CI mal montado" env FALSO_RUN_FALLA=1 bash -c "$(declare -f conbase); conbase"
espera 1 "postgres-ci: si Postgres no contesta, falla" env UNHO_CI_DOCKER="$FALSO/docker" UNHO_CI_PG_ESPERA=2 FALSO_NUNCA_LISTO=1 UNHO_CI_PG_NOMBRE=unho-ci-pg-lento bash "$RAIZ/bin/postgres-ci" arrancar
comprueba "enseña lo último que dijo y lo borra" bash -c 'grep -q "FATAL: algo" "$0" && [ ! -e "$FALSO/estado/unho-ci-pg-lento" ]' "$TMP/salida.log"
espera 2 "postgres-ci no acepta un nombre que no empiece por unho-ci-pg-" env UNHO_CI_DOCKER="$FALSO/docker" UNHO_CI_PG_NOMBRE=ecosistema-pg-dev bash "$RAIZ/bin/postgres-ci" parar
echo otra-cosa >"$FALSO/estado/unho-ci-pg-ajeno"
: >"$FALSO/llamadas.log"
espera 2 "postgres-ci parar no borra un contenedor sin la etiqueta unho.ci=postgres" env UNHO_CI_DOCKER="$FALSO/docker" UNHO_CI_PG_NOMBRE=unho-ci-pg-ajeno bash "$RAIZ/bin/postgres-ci" parar
comprueba "y no llama a rm" bash -c '! grep -q "^rm" "$FALSO/llamadas.log" && [ -e "$FALSO/estado/unho-ci-pg-ajeno" ]'
espera 2 "postgres-ci arrancar no pisa un contenedor que ya existe" env UNHO_CI_DOCKER="$FALSO/docker" UNHO_CI_PG_NOMBRE=unho-ci-pg-ajeno bash "$RAIZ/bin/postgres-ci" arrancar
espera 0 "postgres-ci parar de uno que ya no está no falla" env UNHO_CI_DOCKER="$FALSO/docker" UNHO_CI_PG_NOMBRE=unho-ci-pg-nada bash "$RAIZ/bin/postgres-ci" parar
espera 2 "postgres-ci sin docker es CI mal montado" env UNHO_CI_DOCKER="$TMP/no-hay-docker" UNHO_CI_PG_NOMBRE=unho-ci-pg-x bash "$RAIZ/bin/postgres-ci" arrancar

# Starting the repo's CI on the commit «Actualizar @unho» pushed (bin/lanzar-ci), with a fake curl
# that writes down its arguments and its stdin (the token) and answers FALSO_CURL_CODIGO.
cat >"$FALSO/curl" <<'FIN'
#!/usr/bin/env bash
# Fake curl for the tests: one argument per line in curl.log, stdin in curl-stdin.log.
printf '%s\n' "$@" >"$FALSO/curl.log"
cat >"$FALSO/curl-stdin.log"
salida=""
while [ $# -gt 0 ]; do [ "$1" = "-o" ] && salida="$2"; shift; done
[ -n "$salida" ] && printf '%s' "${FALSO_CURL_CUERPO:-}" >"$salida"
printf '%s' "${FALSO_CURL_CODIGO:-204}"
exit "${FALSO_CURL_SALIDA:-0}"
FIN
chmod +x "$FALSO/curl"
git init -q --bare "$TMP/origen-app.git"
repo app
echo "app: prueba" >unho.yaml && echo "FROM scratch" >Dockerfile
git add -A && git commit -q -m "feat: app"
git remote add origin "$TMP/origen-app.git" && git push -q origin HEAD:develop
SHA_APP="$(git rev-parse HEAD)"
RESUMEN="$TMP/resumen.md"
lanzar() { # extra env as arguments: VAR=value ...
  : >"$RESUMEN"
  rm -f "$FALSO/curl.log" "$FALSO/curl-stdin.log"
  env UNHO_CI_CURL="$FALSO/curl" GITHUB_STEP_SUMMARY="$RESUMEN" GITHUB_REPOSITORY=unho-hq/prueba \
    GH_TOKEN=token-de-prueba RAMA=develop COMMIT="$SHA_APP" "$@" bash "$RAIZ/bin/lanzar-ci"
}

espera 0 "lanzar-ci: en la cabeza de la rama, lanza el CI" lanzar
comprueba "lanza ci.yml en esa rama por workflow_dispatch" bash -c 'grep -qx "https://api.github.com/repos/unho-hq/prueba/actions/workflows/ci.yml/dispatches" "$0" && grep -qx "{\"ref\":\"develop\"}" "$0" && grep -qx POST "$0"' "$FALSO/curl.log"
comprueba "el token va por la entrada, nunca en la orden" bash -c 'grep -q "Authorization: Bearer token-de-prueba" "$0" && ! grep -q token-de-prueba "$1"' "$FALSO/curl-stdin.log" "$FALSO/curl.log"
comprueba "el resumen dice que el CI está lanzado" grep -q "CI lanzado en el commit subido" "$RESUMEN"
espera 0 "lanzar-ci: otro workflow de CI con with: ci" lanzar FLUJO=consola.yml
comprueba "lanza el que se le dice" grep -qx "https://api.github.com/repos/unho-hq/prueba/actions/workflows/consola.yml/dispatches" "$FALSO/curl.log"
espera 0 "lanzar-ci: sin permiso (403) no falla el trabajo" lanzar FALSO_CURL_CODIGO=403 'FALSO_CURL_CUERPO={"message":"Resource not accessible by integration"}'
comprueba "y avisa de que falta actions: write" bash -c 'grep -q "actions: write" "$0" && grep -q "no tiene CI" "$0" && grep -q "::warning" "$1"' "$RESUMEN" "$TMP/salida.log"
espera 0 "lanzar-ci: ci.yml sin workflow_dispatch (422) no falla el trabajo" lanzar FALSO_CURL_CODIGO=422 'FALSO_CURL_CUERPO={"message":"Workflow does not have workflow_dispatch trigger"}'
comprueba "y avisa de que falta workflow_dispatch en ci.yml" grep -q '`workflow_dispatch:` dentro de `on:` en `.github/workflows/ci.yml`' "$RESUMEN"
espera 0 "lanzar-ci: sin ci.yml (404) no falla el trabajo" lanzar FALSO_CURL_CODIGO=404
comprueba "y dice que no existe" grep -q 'No existe `.github/workflows/ci.yml`' "$RESUMEN"
espera 0 "lanzar-ci: sin red no falla el trabajo" lanzar FALSO_CURL_CODIGO=000 FALSO_CURL_SALIDA=7
comprueba "y lo dice" grep -q "GitHub no ha aceptado lanzar el CI (código 000" "$RESUMEN"
git commit -q --allow-empty -m "chore: otro" && git push -q origin HEAD:develop
espera 0 "lanzar-ci: si la rama ya va por otro commit, no lanza nada" lanzar
comprueba "ni llama a GitHub, y lo dice" bash -c '[ ! -e "$0" ] && grep -q "ya va por" "$1"' "$FALSO/curl.log" "$RESUMEN"
SHA_APP="$(git rev-parse HEAD)"
espera 0 "lanzar-ci: un nombre de workflow raro no llama a GitHub" lanzar FLUJO=../ci.yml
comprueba "y avisa" bash -c '[ ! -e "$0" ] && grep -q "no es válido" "$1"' "$FALSO/curl.log" "$RESUMEN"
espera 0 "lanzar-ci: sin poder leer la rama no llama a GitHub" lanzar RAMA=no-existe
comprueba "y avisa" bash -c '[ ! -e "$0" ] && grep -q "No se ha podido leer" "$1"' "$FALSO/curl.log" "$RESUMEN"
rm unho.yaml
espera 0 "lanzar-ci: en una librería (sin unho.yaml) no hace nada" lanzar
comprueba "ni llama a GitHub" test ! -e "$FALSO/curl.log"

# Pushing the update to its branch, rebasing when the branch moved while the job waited
# (bin/subir-con-reintento), against a local bare repo. «bot» is the job's checkout; «otro» is
# someone pushing meanwhile.
clon() { # $1 = name: a fresh clone of $ORIGEN on develop, as the job's checkout leaves it
  rm -rf "${TMP:?}/$1"
  git clone -q -b develop "$ORIGEN" "$TMP/$1" && cd "$TMP/$1" || return 1
  git config user.email prueba@example.com && git config user.name Prueba
}
deps() { # $1 = @unho/ui version written in package.json (the update's change)
  printf '{\n  "name": "app",\n  "dependencies": {\n    "@unho/ui": "%s",\n    "react": "19.0.0"\n  }\n}\n' "$1" >package.json
}
nuevo_origen() { # $1 = name: bare origin with develop holding package.json and README.md
  ORIGEN="$TMP/$1.git"
  git init -q --bare -b develop "$ORIGEN"
  repo "$1-semilla"
  deps 1.0.0 && echo "# app" >README.md
  git add -A && git commit -q -m "feat: app"
  git push -q "$ORIGEN" HEAD:develop
}
cabeza() { git --git-dir="$ORIGEN" rev-parse develop; }
SALIDA_GH="$TMP/github_output_subir"
subir() { # in the job's checkout, with the update already written
  : >"$RESUMEN"
  : >"$SALIDA_GH"
  env RAMA=develop MENSAJE="chore(deps): update @unho/ui to 1.1.0" UNHO_CI_ESPERA=0 \
    GITHUB_OUTPUT="$SALIDA_GH" GITHUB_STEP_SUMMARY="$RESUMEN" "$@" bash "$RAIZ/bin/subir-con-reintento"
}

nuevo_origen subir-ff
git push -q "$ORIGEN" HEAD:refs/heads/unho/actualizar
clon bot && deps 1.1.0
espera 0 "subir: la rama no se ha movido, sube a la primera" subir
comprueba "la rama apunta al commit subido y lo dice en commit=" bash -c 'grep -qx "subido=true" "$0" && grep -qx "commit=$1" "$0" && [ "$(git rev-parse HEAD)" = "$1" ]' "$SALIDA_GH" "$(cabeza)"
comprueba "con el mensaje del cambio y @unho/ui 1.1.0" bash -c '[ "$(git --git-dir="$0" log -1 --format=%s develop)" = "chore(deps): update @unho/ui to 1.1.0" ] && git --git-dir="$0" show develop:package.json | grep -q "\"@unho/ui\": \"1.1.0\""' "$ORIGEN"
comprueba "borra la rama unho/actualizar que quedara de antes" bash -c '! git --git-dir="$0" rev-parse -q --verify refs/heads/unho/actualizar >/dev/null' "$ORIGEN"
comprueba "el resumen dice ✓ sin hablar de rebase" bash -c 'grep -q "^### ✓ chore(deps): update @unho/ui to 1.1.0$" "$0" && ! grep -q rebase "$0"' "$RESUMEN"

nuevo_origen subir-avanza
clon bot && deps 1.1.0
clon otro && echo "otra cosa" >>README.md && git commit -q -am "docs: otra cosa" && git push -q origin develop
OTRO="$(git rev-parse HEAD)"
cd "$TMP/bot" || exit 1
espera 0 "subir: la rama avanzó sin tocar lo mismo, rebasa y sube" subir
comprueba "el commit subido va encima del de la otra persona" bash -c '[ "$(git --git-dir="$0" rev-parse develop^)" = "$1" ]' "$ORIGEN" "$OTRO"
comprueba "lleva los dos cambios" bash -c 'git --git-dir="$0" show develop:package.json | grep -q "\"@unho/ui\": \"1.1.0\"" && git --git-dir="$0" show develop:README.md | grep -q "otra cosa"' "$ORIGEN"
comprueba "commit= es el commit rebasado que hay en la rama, y la carpeta está en él (para la imagen)" bash -c 'grep -qx "commit=$1" "$0" && [ "$(git rev-parse HEAD)" = "$1" ] && git diff --quiet HEAD && grep -q "otra cosa" README.md' "$SALIDA_GH" "$(cabeza)"
comprueba "el resumen dice que se rebasó y que el CI del repo vuelve a correr" bash -c 'grep -q "(rebase)" "$0" && grep -q "el CI del repo vuelve a correr sobre este commit" "$0"' "$RESUMEN"

nuevo_origen subir-choque
clon bot && deps 1.1.0
clon otro && deps 1.0.1 && git commit -q -am "chore(deps): update @unho/ui to 1.0.1" && git push -q origin develop
OTRO="$(git rev-parse HEAD)"
cd "$TMP/bot" || exit 1
espera 0 "subir: la rama avanzó tocando las mismas líneas, no sube y no falla" subir
comprueba "la rama sigue en el commit de la otra persona" test "$(cabeza)" = "$OTRO"
comprueba "no deja la rama unho/actualizar" bash -c '! git --git-dir="$0" rev-parse -q --verify refs/heads/unho/actualizar >/dev/null' "$ORIGEN"
comprueba "subido=false, sin commit=" bash -c 'grep -qx "subido=false" "$0" && ! grep -q "^commit=" "$0"' "$SALIDA_GH"
comprueba "el resumen lo dice claro" grep -q "La rama ya cambió y no se pudo rebasar; la próxima vuelta lo intentará de nuevo." "$RESUMEN"
comprueba "no deja un rebase a medias" bash -c '! git rev-parse -q --verify REBASE_HEAD >/dev/null && [ ! -d .git/rebase-merge ] && [ ! -d .git/rebase-apply ]'

nuevo_origen subir-igual
clon bot && deps 1.1.0
clon otro && deps 1.1.0 && git commit -q -am "chore(deps): update @unho/ui to 1.1.0 (a mano)" && git push -q origin develop
OTRO="$(git rev-parse HEAD)"
cd "$TMP/bot" || exit 1
espera 0 "subir: tras el rebase no queda nada (ya estaba al día), acaba sin subir" subir
comprueba "la rama no cambia" test "$(cabeza)" = "$OTRO"
comprueba "subido=false y lo dice" bash -c 'grep -qx "subido=false" "$0" && grep -q "ya tiene este cambio" "$1"' "$SALIDA_GH" "$RESUMEN"

nuevo_origen subir-roto
clon bot && deps 1.1.0
git remote set-url --push origin "$TMP/no-existe.git"
espera 1 "subir: si el push no entra nunca, falla tras 3 intentos" subir
comprueba "lo intenta 3 veces y lo dice en el resumen" bash -c '[ "$(grep -c "intento [12] de 3" "$0")" = 2 ] && grep -q "no ha entrado tras 3 intentos" "$1" && grep -qx "subido=false" "$2"' "$TMP/salida.log" "$RESUMEN" "$SALIDA_GH"

# The workflow uses it: the image and the CI start only after a real push, and the unho/actualizar
# branch is left only when the full CI itself failed.
FLUJO_YML="$RAIZ/.github/workflows/actualizar-unho.yml"
comprueba "el workflow sube con bin/subir-con-reintento" grep -q 'bin/subir-con-reintento"$' "$FLUJO_YML"
comprueba "CI e imagen solo si subido == true" test "$(grep -c "if: steps.subir.outputs.subido == 'true'" "$FLUJO_YML")" = 2
comprueba "la rama unho/actualizar solo si falla el CI completo" grep -q "if: failure() && steps.check.outcome == 'failure'$" "$FLUJO_YML"

# The app's image (bin/subir-imagen): one tag per commit and branch, never overwritten, so main's
# build of a commit never hides develop's image of it. A fake docker builds and pushes into a fake
# registry (one file per tag holding its digest) that a fake curl answers like the registry's API.
mkdir -p "$FALSO/locales" "$FALSO/registro"
cat >"$FALSO/docker-imagen" <<'FIN'
#!/usr/bin/env bash
# Fake docker for the image tests: local images are files in $FALSO/locales holding their id.
echo "$*" >>"$FALSO/imagen-llamadas.log"
cod() { printf '%s' "$1" | tr '/:' '__'; }
case "$1" in
  build)
    [ -n "${FALSO_BUILD_FALLA:-}" ] && exit 1
    ref="" previo=""
    for a in "$@"; do [ "$previo" = "-t" ] && ref="$a"; previo="$a"; done
    n=$(($(cat "$FALSO/contador" 2>/dev/null || echo 0) + 1))
    echo "$n" >"$FALSO/contador"
    printf '%064x' "$n" >"$FALSO/locales/$(cod "$ref")" ;;
  tag) cp "$FALSO/locales/$(cod "$2")" "$FALSO/locales/$(cod "$3")" ;;
  push)
    [ -n "${FALSO_PUSH_FALLA:-}" ] && exit 1
    ref="${!#}" && resto="${ref#*/}"
    mkdir -p "$FALSO/registro/${resto%%:*}"
    echo "sha256:$(cat "$FALSO/locales/$(cod "$ref")")" >"$FALSO/registro/${resto%%:*}/${resto#*:}" ;;
esac
FIN
cat >"$FALSO/curl-registro" <<'FIN'
#!/usr/bin/env bash
# Fake curl for the registry: HEAD /v2/<app>/manifests/<tag> → 200 with its digest, or 404.
echo "$*" >>"$FALSO/registro-curl.log"
cabeceras="" previo=""
for a in "$@"; do [ "$previo" = "-D" ] && cabeceras="$a"; previo="$a"; done
[ -n "${FALSO_REGISTRO_CAIDO:-}" ] && { printf 000; exit 7; }
ruta="${!#}" && ruta="${ruta#*/v2/}"
fichero="$FALSO/registro/${ruta%%/manifests/*}/${ruta##*/manifests/}"
if [ -f "$fichero" ]; then
  printf 'HTTP/1.1 200 OK\r\nContent-Type: application/vnd.docker.distribution.manifest.v2+json\r\nDocker-Content-Digest: %s\r\n\r\n' "$(cat "$fichero")" >"$cabeceras"
  printf 200
else
  printf 'HTTP/1.1 404 Not Found\r\n\r\n' >"$cabeceras"
  printf 404
fi
FIN
chmod +x "$FALSO/docker-imagen" "$FALSO/curl-registro"

repo imagen
echo "app: prueba" >unho.yaml && echo "FROM scratch" >Dockerfile
git add -A && git commit -q -m "feat: app"
C="$(git rev-parse HEAD)"
SALIDA_IMG="$TMP/salida-imagen"
export C SALIDA_IMG
subir_imagen() { # $1 = branch; extra env as VAR=value arguments
  local r=$1
  shift
  : >"$RESUMEN" && : >"$SALIDA_IMG" && : >"$FALSO/imagen-llamadas.log"
  env UNHO_CI_DOCKER="$FALSO/docker-imagen" UNHO_CI_CURL="$FALSO/curl-registro" GITHUB_OUTPUT="$SALIDA_IMG" \
    GITHUB_STEP_SUMMARY="$RESUMEN" COMMIT="$C" RAMA="$r" "$@" bash "$RAIZ/bin/subir-imagen"
}
en_registro() { cat "$FALSO/registro/prueba/$1" 2>/dev/null; } # $1 = tag → its digest

espera 0 "imagen: develop construye y sube <commit>-develop y <commit>" subir_imagen develop
DEV="$(en_registro "$C-develop")"
comprueba "las dos etiquetas son la misma imagen" bash -c '[ -n "$0" ] && [ "$0" = "$1" ]' "$DEV" "$(en_registro "$C")"
comprueba "con las etiquetas unho.app, unho.commit y unho.rama" grep -q "^build --network host --label unho.app=prueba --label unho.commit=$C --label unho.rama=develop -t 127.0.0.1:5000/prueba:$C-develop .$" "$FALSO/imagen-llamadas.log"
comprueba "sube primero <commit> y al final la de la rama" bash -c 'grep "^push" "$0" | tr "\n" " " | grep -qx "push -q 127.0.0.1:5000/prueba:$C push -q 127.0.0.1:5000/prueba:$C-develop "' "$FALSO/imagen-llamadas.log"
comprueba "la salida imagen= es la de la rama, por digest" bash -c 'grep -qx "imagen=127.0.0.1:5000/prueba@$1" "$0" && grep -qx "etiqueta=127.0.0.1:5000/prueba:$C-develop" "$0"' "$SALIDA_IMG" "$DEV"
comprueba "el resumen dice la imagen y sus etiquetas" bash -c 'grep -q "### Imagen: \`127.0.0.1:5000/prueba@$1\`" "$0" && grep -q "prueba:$C-develop\` y \`prueba:$C\`" "$0"' "$RESUMEN" "$DEV"

# Ops moves main to develop's commit: main's build of the same commit.
espera 0 "imagen: main del mismo commit construye <commit>-main" subir_imagen main
MAIN="$(en_registro "$C-main")"
comprueba "main no pisa la imagen de develop de ese commit" test "$(en_registro "$C-develop")" = "$DEV"
comprueba "main es otra imagen, con unho.rama=main" bash -c '[ -n "$0" ] && [ "$0" != "$1" ] && grep -q "label unho.rama=main -t 127.0.0.1:5000/prueba:$C-main" "$2"' "$MAIN" "$DEV" "$FALSO/imagen-llamadas.log"
comprueba "<commit> pasa a la de main (Ops la busca ahí para producción)" test "$(en_registro "$C")" = "$MAIN"

espera 0 "imagen: volver a lanzar la de develop no construye nada" subir_imagen develop
comprueba "ni sube ni cambia ninguna etiqueta" bash -c '! grep -Eq "^(build|tag|push)" "$0" && [ "$(cat "$1/$C-develop")" = "$2" ] && [ "$(cat "$1/$C")" = "$3" ]' "$FALSO/imagen-llamadas.log" "$FALSO/registro/prueba" "$DEV" "$MAIN"
comprueba "y da la imagen de develop que ya estaba" bash -c 'grep -qx "imagen=127.0.0.1:5000/prueba@$1" "$0" && grep -q "Ya estaba en el registro" "$2"' "$SALIDA_IMG" "$DEV" "$RESUMEN"
espera 0 "imagen: volver a lanzar la de main tampoco" subir_imagen main
comprueba "ni la construye ni la sube" bash -c '! grep -Eq "^(build|tag|push)" "$0" && [ "$(cat "$1/$C-main")" = "$2" ]' "$FALSO/imagen-llamadas.log" "$FALSO/registro/prueba" "$MAIN"

# A pull request first, then the same commit lands on develop (fast-forward).
git commit -q --allow-empty -m "feat: otra" && C="$(git rev-parse HEAD)"
espera 0 "imagen: un PR sube <commit>-<rama> con «/» cambiada por «-»" subir_imagen feat/algo
PR="$(en_registro "$C-feat-algo")"
comprueba "con la rama tal cual en unho.rama, y <commit> porque el commit no tenía imagen" bash -c '[ -n "$0" ] && grep -q "label unho.rama=feat/algo -t 127.0.0.1:5000/prueba:$C-feat-algo " "$1" && [ "$(cat "$2/$C")" = "$0" ]' "$PR" "$FALSO/imagen-llamadas.log" "$FALSO/registro/prueba"
espera 0 "imagen: develop del mismo commit que un PR" subir_imagen develop
comprueba "develop se lleva <commit> (Ops pone develop en desarrollo) y el PR sigue" bash -c '[ "$(cat "$0/$C")" = "$(cat "$0/$C-develop")" ] && [ "$(cat "$0/$C-feat-algo")" = "$1" ]' "$FALSO/registro/prueba" "$PR"
DEV="$(en_registro "$C-develop")"
espera 0 "imagen: el PR de develop a main (rama develop) no rehace la de develop" subir_imagen develop
comprueba "ni la toca" bash -c '! grep -q "^build" "$0" && [ "$(cat "$1/$C-develop")" = "$2" ]' "$FALSO/imagen-llamadas.log" "$FALSO/registro/prueba" "$DEV"
espera 0 "imagen: otro PR sobre un commit que ya tiene imagen" subir_imagen arreglo
comprueba "sube solo su etiqueta y deja <commit> como estaba" bash -c 'grep "^push" "$0" | grep -qx "push -q 127.0.0.1:5000/prueba:$C-arreglo" && [ "$(cat "$1/$C")" = "$2" ]' "$FALSO/imagen-llamadas.log" "$FALSO/registro/prueba" "$DEV"

# main before develop (a commit that reaches develop from main): develop never takes <commit> from main.
git commit -q --allow-empty -m "fix: en main" && C="$(git rev-parse HEAD)"
espera 0 "imagen: main primero" subir_imagen main
MAIN="$(en_registro "$C-main")"
espera 0 "imagen: y luego develop del mismo commit" subir_imagen develop
comprueba "develop tiene su etiqueta y <commit> sigue siendo la de main" bash -c '[ -n "$(cat "$0/$C-develop")" ] && [ "$(cat "$0/$C-develop")" != "$1" ] && [ "$(cat "$0/$C")" = "$1" ] && grep -q "es la imagen de main de ese commit" "$2"' "$FALSO/registro/prueba" "$MAIN" "$RESUMEN"

# Branch names a tag cannot hold, and very long ones: the tag stays valid (≤ 128, [A-Za-z0-9_.-]).
espera 0 "imagen: una rama con caracteres raros" subir_imagen "Feat/ñu raro+x"
comprueba "su etiqueta solo lleva caracteres válidos" bash -c 'grep -q "^etiqueta=127.0.0.1:5000/prueba:$C-Feat-[-]*u-raro-x$" "$0"' "$SALIDA_IMG"
espera 0 "imagen: una rama de 200 caracteres" subir_imagen "feat/$(printf 'a%.0s' $(seq 1 195))"
comprueba "su etiqueta no pasa de 128 caracteres" bash -c 't="$(sed -n "s/^etiqueta=[^:]*:[^:]*://p" "$0")"; [ "${#t}" = 128 ] && [[ "$t" =~ ^[A-Za-z0-9_][A-Za-z0-9_.-]*$ ]]' "$SALIDA_IMG"

# Failures: nothing is pushed at random.
git commit -q --allow-empty -m "fix: fallos" && C="$(git rev-parse HEAD)"
espera 1 "imagen: sin registro, falla sin construir" subir_imagen develop FALSO_REGISTRO_CAIDO=1
comprueba "ni construye ni sube, y lo dice" bash -c '! grep -Eq "^(build|push)" "$0" && grep -q "no contesta" "$1"' "$FALSO/imagen-llamadas.log" "$RESUMEN"
espera 1 "imagen: si no se construye, falla" subir_imagen develop FALSO_BUILD_FALLA=1
comprueba "y no sube nada" bash -c '! grep -q "^push" "$0" && [ ! -e "$1/$C-develop" ] && [ ! -e "$1/$C" ]' "$FALSO/imagen-llamadas.log" "$FALSO/registro/prueba"
espera 1 "imagen: si el push falla, falla" subir_imagen develop FALSO_PUSH_FALLA=1
comprueba "sin etiqueta de rama: volver a lanzarlo la construye de nuevo" test ! -e "$FALSO/registro/prueba/$C-develop"
espera 2 "imagen: un COMMIT que no es un sha completo es CI mal montado" subir_imagen develop COMMIT=abc123
espera 2 "imagen: sin RAMA es CI mal montado" subir_imagen ""
echo "nombre: prueba" >unho.yaml
espera 2 "imagen: unho.yaml sin app: es CI mal montado" subir_imagen develop

# Both workflows build through it.
IMAGEN_YML="$RAIZ/.github/workflows/imagen.yml"
comprueba "imagen.yml y actualizar-unho.yml construyen con bin/subir-imagen" bash -c 'for f in "$0" "$1"; do grep -q "cp \"\$GITHUB_WORKSPACE/.unho-ci/bin/subir-imagen\" \"\$RUNNER_TEMP/subir-imagen\"" "$f" && grep -q "bash \"\$RUNNER_TEMP/subir-imagen\"" "$f" || exit 1; done' "$IMAGEN_YML" "$RAIZ/.github/workflows/actualizar-unho.yml"
comprueba "ninguno sube imágenes por su cuenta ni deja .unho-ci dentro de la imagen" bash -c 'for f in "$0" "$1"; do ! grep -q "docker push" "$f" && grep -q "rm -rf \"\$GITHUB_WORKSPACE/.unho-ci\"" "$f" || exit 1; done' "$IMAGEN_YML" "$RAIZ/.github/workflows/actualizar-unho.yml"
comprueba "imagen.yml baja unho-hq/ci y sigue dando la salida imagen" bash -c 'grep -q "repository: unho-hq/ci" "$0" && grep -q "imagen: \${{ steps.subir.outputs.imagen }}" "$0"' "$IMAGEN_YML"

echo "1..$n"
if [ "$fallos" -gt 0 ]; then
  echo "# $fallos fallos"
  exit 1
fi
echo "# todo en verde"

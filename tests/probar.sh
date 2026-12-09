#!/usr/bin/env bash
# Tests for the shared checks: build throwaway repos and assert exit codes.
set -uo pipefail
RAIZ="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
fallos=0
n=0
# subir-imagen must set it itself (the image tests check that every build gets it).
unset BUILDX_NO_DEFAULT_ATTESTATIONS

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
# --sin-rapido: after a merge whose very code already passed rapido.* in its PR.
printf 'version = v1\nintegrados = sin-bom\nrapido.uno = touch rapido-corrio\ncompleto.dos = touch completo-corrio\nbase.tres = touch base-corrio\n' >check.conf
espera 0 "--sin-rapido corre los integrados y los completos" bash "$RAIZ/bin/check" --sin-rapido
comprueba "pero no los rápidos ni los de base" bash -c '[ -e completo-corrio ] && [ ! -e rapido-corrio ] && [ ! -e base-corrio ] && grep -q "Checks (sin-rapido): sin-bom dos$" "$0"' "$TMP/salida.log"
rm -f completo-corrio
printf 'version = v1\nintegrados = sin-bom\nrapido.uno = exit 1\ncompleto.dos = exit 1\n' >check.conf
espera 1 "--sin-rapido: un completo en rojo sigue en rojo" bash "$RAIZ/bin/check" --sin-rapido
printf 'version = v1\nintegrados = sin-bom\nrapido.uno = exit 1\n' >check.conf
espera 0 "--sin-rapido sin completos: solo los integrados" bash "$RAIZ/bin/check" --sin-rapido
# --solo-integrados: main's merge commit whose very code already passed the full check on develop.
printf 'version = v1\nintegrados = sin-bom autoria\nrapido.uno = touch rapido-corrio\ncompleto.dos = touch completo-corrio\nbase.tres = touch base-corrio\n' >check.conf
espera 0 "--solo-integrados corre los integrados" env UNHO_CI_BASE=none bash "$RAIZ/bin/check" --solo-integrados
comprueba "y nada más (ni rápidos, ni completos, ni de base)" bash -c '[ ! -e rapido-corrio ] && [ ! -e completo-corrio ] && [ ! -e base-corrio ] && grep -q "Checks (solo-integrados): sin-bom autoria$" "$0"' "$TMP/salida.log"
git add -A && git commit -q -m "Merge branch develop" -m "Co-Authored-By: Claude <noreply@anthropic.com>"
espera 1 "--solo-integrados: un commit nuevo que nombra a Claude sale en rojo (el código era el mismo, el commit no)" env UNHO_CI_BASE=HEAD~1 bash "$RAIZ/bin/check" --solo-integrados
git reset -q --hard HEAD~1
printf 'version = v1\nrapido.uno = exit 1\ncompleto.dos = exit 1\n' >check.conf
espera 0 "--solo-integrados sin integrados: nada que mirar, en verde" bash "$RAIZ/bin/check" --solo-integrados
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
# An image's digest is sha256:<its id>; its labels are in $FALSO/etiquetas/<id> (k=v, the last one
# wins) and the id of its layers in $FALSO/capas/<id> (a build FROM another image keeps its layers).
mkdir -p "$FALSO/locales" "$FALSO/registro" "$FALSO/etiquetas" "$FALSO/capas"
cat >"$FALSO/docker-imagen" <<'FIN'
#!/usr/bin/env bash
# Fake docker for the image tests: local images are files in $FALSO/locales holding their id.
echo "$*" >>"$FALSO/imagen-llamadas.log"
cod() { printf '%s' "$1" | tr '/:@' '___'; }
id_de() { # a reference (<repo>@sha256:<id>, an id or a local tag) → its id
  case "$1" in
    *@sha256:*) printf '%s' "${1##*@sha256:}" ;;
    *) if [[ "$1" =~ ^[0-9a-f]{64}$ ]]; then printf '%s' "$1"; else cat "$FALSO/locales/$(cod "$1")" 2>/dev/null; fi ;;
  esac
}
etiqueta_local() { grep "^$2=" "$FALSO/etiquetas/$1" 2>/dev/null | tail -1 | cut -d= -f2-; } # $1 id, $2 key
case "$1" in
  build)
    echo "atestaciones=${BUILDX_NO_DEFAULT_ATTESTATIONS:-}" >>"$FALSO/build-entorno.log"
    [ -n "${FALSO_BUILD_FALLA:-}" ] && exit 1
    sleep "${FALSO_BUILD_ESPERA:-0}"
    ref="" previo="" etiquetas=()
    for a in "$@"; do
      [ "$previo" = "-t" ] && ref="$a"
      [ "$previo" = "--label" ] && etiquetas+=("$a")
      previo="$a"
    done
    n=$(($(cat "$FALSO/contador" 2>/dev/null || echo 0) + 1))
    echo "$n" >"$FALSO/contador"
    id="$(printf '%064x' "$n")"
    if [ "${!#}" = "-" ]; then # Dockerfile on stdin, no context: FROM <image> and LABEL lines
      df="$(cat)"
      printf '%s\n--\n' "$df" >>"$FALSO/dockerfiles.log"
      [ -n "${FALSO_ENCIMA_FALLA:-}" ] && exit 1
      base="$(printf '%s\n' "$df" | sed -n 's/^FROM .*@sha256:\([0-9a-f]*\)$/\1/p')"
      [ -n "$base" ] && [ -f "$FALSO/etiquetas/$base" ] || exit 1
      cp "$FALSO/etiquetas/$base" "$FALSO/etiquetas/$id"
      cp "$FALSO/capas/$base" "$FALSO/capas/$id"
      # LABEL k=v k2="v 2" …: one k=v per line, quotes and escapes resolved as a Dockerfile does.
      printf '%s\n' "$df" | sed -n 's/^LABEL //p' | while IFS= read -r l; do eval "pares=($l)" && printf '%s\n' "${pares[@]}"; done >>"$FALSO/etiquetas/$id"
    else
      : >"$FALSO/etiquetas/$id"
      echo "$id" >"$FALSO/capas/$id"
    fi
    for e in "${etiquetas[@]}"; do echo "$e" >>"$FALSO/etiquetas/$id"; done
    [ -n "${FALSO_ENCIMA_SIN_RAMA:-}" ] && [ "${!#}" = "-" ] && echo "unho.rama=" >>"$FALSO/etiquetas/$id"
    echo "$id" >"$FALSO/locales/$(cod "$ref")" ;;
  tag) cp "$FALSO/locales/$(cod "$2")" "$FALSO/locales/$(cod "$3")" ;;
  push)
    [ -n "${FALSO_PUSH_FALLA:-}" ] && exit 1
    ref="${!#}" && resto="${ref#*/}"
    mkdir -p "$FALSO/registro/${resto%%:*}"
    echo "sha256:$(cat "$FALSO/locales/$(cod "$ref")")" >"$FALSO/registro/${resto%%:*}/${resto#*:}" ;;
  pull)
    [ -n "${FALSO_PULL_FALLA:-}" ] && exit 1
    [ -f "$FALSO/etiquetas/$(id_de "${!#}")" ] ;;
  image)
    case "$2" in
      ls) # image ls --filter label=k=v … --format '{{.ID}}': local images with all those labels, newest first
        filtros=() previo=""
        for a in "$@"; do [ "$previo" = "--filter" ] && filtros+=("${a#label=}"); previo="$a"; done
        for id in $(cat "$FALSO/locales/"* 2>/dev/null | sort -u -r); do
          ok=si
          for f in "${filtros[@]}"; do [ "$(etiqueta_local "$id" "${f%%=*}")" = "${f#*=}" ] || ok=no; done
          [ "$ok" = si ] && echo "$id"
        done ;;
      inspect)
        id="$(id_de "$5")"
        [ -n "$id" ] && [ -f "$FALSO/etiquetas/$id" ] || exit 1
        case "$4" in
          *RepoDigests*) # where it was pushed: <registro>/<app>@sha256:<id>
            grep -lx "sha256:$id" "$FALSO/registro/"*/* 2>/dev/null | while read -r f; do
              a="${f%/*}" && echo "127.0.0.1:5000/${a##*/}@sha256:$id"
            done | sort -u ;;
          *) # --format '{{index .Config.Labels "<key>"}}'
            etiqueta_local "$id" "$(printf '%s' "$4" | sed -n 's/.*Labels "\([^"]*\)".*/\1/p')" ;;
        esac ;;
    esac ;;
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
case "${ruta##*/manifests/}" in # by digest: any tag holding it
  sha256:*) fichero="$(grep -lx "${ruta##*/manifests/}" "$FALSO/registro/${ruta%%/manifests/*}/"* 2>/dev/null | head -1)" ;;
esac
if [ -n "$fichero" ] && [ -f "$fichero" ]; then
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
T="$(git rev-parse 'HEAD^{tree}')"
SALIDA_IMG="$TMP/salida-imagen"
export C T SALIDA_IMG
otro_commit() { # a new commit with new code (a new git tree); $1 = message
  echo "$1" >>cambios.txt && git add -A && git commit -q -m "$1"
  C="$(git rev-parse HEAD)" T="$(git rev-parse 'HEAD^{tree}')"
}
mismo_codigo() { # a new commit with the same code (what a squash merge gives); $1 = message
  git commit -q --allow-empty -m "$1" && C="$(git rev-parse HEAD)"
}
subir_imagen() { # $1 = branch; extra env as VAR=value arguments
  local r=$1
  shift
  : >"$RESUMEN" && : >"$SALIDA_IMG" && : >"$FALSO/imagen-llamadas.log"
  env UNHO_CI_DOCKER="$FALSO/docker-imagen" UNHO_CI_CURL="$FALSO/curl-registro" GITHUB_OUTPUT="$SALIDA_IMG" \
    GITHUB_STEP_SUMMARY="$RESUMEN" COMMIT="$C" RAMA="$r" UNHO_CI_CERROJOS="$CERROJOS" "$@" bash "$RAIZ/bin/subir-imagen"
}
CERROJOS="$TMP/cerrojos"
mkdir -p "$CERROJOS"
en_registro() { cat "$FALSO/registro/prueba/$1" 2>/dev/null; } # $1 = tag → its digest

espera 0 "imagen: develop construye y sube <commit>-develop y <commit>" subir_imagen develop
DEV="$(en_registro "$C-develop")"
comprueba "las dos etiquetas son la misma imagen" bash -c '[ -n "$0" ] && [ "$0" = "$1" ]' "$DEV" "$(en_registro "$C")"
comprueba "construye sin atestaciones por defecto (con BuildKit la imagen sigue siendo un solo manifiesto)" bash -c '[ -s "$0" ] && ! grep -vqx "atestaciones=1" "$0"' "$FALSO/build-entorno.log"
comprueba "con las etiquetas unho.app, unho.commit y unho.rama" grep -q "^build --network host --label unho.app=prueba --label unho.commit=$C --label unho.rama=develop --label unho.arbol=$T -t 127.0.0.1:5000/prueba:$C-develop .$" "$FALSO/imagen-llamadas.log"
comprueba "sube primero <commit> y al final la de la rama" bash -c 'grep "^push" "$0" | tr "\n" " " | grep -qx "push -q 127.0.0.1:5000/prueba:$C push -q 127.0.0.1:5000/prueba:$C-develop "' "$FALSO/imagen-llamadas.log"
comprueba "la salida imagen= es la de la rama, por digest" bash -c 'grep -qx "imagen=127.0.0.1:5000/prueba@$1" "$0" && grep -qx "etiqueta=127.0.0.1:5000/prueba:$C-develop" "$0"' "$SALIDA_IMG" "$DEV"
comprueba "el resumen dice la imagen y sus etiquetas" bash -c 'grep -q "### Imagen: \`127.0.0.1:5000/prueba@$1\`" "$0" && grep -q "prueba:$C-develop\` y \`prueba:$C\`" "$0"' "$RESUMEN" "$DEV"

# Ops moves main to develop's commit: main reuses develop's image of it (no new build).
etiqueta_de() { grep "^$2=" "$FALSO/etiquetas/${1#sha256:}" | tail -1 | cut -d= -f2-; } # $1 digest, $2 label
capas_de() { cat "$FALSO/capas/${1#sha256:}"; }
: >"$FALSO/dockerfiles.log"
espera 0 "imagen: main del mismo commit reutiliza la de develop" subir_imagen main
MAIN="$(en_registro "$C-main")"
comprueba "no construye desde el Dockerfile: FROM la de develop por digest y solo LABEL unho.rama=main" bash -c '! grep -q "^build --network host" "$0" && grep -qx "build -t 127.0.0.1:5000/prueba:$C-main -" "$0" && [ "$(cat "$1")" = "$(printf "FROM 127.0.0.1:5000/prueba@%s\nLABEL unho.rama=main\n--" "$2")" ]' "$FALSO/imagen-llamadas.log" "$FALSO/dockerfiles.log" "$DEV"
comprueba "baja antes la de develop por digest" grep -qx "pull -q 127.0.0.1:5000/prueba@$DEV" "$FALSO/imagen-llamadas.log"
comprueba "main no pisa la imagen de develop de ese commit" test "$(en_registro "$C-develop")" = "$DEV"
comprueba "main es una imagen propia (otro digest) con las mismas capas que develop" bash -c '[ -n "$0" ] && [ "$0" != "$1" ] && [ "$(cat "$2/capas/${0#sha256:}")" = "$(cat "$2/capas/${1#sha256:}")" ]' "$MAIN" "$DEV" "$FALSO"
comprueba "etiquetas de main: unho.rama=main, y unho.app y unho.commit los de develop" bash -c '[ "$0" = main ] && [ "$1" = "$C" ] && [ "$2" = prueba ]' "$(etiqueta_de "$MAIN" unho.rama)" "$(etiqueta_de "$MAIN" unho.commit)" "$(etiqueta_de "$MAIN" unho.app)"
comprueba "la de develop sigue con unho.rama=develop" test "$(etiqueta_de "$DEV" unho.rama)" = develop
comprueba "<commit> pasa a la de main (Ops la busca ahí para producción)" test "$(en_registro "$C")" = "$MAIN"
comprueba "sube <commit> y luego <commit>-main, como siempre" bash -c 'grep "^push" "$0" | tr "\n" " " | grep -qx "push -q 127.0.0.1:5000/prueba:$C push -q 127.0.0.1:5000/prueba:$C-main "' "$FALSO/imagen-llamadas.log"
comprueba "la salida imagen= es la de main por digest, y el resumen dice que reutiliza la de develop" bash -c 'grep -qx "imagen=127.0.0.1:5000/prueba@$1" "$0" && grep -q "Reutiliza la imagen de develop.*prueba@$2" "$3"' "$SALIDA_IMG" "$MAIN" "$DEV" "$RESUMEN"

espera 0 "imagen: volver a lanzar la de develop no construye nada" subir_imagen develop
comprueba "ni sube ni cambia ninguna etiqueta" bash -c '! grep -Eq "^(build|tag|push)" "$0" && [ "$(cat "$1/$C-develop")" = "$2" ] && [ "$(cat "$1/$C")" = "$3" ]' "$FALSO/imagen-llamadas.log" "$FALSO/registro/prueba" "$DEV" "$MAIN"
comprueba "y da la imagen de develop que ya estaba" bash -c 'grep -qx "imagen=127.0.0.1:5000/prueba@$1" "$0" && grep -q "Ya estaba en el registro" "$2"' "$SALIDA_IMG" "$DEV" "$RESUMEN"
espera 0 "imagen: volver a lanzar la de main tampoco" subir_imagen main
comprueba "ni la construye ni la sube" bash -c '! grep -Eq "^(build|tag|push)" "$0" && [ "$(cat "$1/$C-main")" = "$2" ]' "$FALSO/imagen-llamadas.log" "$FALSO/registro/prueba" "$MAIN"

# A pull request first, then the same commit lands on develop (fast-forward).
otro_commit "feat: otra"
espera 0 "imagen: un PR sube <commit>-<rama> con «/» cambiada por «-»" subir_imagen feat/algo
PR="$(en_registro "$C-feat-algo")"
comprueba "con la rama tal cual en unho.rama, y <commit> porque el commit no tenía imagen" bash -c '[ -n "$0" ] && grep -q "label unho.rama=feat/algo --label unho.arbol=$T -t 127.0.0.1:5000/prueba:$C-feat-algo " "$1" && [ "$(cat "$2/$C")" = "$0" ]' "$PR" "$FALSO/imagen-llamadas.log" "$FALSO/registro/prueba"
espera 0 "imagen: develop del mismo commit que un PR" subir_imagen develop
comprueba "develop se lleva <commit> (Ops pone develop en desarrollo) y el PR sigue" bash -c '[ "$(cat "$0/$C")" = "$(cat "$0/$C-develop")" ] && [ "$(cat "$0/$C-feat-algo")" = "$1" ]' "$FALSO/registro/prueba" "$PR"
DEV="$(en_registro "$C-develop")"
espera 0 "imagen: el PR de develop a main (rama develop) no rehace la de develop" subir_imagen develop
comprueba "ni la toca" bash -c '! grep -q "^build" "$0" && [ "$(cat "$1/$C-develop")" = "$2" ]' "$FALSO/imagen-llamadas.log" "$FALSO/registro/prueba" "$DEV"
espera 0 "imagen: otro PR sobre un commit que ya tiene imagen" subir_imagen arreglo
comprueba "sube solo su etiqueta y deja <commit> como estaba" bash -c 'grep "^push" "$0" | grep -qx "push -q 127.0.0.1:5000/prueba:$C-arreglo" && [ "$(cat "$1/$C")" = "$2" ]' "$FALSO/imagen-llamadas.log" "$FALSO/registro/prueba" "$DEV"

# main before develop (a commit that reaches develop from main): develop never takes <commit> from main.
otro_commit "fix: en main"
espera 0 "imagen: main primero (sin imagen de develop de ese commit)" subir_imagen main
MAIN="$(en_registro "$C-main")"
comprueba "la construye entera desde el Dockerfile, con sus etiquetas, y dice por qué" bash -c 'grep -qx "build --network host --label unho.app=prueba --label unho.commit=$C --label unho.rama=main --label unho.arbol=$T -t 127.0.0.1:5000/prueba:$C-main ." "$0" && ! grep -q "^pull" "$0" && grep -q "Construida entera: no había imagen de \`develop\` de este commit." "$1"' "$FALSO/imagen-llamadas.log" "$RESUMEN"
comprueba "con unho.rama=main y su commit" bash -c '[ "$0" = main ] && [ "$1" = "$C" ]' "$(etiqueta_de "$MAIN" unho.rama)" "$(etiqueta_de "$MAIN" unho.commit)"
espera 0 "imagen: y luego develop del mismo commit" subir_imagen develop
comprueba "develop tiene su etiqueta y <commit> sigue siendo la de main" bash -c '[ -n "$(cat "$0/$C-develop")" ] && [ "$(cat "$0/$C-develop")" != "$1" ] && [ "$(cat "$0/$C")" = "$1" ] && grep -q "es la imagen de main de ese commit" "$2"' "$FALSO/registro/prueba" "$MAIN" "$RESUMEN"

# main cannot (or must not) reuse develop's image: it builds from the Dockerfile, as before 1.10.0.
entera_en_main() { # $1 = description; rest = extra env for main's run. A new commit with its develop image first.
  local desc=$1
  shift
  otro_commit "fix: $desc"
  subir_imagen develop >/dev/null 2>&1 || { echo "not ok - no se ha podido preparar la de develop"; fallos=$((fallos + 1)); }
  DEV="$(en_registro "$C-develop")"
  [ -n "${ANTES_DE_MAIN:-}" ] && eval "$ANTES_DE_MAIN"
  espera 0 "imagen: $desc, main la construye entera" subir_imagen main "$@"
  MAIN="$(en_registro "$C-main")"
  comprueba "  ($desc) desde el Dockerfile, con unho.rama=main y su commit, otras capas, y <commit> es la de main" bash -c 'grep -qx "build --network host --label unho.app=prueba --label unho.commit=$C --label unho.rama=main --label unho.arbol=$T -t 127.0.0.1:5000/prueba:$C-main ." "$0" && [ "$(cat "$3/capas/${1#sha256:}")" != "$(cat "$3/capas/${2#sha256:}")" ] && [ "$(cat "$3/registro/prueba/$C")" = "$1" ] && grep -q "unho.rama=main" "$3/etiquetas/${1#sha256:}" && grep -qx "imagen=127.0.0.1:5000/prueba@$1" "$4"' "$FALSO/imagen-llamadas.log" "$MAIN" "$DEV" "$FALSO" "$SALIDA_IMG"
}
entera_en_main "reutilizar apagado" UNHO_CI_REUTILIZAR=no
comprueba "  ni mira la de develop, y lo dice" bash -c '! grep -q "^pull" "$0" && grep -q "se ha pedido construirla siempre" "$1"' "$FALSO/imagen-llamadas.log" "$RESUMEN"
entera_en_main "la de develop no se puede bajar" FALSO_PULL_FALLA=1
comprueba "  y lo dice" grep -q "no se ha podido bajar la de \`develop\`" "$RESUMEN"
# (and another tree: with this one it would be reused as an image of the same code, below)
ANTES_DE_MAIN='sed -i "s/^unho.commit=.*/unho.commit=0000000000000000000000000000000000000000/; s/^unho.arbol=.*/unho.arbol=0000000000000000000000000000000000000000/" "$FALSO/etiquetas/${DEV#sha256:}"' \
  entera_en_main "la de develop dice otro commit"
comprueba "  no hace nada encima de ella, y lo dice" bash -c '! grep -q "^build -t" "$0" && grep -q "no dice ser de \`prueba\` y de este commit" "$1"' "$FALSO/imagen-llamadas.log" "$RESUMEN"
entera_en_main "no se puede hacer encima de la de develop" FALSO_ENCIMA_FALLA=1
comprueba "  y lo dice" grep -q "no se ha podido hacer encima de la de \`develop\`" "$RESUMEN"
entera_en_main "la hecha encima sale sin unho.rama=main" FALSO_ENCIMA_SIN_RAMA=1
comprueba "  y lo dice" grep -q "no lleva bien sus etiquetas" "$RESUMEN"

# Branch names a tag cannot hold, and very long ones: the tag stays valid (≤ 128, [A-Za-z0-9_.-]).
espera 0 "imagen: una rama con caracteres raros" subir_imagen "Feat/ñu raro+x"
comprueba "su etiqueta solo lleva caracteres válidos" bash -c 'grep -q "^etiqueta=127.0.0.1:5000/prueba:$C-Feat-[-]*u-raro-x$" "$0"' "$SALIDA_IMG"
espera 0 "imagen: una rama de 200 caracteres" subir_imagen "feat/$(printf 'a%.0s' $(seq 1 195))"
comprueba "su etiqueta no pasa de 128 caracteres" bash -c 't="$(sed -n "s/^etiqueta=[^:]*:[^:]*://p" "$0")"; [ "${#t}" = 128 ] && [[ "$t" =~ ^[A-Za-z0-9_][A-Za-z0-9_.-]*$ ]]' "$SALIDA_IMG"

# The same code is never built twice: after a squash merge, develop's new commit has the very tree its
# pull request's image was built from, so develop's image is that one plus its own commit and branch.
otro_commit "feat: la rama"
espera 0 "imagen: un PR se construye entera, con la etiqueta unho.arbol de lo que construye" subir_imagen feat/rama
PR="$(en_registro "$C-feat-rama")"
comprueba "unho.arbol es el árbol de git del commit construido" test "$(etiqueta_de "$PR" unho.arbol)" = "$T"
C_PR="$C"
mismo_codigo "feat: la rama (#7)"
: >"$FALSO/dockerfiles.log"
espera 0 "imagen: develop tras fusionar el PR (otro commit, el mismo código) reutiliza la del PR" subir_imagen develop
DEV="$(en_registro "$C-develop")"
comprueba "no construye desde el Dockerfile: busca por unho.app y unho.arbol y hace FROM la del PR por digest" bash -c '! grep -q "^build --network host" "$0" && grep -qx "image ls --filter label=unho.app=prueba --filter label=unho.arbol=$T --format {{.ID}}" "$0" && grep -qx "pull -q 127.0.0.1:5000/prueba@$1" "$0" && grep -qx "build -t 127.0.0.1:5000/prueba:$C-develop -" "$0" && [ "$(cat "$2")" = "$(printf "FROM 127.0.0.1:5000/prueba@%s\nLABEL unho.commit=\"%s\" unho.rama=\"develop\"\n--" "$1" "$C")" ]' "$FALSO/imagen-llamadas.log" "$PR" "$FALSO/dockerfiles.log"
comprueba "una imagen propia con las mismas capas que la del PR" bash -c '[ -n "$0" ] && [ "$0" != "$1" ] && [ "$(cat "$2/capas/${0#sha256:}")" = "$(cat "$2/capas/${1#sha256:}")" ]' "$DEV" "$PR" "$FALSO"
comprueba "con unho.commit de develop, unho.rama=develop y el mismo unho.app y unho.arbol" bash -c '[ "$0" = "$C" ] && [ "$1" = develop ] && [ "$2" = prueba ] && [ "$3" = "$T" ]' "$(etiqueta_de "$DEV" unho.commit)" "$(etiqueta_de "$DEV" unho.rama)" "$(etiqueta_de "$DEV" unho.app)" "$(etiqueta_de "$DEV" unho.arbol)"
comprueba "la del PR no cambia" bash -c '[ "$(cat "$0/$1-feat-rama")" = "$2" ] && [ "$(grep "^unho.commit=" "$3/etiquetas/${2#sha256:}" | tail -1)" = "unho.commit=$1" ]' "$FALSO/registro/prueba" "$C_PR" "$PR" "$FALSO"
comprueba "sube <commit> y <commit>-develop, y la salida es la de develop" bash -c '[ "$(cat "$0/$C")" = "$1" ] && grep -qx "imagen=127.0.0.1:5000/prueba@$1" "$2"' "$FALSO/registro/prueba" "$DEV" "$SALIDA_IMG"
comprueba "el resumen dice que reutiliza una imagen del mismo código, y de qué rama" bash -c 'grep -q "Reutiliza una imagen del mismo código.*prueba@$1.*de \`feat/rama\`" "$0"' "$RESUMEN" "$PR"
espera 0 "imagen: main de ese commit sigue reutilizando la de develop" subir_imagen main
comprueba "por el commit, como antes" grep -q "Reutiliza la imagen de develop" "$RESUMEN"

mismo_codigo "revert: otra vez lo mismo"
espera 0 "imagen: una rama con comillas y \$ en el nombre reutiliza igual" subir_imagen 'feat/a"b$c'
comprueba "su unho.rama es el nombre exacto" bash -c 'grep -q "Reutiliza una imagen del mismo código" "$0" && [ "$(grep "^unho.rama=" "$1/etiquetas/$(cat "$2/$C-feat-a-b-c" | sed "s/^sha256://")" | tail -1)" = "unho.rama=feat/a\"b\$c" ]' "$RESUMEN" "$FALSO" "$FALSO/registro/prueba"

mismo_codigo "fix: apagado"
espera 0 "imagen: con reutilizar apagado, el mismo código se construye entero" subir_imagen develop UNHO_CI_REUTILIZAR=no
comprueba "desde el Dockerfile" grep -q "^build --network host .* --label unho.arbol=$T -t 127.0.0.1:5000/prueba:$C-develop .$" "$FALSO/imagen-llamadas.log"
mismo_codigo "fix: no se baja"
espera 0 "imagen: si la del mismo código no se puede bajar, se construye entera" subir_imagen develop FALSO_PULL_FALLA=1
comprueba "desde el Dockerfile, y lo dice" bash -c 'grep -q "^build --network host" "$0" && grep -q "no se ha podido usar" "$1"' "$FALSO/imagen-llamadas.log" "$TMP/salida.log"
mismo_codigo "fix: sale mal"
espera 0 "imagen: si la hecha encima no lleva bien sus etiquetas, se construye entera" subir_imagen develop FALSO_ENCIMA_SIN_RAMA=1
comprueba "desde el Dockerfile" grep -q "^build --network host" "$FALSO/imagen-llamadas.log"

otro_commit "feat: solo en local"
subir_imagen feat/local >/dev/null 2>&1
rm -f "$FALSO/registro/prueba/$C-feat-local" "$FALSO/registro/prueba/$C"
mismo_codigo "feat: solo en local (#8)"
espera 0 "imagen: una del mismo código que ya no está en el registro no sirve" subir_imagen develop
comprueba "pregunta al registro por su digest y la construye entera" bash -c 'grep -q "/v2/prueba/manifests/sha256:" "$0" && grep -q "^build --network host" "$1"' "$FALSO/registro-curl.log" "$FALSO/imagen-llamadas.log"

otro_commit "feat: sin limpiar"
echo "suelto" >suelto.txt
espera 0 "imagen: con ficheros sueltos en la carpeta no hay unho.arbol" subir_imagen develop
comprueba "se construye entera sin esa etiqueta, y dice por qué" bash -c 'grep -q "^build --network host --label unho.app=prueba --label unho.commit=$C --label unho.rama=develop -t " "$0" && ! grep -q "unho.arbol" "$0" && grep -q "no está limpia" "$1"' "$FALSO/imagen-llamadas.log" "$TMP/salida.log"
rm -f suelto.txt
echo "ignorado" >.gitignore && git add .gitignore && git commit -q -m "chore: ignorar" && C="$(git rev-parse HEAD)" T="$(git rev-parse 'HEAD^{tree}')"
echo "x" >ignorado
espera 0 "imagen: un fichero ignorado por git también cuenta como suelto" subir_imagen develop
comprueba "sin unho.arbol" bash -c '! grep -q "unho.arbol" "$0"' "$FALSO/imagen-llamadas.log"
rm -f ignorado

# Two jobs of the same commit at once (two runners on the machine): one builds, the other waits for
# the lock, looks again and gives the same image. Needs flock (Linux: the runner and this repo's CI;
# Git Bash on Windows has none, so it is skipped there).
if command -v flock >/dev/null 2>&1; then
  otro_commit "fix: a la vez"
  : >"$FALSO/imagen-llamadas.log"
  a_la_vez() { # $1 = name of this job's files
    env UNHO_CI_DOCKER="$FALSO/docker-imagen" UNHO_CI_CURL="$FALSO/curl-registro" GITHUB_OUTPUT="$TMP/vez-$1.out" \
      GITHUB_STEP_SUMMARY="$TMP/vez-$1.md" COMMIT="$C" RAMA=develop UNHO_CI_CERROJOS="$CERROJOS" FALSO_BUILD_ESPERA=2 \
      bash "$RAIZ/bin/subir-imagen" >"$TMP/vez-$1.log" 2>&1
  }
  a_la_vez 1 &
  p1=$!
  a_la_vez 2 &
  p2=$!
  wait "$p1"
  r1=$?
  wait "$p2"
  r2=$?
  comprueba "imagen: dos trabajos del mismo commit a la vez acaban bien" test "$r1$r2" = 00
  comprueba "una sola construcción y una sola subida de <commit>-develop" bash -c '[ "$(grep -c "^build" "$0")" = 1 ] && [ "$(grep -c "^push -q 127.0.0.1:5000/prueba:$C-develop$" "$0")" = 1 ]' "$FALSO/imagen-llamadas.log"
  comprueba "los dos dan la misma imagen, la que está en el registro" bash -c 'd="$(cat "$3/$C-develop")"; grep -qx "imagen=127.0.0.1:5000/prueba@$d" "$0" && grep -qx "imagen=127.0.0.1:5000/prueba@$d" "$1" && [ "$(cat "$3/$C")" = "$d" ]' "$TMP/vez-1.out" "$TMP/vez-2.out" "$TMP/vez-1.md" "$FALSO/registro/prueba"
  comprueba "el segundo esperó y la encontró ya subida" bash -c 'cat "$0" "$1" | grep -q "se espera a que acabe" && cat "$2" "$3" | grep -q "Ya estaba en el registro"' "$TMP/vez-1.log" "$TMP/vez-2.log" "$TMP/vez-1.md" "$TMP/vez-2.md"
  otro_commit "fix: cerrojo ocupado"
  ( flock 9 && sleep 4 ) 9<>"$CERROJOS/unho-ci-imagen-prueba-$T.lock" &
  p1=$!
  sleep 1
  espera 1 "imagen: si otra subida del mismo commit no acaba a tiempo, falla sin construir" subir_imagen develop UNHO_CI_CERROJO_ESPERA=1
  comprueba "ni construye ni sube, y lo dice" bash -c '! grep -Eq "^(build|push)" "$0" && grep -q "lleva demasiado en marcha" "$1"' "$FALSO/imagen-llamadas.log" "$RESUMEN"
  wait "$p1"
  espera 0 "imagen: libre el cerrojo, la construye" subir_imagen develop
else
  echo "# sin flock en esta máquina: se saltan las pruebas del cerrojo (corren en el CI de este repo)"
fi
espera 0 "imagen: sin flock, construye igual (y lo dice)" subir_imagen develop UNHO_CI_FLOCK=no-hay-flock
comprueba "y lo dice" grep -q "Sin flock en esta máquina" "$TMP/salida.log"
comprueba "check.yml no escribe la configuración global de pnpm (runners en paralelo)" bash -c '! grep -q "run: .*pnpm config set" "$0" && [ "$(grep -c "npm_config_store_dir=\$HOME/.cache/pnpm-store" "$0")" = 2 ]' "$RAIZ/.github/workflows/check.yml"

# Failures: nothing is pushed at random.
otro_commit "fix: fallos"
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
comprueba "imagen.yml corre en el runner de la etiqueta UNHO_CI_ETIQUETA_IMAGENES, y sin ella en pop-os" grep -qxF "    runs-on: [self-hosted, \"\${{ vars.UNHO_CI_ETIQUETA_IMAGENES || 'pop-os' }}\"]" "$IMAGEN_YML"
comprueba "los checks y actualizar-unho siguen en pop-os (nunca en el runner de imágenes)" bash -c '[ "$(grep -c "runs-on:" "$0")" = "$(grep -c "^    runs-on: \[self-hosted, pop-os\]$" "$0")" ] && [ "$(grep -c "runs-on:" "$1")" = "$(grep -c "^    runs-on: \[self-hosted, pop-os\]$" "$1")" ]' "$RAIZ/.github/workflows/check.yml" "$RAIZ/.github/workflows/actualizar-unho.yml"
comprueba "imagen.yml: reutilizar se puede apagar (de serie, encendido)" bash -c 'grep -q "UNHO_CI_REUTILIZAR: \${{ inputs.reutilizar && .si. || .no. }}" "$0" && grep -A3 "^      reutilizar:" "$0" | grep -q "default: true"' "$IMAGEN_YML"

# A push to main reuses develop's green full check of the same commit (bin/verde-de-develop.mjs),
# against a fake GitHub API: a local HTTP server answering from rutas.json and writing down every
# request (method, path with its query, Authorization header) in peticiones.log.
API="$TMP/api"
mkdir -p "$API"
cat >"$FALSO/api-falsa.mjs" <<'FIN'
import fs from "node:fs";
import http from "node:http";
const dir = process.argv[2];
const srv = http.createServer((req, res) => {
  fs.appendFileSync(`${dir}/peticiones.log`, `${req.method} ${req.url} ${req.headers.authorization ?? "-"}\n`);
  const rutas = JSON.parse(fs.readFileSync(`${dir}/rutas.json`, "utf8"));
  const [codigo, cuerpo] = rutas[req.url.split("?")[0]] ?? [404, { message: "Not Found" }];
  // A string is sent as it is (a job's log is plain text); anything else as JSON.
  res.writeHead(codigo, { "content-type": typeof cuerpo === "string" ? "text/plain" : "application/json" });
  res.end(typeof cuerpo === "string" ? cuerpo : JSON.stringify(cuerpo));
});
srv.listen(0, "127.0.0.1", () => fs.writeFileSync(`${dir}/puerto`, String(srv.address().port)));
FIN
node "$FALSO/api-falsa.mjs" "$API" &
API_PID=$!
trap 'kill "$API_PID" 2>/dev/null; rm -rf "$TMP"' EXIT
for _ in $(seq 1 100); do [ -s "$API/puerto" ] && break; sleep 0.1; done
S="$(printf 'ab%.0s' $(seq 1 20))"
R=/repos/unho-hq/prueba
corrida() { # $1 id, $2 event, $3 conclusion[, $4 sha, $5 branch]
  printf '{"id":%s,"head_sha":"%s","head_branch":"%s","event":"%s","status":"completed","conclusion":"%s","html_url":"https://github.com/unho-hq/prueba/actions/runs/%s"}' \
    "$1" "${4:-$S}" "${5:-develop}" "$2" "$3" "$1"
}
trabajo() { printf '{"name":"%s","conclusion":"%s"}' "$1" "$2"; }
COMPLETO="$(trabajo 'check / completo' success)"
CON_BASE="$(trabajo 'check / con base' success)"
api_rutas() { # $1 = the runs (comma separated); then pairs: run id, its jobs (comma separated)
  local corridas=$1
  shift
  {
    printf '{"%s/branches/develop":[%s,{"name":"develop"}],' "$R" "${CODIGO_DEVELOP:-200}"
    printf '"%s/git/commits/%s":[200,{"sha":"%s","tree":{"sha":"%s"}}],' "$R" "$S" "$S" "$(printf '56%.0s' $(seq 1 20))"
    printf '"%s/actions/workflows/ci.yml/runs":[%s,{"workflow_runs":[%s]}]' "$R" "${CODIGO_RUNS:-200}" "$corridas"
    while [ $# -gt 1 ]; do printf ',"%s/actions/runs/%s/jobs":[200,{"jobs":[%s]}]' "$R" "$1" "$2"; shift 2; done
    printf '}'
  } >"$API/rutas.json"
}
SALIDA_VERDE="$TMP/salida-verde"
verde() { # extra env as VAR=value arguments
  : >"$SALIDA_VERDE" && : >"$RESUMEN" && : >"$API/peticiones.log"
  env GH_TOKEN=token-de-prueba GITHUB_REPOSITORY=unho-hq/prueba GITHUB_API_URL="http://127.0.0.1:$(cat "$API/puerto")" \
    COMMIT="$S" FLUJO_REF=unho-hq/prueba/.github/workflows/ci.yml@refs/heads/main POSTGRES=false \
    GITHUB_OUTPUT="$SALIDA_VERDE" GITHUB_STEP_SUMMARY="$RESUMEN" "$@" node "$RAIZ/bin/verde-de-develop.mjs"
}
reutiliza() { grep -qx "origen=https://github.com/unho-hq/prueba/actions/runs/$1" "$SALIDA_VERDE" && grep -qx "ejecucion=$1" "$SALIDA_VERDE"; }
entero() { grep -qx "origen=" "$SALIDA_VERDE" && ! grep -q "^ejecucion=" "$SALIDA_VERDE"; }

api_rutas "$(corrida 11 push success)" 11 "$COMPLETO"
espera 0 "verde: el commit ya pasó el completo en develop" verde
comprueba "da origen= con la ejecución de develop (URL e id)" reutiliza 11
comprueba "el resumen dice de dónde viene el verde" bash -c 'grep -q "Verde de develop, no se repite" "$0" && grep -q "actions/runs/11" "$0"' "$RESUMEN"
comprueba "pregunta por ese workflow, ese commit, en develop y en verde, con el token del workflow" bash -c 'grep -q "^GET /repos/unho-hq/prueba/actions/workflows/ci.yml/runs?head_sha=$1&branch=develop&status=success&per_page=20 Bearer token-de-prueba$" "$0"' "$API/peticiones.log" "$S"
api_rutas "$(corrida 11 push success),$(corrida 13 workflow_dispatch success)" 11 "$COMPLETO" 13 "$COMPLETO"
espera 0 "verde: dos en verde (una lanzada por «Actualizar @unho»)" verde
comprueba "se queda con la más nueva" reutiliza 13

api_rutas "$(corrida 11 push success)" 11 "$COMPLETO"
espera 0 "verde: con base, pero develop no pasó «con base»" verde POSTGRES=true
comprueba "no reutiliza: se corre entero, y dice por qué" bash -c 'grep -qx "origen=" "$0" && grep -q "no tiene en verde el trabajo «completo» y «con base»" "$1"' "$SALIDA_VERDE" "$RESUMEN"
api_rutas "$(corrida 11 push success)" 11 "$COMPLETO,$CON_BASE"
espera 0 "verde: con base, y develop pasó los dos" verde POSTGRES=true
comprueba "reutiliza" reutiliza 11
api_rutas "$(corrida 11 push success)" 11 "$COMPLETO,$(trabajo 'check / con base' failure)"
espera 0 "verde: con base en rojo en develop" verde POSTGRES=true
comprueba "no reutiliza" entero

api_rutas ""
espera 0 "verde: el commit no tiene CI de develop" verde
comprueba "no reutiliza, y lo dice" bash -c 'grep -qx "origen=" "$0" && grep -q "no tiene un \`ci.yml\` de \`develop\` en verde" "$1"' "$SALIDA_VERDE" "$RESUMEN"
api_rutas "$(corrida 11 push failure),$(corrida 12 push cancelled)" 11 "$COMPLETO" 12 "$COMPLETO"
espera 0 "verde: el CI de develop no está en verde" verde
comprueba "no reutiliza" entero
api_rutas "$(corrida 11 push success)" 11 "$(trabajo 'check / completo' failure)"
espera 0 "verde: la ejecución sale en verde pero su completo no" verde
comprueba "no reutiliza" entero
api_rutas "$(corrida 11 push success)" 11 "$(trabajo 'check / rápido' success)"
espera 0 "verde: la ejecución solo tiene el rápido" verde
comprueba "no reutiliza" entero
api_rutas "$(corrida 11 pull_request success)" 11 "$COMPLETO"
espera 0 "verde: solo un pull request desde develop" verde
comprueba "no reutiliza (un PR es el rápido)" entero
api_rutas "$(corrida 11 push success "$(printf 'cd%.0s' $(seq 1 20))")" 11 "$COMPLETO"
espera 0 "verde: una ejecución de otro commit" verde
comprueba "no reutiliza" entero
api_rutas "$(corrida 11 push success "$S" main)" 11 "$COMPLETO"
espera 0 "verde: una ejecución de main (no de develop)" verde
comprueba "no reutiliza" entero

CODIGO_RUNS=403 api_rutas "$(corrida 11 push success)" 11 "$COMPLETO"
espera 0 "verde: sin «actions: read» (403) no falla" verde
comprueba "se corre entero y dice qué añadir al ci.yml" bash -c 'grep -qx "origen=" "$0" && grep -q "añade \`actions: read\` en \`permissions:\` del \`.github/workflows/ci.yml\`" "$1"' "$SALIDA_VERDE" "$RESUMEN"
CODIGO_DEVELOP=404 api_rutas "$(corrida 11 push success)" 11 "$COMPLETO"
espera 0 "verde: un repo sin develop (las librerías)" verde
comprueba "se corre entero sin preguntar por ejecuciones, y sin hablar de permisos" bash -c 'grep -qx "origen=" "$0" && ! grep -q "/actions/" "$1" && grep -q "no tiene rama \`develop\`" "$2" && ! grep -q "actions: read" "$2"' "$SALIDA_VERDE" "$API/peticiones.log" "$RESUMEN"
api_rutas "$(corrida 11 push success)" 11 "$COMPLETO"
espera 0 "verde: sin saber qué workflow es" verde FLUJO_REF=
comprueba "no pregunta a GitHub y se corre entero" bash -c 'grep -qx "origen=" "$0" && [ ! -s "$1" ]' "$SALIDA_VERDE" "$API/peticiones.log"
espera 0 "verde: GitHub no contesta" verde GITHUB_API_URL=http://127.0.0.1:9
comprueba "se corre entero" entero
CODIGO_RUNS=500 api_rutas "$(corrida 11 push success)" 11 "$COMPLETO"
espera 0 "verde: GitHub falla (500)" verde
comprueba "se corre entero" entero
api_rutas "null,7,{\"id\":\"11\"},$(corrida 11 push success)" 11 "null,$COMPLETO"
espera 0 "verde: respuestas raras (null, tipos que no son) no rompen el trabajo" verde
comprueba "y aun así encuentra la buena" reutiliza 11
printf '{"%s/branches/develop":[200,{}],"%s/actions/workflows/ci.yml/runs":[200,{"workflow_runs":{"no":"lista"}}]}' "$R" "$R" >"$API/rutas.json"
espera 0 "verde: workflow_runs que no es una lista" verde
comprueba "se corre entero" entero

# A push to develop reuses its pull request's green fast check of the very same code
# (bin/verde-del-pr.mjs), against the same fake GitHub API. The PR's jobs say in their logs which git
# tree they checked (unho-ci-arbol=…); the pushed commit's tree comes from the API.
H="$(printf 'ef%.0s' $(seq 1 20))"
ARBOL="$(printf '12%.0s' $(seq 1 20))"
OTRO_ARBOL="$(printf '34%.0s' $(seq 1 20))"
export H ARBOL OTRO_ARBOL
# Like a real job log: timestamps, the step's own command line (no tree in it), then the tree.
registro_de() { printf '2026-12-09T10:00:00.1Z ##[group]Run echo "unho-ci-arbol=$(git rev-parse HEAD^{tree})"\n2026-12-09T10:00:00.2Z unho-ci-arbol=%s\n2026-12-09T10:00:05.0Z ✓ Todo en verde.\n' "$1"; }
rutas_pr() { # a JS object literal: what the fake API answers (keys are paths, values [code, body])
  node -e 'require("fs").writeFileSync(process.argv[1], JSON.stringify(eval("(" + process.argv[2] + ")")))' "$API/rutas.json" "$1"
}
PULLS_DE_SERIE="[{number: 7, merged_at: '2026-12-09T10:01:00Z', merge_commit_sha: '$S', base: {ref: 'develop'}, head: {sha: '$H'}}]"
pr_api() { # $1 = the PR's runs (JS array), $2 = the runs' jobs (JS object «"/actions/runs/<id>/jobs": [...]»), $3 = logs (JS object)
  rutas_pr "{
    '$R/commits/$S/pulls': [${CODIGO_PULLS:-200}, ${PULLS:-$PULLS_DE_SERIE}],
    '$R/git/commits/$S': [200, {sha: '$S', tree: {sha: '$ARBOL'}}],
    '$R/actions/workflows/ci.yml/runs': [${CODIGO_RUNS:-200}, {workflow_runs: $1}],
    ...Object.fromEntries(Object.entries($2).map(([k, v]) => ['$R' + k, [200, {jobs: v}]])),
    ...Object.fromEntries(Object.entries($3).map(([k, v]) => ['$R/actions/jobs/' + k + '/logs', [200, v]])),
  }"
}
corrida_pr() { printf "{id: %s, head_sha: '%s', head_branch: 'feat/x', event: '%s', status: 'completed', conclusion: '%s', html_url: 'https://github.com/unho-hq/prueba/actions/runs/%s'}" "$1" "${4:-$H}" "${2:-pull_request}" "${3:-success}" "$1"; }
RAPIDO="{id: 301, name: 'check / rápido', conclusion: 'success'}"
BASE_PR="{id: 302, name: 'check / con base', conclusion: 'success'}"
verde_pr() { # extra env as VAR=value arguments
  : >"$SALIDA_VERDE" && : >"$RESUMEN" && : >"$API/peticiones.log"
  env GH_TOKEN=token-de-prueba GITHUB_REPOSITORY=unho-hq/prueba GITHUB_API_URL="http://127.0.0.1:$(cat "$API/puerto")" \
    COMMIT="$S" FLUJO_REF=unho-hq/prueba/.github/workflows/ci.yml@refs/heads/develop POSTGRES=false \
    GITHUB_OUTPUT="$SALIDA_VERDE" GITHUB_STEP_SUMMARY="$RESUMEN" "$@" node "$RAIZ/bin/verde-del-pr.mjs"
}
del_pr() { grep -qx "origen=https://github.com/unho-hq/prueba/actions/runs/$1" "$SALIDA_VERDE" && grep -qx "ejecucion=$1" "$SALIDA_VERDE" && grep -qx "pr=7" "$SALIDA_VERDE"; }

pr_api "[$(corrida_pr 21)]" "{'/actions/runs/21/jobs': [$RAPIDO]}" "{301: \`$(registro_de "$ARBOL")\`}"
espera 0 "verde del PR: el mismo código ya pasó el rápido en su PR" verde_pr
comprueba "da origen= con la ejecución del PR, su id y el número del PR" del_pr 21
comprueba "el resumen dice de qué PR viene el verde y qué corre aquí" bash -c 'grep -q "Verde del PR #7, no se repite" "$0" && grep -q "actions/runs/21" "$0" && grep -q "completo\.\*" "$0"' "$RESUMEN"
comprueba "pregunta por el PR del commit, su árbol, las ejecuciones del PR y el registro del rápido, con el token del workflow" bash -c 'grep -q "^GET /repos/unho-hq/prueba/commits/$1/pulls Bearer token-de-prueba$" "$0" && grep -q "^GET /repos/unho-hq/prueba/git/commits/$1 " "$0" && grep -q "^GET /repos/unho-hq/prueba/actions/workflows/ci.yml/runs?event=pull_request&head_sha=$2&status=success&per_page=20 " "$0" && grep -q "^GET /repos/unho-hq/prueba/actions/jobs/301/logs " "$0"' "$API/peticiones.log" "$S" "$H"
pr_api "[$(corrida_pr 21), $(corrida_pr 23)]" "{'/actions/runs/21/jobs': [$RAPIDO], '/actions/runs/23/jobs': [$RAPIDO]}" "{301: \`$(registro_de "$ARBOL")\`}"
espera 0 "verde del PR: dos ejecuciones en verde del PR" verde_pr
comprueba "se queda con la más nueva" del_pr 23

pr_api "[$(corrida_pr 21)]" "{'/actions/runs/21/jobs': [$RAPIDO]}" "{301: \`$(registro_de "$OTRO_ARBOL")\`}"
espera 0 "verde del PR: el PR probó otro código (develop cambió antes de fusionar)" verde_pr
comprueba "no reutiliza, y dice por qué" bash -c 'grep -qx "origen=" "$0" && ! grep -q "^pr=" "$0" && grep -q "pasó el rápido sobre otro código" "$1"' "$SALIDA_VERDE" "$RESUMEN"
pr_api "[$(corrida_pr 21)]" "{'/actions/runs/21/jobs': [$RAPIDO]}" "{301: '2026-12-09T10:00:05.0Z ✓ Todo en verde.'}"
espera 0 "verde del PR: un CI anterior a 1.12.0 (su registro no dice el árbol)" verde_pr
comprueba "no reutiliza, y dice por qué" bash -c 'grep -qx "origen=" "$0" && grep -q "CI anterior a 1.12.0" "$1"' "$SALIDA_VERDE" "$RESUMEN"
pr_api "[$(corrida_pr 21)]" "{'/actions/runs/21/jobs': [$RAPIDO]}" "{301: \`$(registro_de "$OTRO_ARBOL")$(registro_de "$ARBOL")\`}"
espera 0 "verde del PR: solo cuenta la primera línea del árbol (la del CI, antes del código del repo)" verde_pr
comprueba "no reutiliza" entero

pr_api "[$(corrida_pr 21)]" "{'/actions/runs/21/jobs': [$RAPIDO]}" "{301: \`$(registro_de "$ARBOL")\`}"
espera 0 "verde del PR: con base, pero el PR no tiene «con base»" verde_pr POSTGRES=true
comprueba "no reutiliza" entero
pr_api "[$(corrida_pr 21)]" "{'/actions/runs/21/jobs': [$RAPIDO, $BASE_PR]}" "{301: \`$(registro_de "$ARBOL")\`, 302: \`$(registro_de "$ARBOL")\`}"
espera 0 "verde del PR: con base, y el PR pasó los dos sobre el mismo código" verde_pr POSTGRES=true
comprueba "reutiliza, y mira también el registro de «con base»" bash -c 'grep -qx "pr=7" "$0" && grep -q "^GET /repos/unho-hq/prueba/actions/jobs/302/logs " "$1"' "$SALIDA_VERDE" "$API/peticiones.log"
comprueba "deja en su registro de qué ejecución es el «con base» que se salta (para main)" grep -qx "unho-ci-base-de=21" "$TMP/salida.log"
comprueba "y el resumen dice que «con base» sale como saltado" grep -q "«con base» sale como «saltado»" "$RESUMEN"
pr_api "[$(corrida_pr 21)]" "{'/actions/runs/21/jobs': [$RAPIDO]}" "{301: \`$(registro_de "$ARBOL")\`}"
espera 0 "verde del PR: sin base, reutiliza" verde_pr
comprueba "y no deja puntero de «con base»" bash -c 'grep -qx "pr=7" "$0" && ! grep -q "unho-ci-base-de" "$1"' "$SALIDA_VERDE" "$TMP/salida.log"
pr_api "[$(corrida_pr 21)]" "{'/actions/runs/21/jobs': [$RAPIDO, $BASE_PR]}" "{301: \`$(registro_de "$ARBOL")\`, 302: \`$(registro_de "$OTRO_ARBOL")\`}"
espera 0 "verde del PR: «con base» del PR sobre otro código" verde_pr POSTGRES=true
comprueba "no reutiliza" entero
pr_api "[$(corrida_pr 21)]" "{'/actions/runs/21/jobs': [{id: 301, name: 'check / rápido', conclusion: 'failure'}]}" "{301: \`$(registro_de "$ARBOL")\`}"
espera 0 "verde del PR: el rápido del PR en rojo" verde_pr
comprueba "no reutiliza" entero
pr_api "[$(corrida_pr 21 push)]" "{'/actions/runs/21/jobs': [$RAPIDO]}" "{301: \`$(registro_de "$ARBOL")\`}"
espera 0 "verde del PR: una ejecución que no es de pull request" verde_pr
comprueba "no reutiliza" entero
pr_api "[$(corrida_pr 21 pull_request success "$S")]" "{'/actions/runs/21/jobs': [$RAPIDO]}" "{301: \`$(registro_de "$ARBOL")\`}"
espera 0 "verde del PR: una ejecución de otro commit (no la cabeza del PR)" verde_pr
comprueba "no reutiliza" entero

for caso in "PULLS=[]|no hay PR" \
  "PULLS=[{number: 7, merged_at: null, merge_commit_sha: '$S', base: {ref: 'develop'}, head: {sha: '$H'}}]|el PR no está fusionado" \
  "PULLS=[{number: 7, merged_at: '2026-12-09', merge_commit_sha: '$H', base: {ref: 'develop'}, head: {sha: '$H'}}]|el commit no es la fusión del PR" \
  "PULLS=[{number: 7, merged_at: '2026-12-09', merge_commit_sha: '$S', base: {ref: 'main'}, head: {sha: '$H'}}]|el PR iba a main" \
  "PULLS=[null, 3, {number: '7'}]|respuestas raras"; do
  export "${caso%%|*}"
  pr_api "[$(corrida_pr 21)]" "{'/actions/runs/21/jobs': [$RAPIDO]}" "{301: \`$(registro_de "$ARBOL")\`}"
  unset PULLS
  espera 0 "verde del PR: ${caso#*|}" verde_pr
  comprueba "  no reutiliza, y dice que no es la fusión de un PR en develop" bash -c 'grep -qx "origen=" "$0" && grep -q "no es la fusión de un PR en \`develop\`" "$1"' "$SALIDA_VERDE" "$RESUMEN"
done

CODIGO_PULLS=403 pr_api "[$(corrida_pr 21)]" "{'/actions/runs/21/jobs': [$RAPIDO]}" "{301: \`$(registro_de "$ARBOL")\`}"
espera 0 "verde del PR: sin «pull-requests: read» (403) no falla" verde_pr
comprueba "se corre entero y dice qué añadir al ci.yml" bash -c 'grep -qx "origen=" "$0" && grep -q "añade \`pull-requests: read\` en \`permissions:\` del \`.github/workflows/ci.yml\`" "$1"' "$SALIDA_VERDE" "$RESUMEN"
CODIGO_RUNS=403 pr_api "[$(corrida_pr 21)]" "{'/actions/runs/21/jobs': [$RAPIDO]}" "{301: \`$(registro_de "$ARBOL")\`}"
espera 0 "verde del PR: sin «actions: read» (403) no falla" verde_pr
comprueba "se corre entero y dice qué añadir al ci.yml" bash -c 'grep -qx "origen=" "$0" && grep -q "añade \`actions: read\`" "$1"' "$SALIDA_VERDE" "$RESUMEN"
espera 0 "verde del PR: GitHub no contesta" verde_pr GITHUB_API_URL=http://127.0.0.1:9
comprueba "se corre entero" entero
espera 0 "verde del PR: sin saber qué workflow es" verde_pr FLUJO_REF=
comprueba "no pregunta a GitHub y se corre entero" bash -c 'grep -qx "origen=" "$0" && [ ! -s "$1" ]' "$SALIDA_VERDE" "$API/peticiones.log"

# A push to main of a NEW commit with the very tree develop checked (a develop→main merge commit:
# web 0ac8056 = develop bd7efe2, 09-12-2026) reuses develop's green by tree (bin/verde-de-develop.mjs,
# step 2), against the same fake GitHub API. The main commit is $S, its tree $ARBOL; develop's commit is
# $D. The tree must be what develop's «completo» says in its log. And «con base» skipped on develop
# (it reused its PR's green) only counts through the pointer in «completo»'s log, checked for real.
D="$(printf 'd0%.0s' $(seq 1 20))"
corrida_dev() { # $1 id, $2 tree of its head commit[, $3 sha, $4 event, $5 branch]
  printf "{id: %s, head_sha: '%s', head_branch: '%s', event: '%s', status: 'completed', conclusion: 'success', head_commit: {id: '%s', tree_id: '%s'}, html_url: 'https://github.com/unho-hq/prueba/actions/runs/%s'}" \
    "$1" "${3:-$D}" "${5:-develop}" "${4:-push}" "${3:-$D}" "$2" "$1"
}
dev_api() { # $1 = develop's runs (JS array), $2 = the runs' jobs (JS object), $3 = logs (JS object)
  rutas_pr "{
    '$R/branches/develop': [200, {name: 'develop'}],
    '$R/git/commits/$S': [200, {sha: '$S', tree: {sha: '$ARBOL'}}],
    '$R/actions/workflows/ci.yml/runs': [200, {workflow_runs: $1}],
    ...Object.fromEntries(Object.entries($2).map(([k, v]) => ['$R' + k, [200, {jobs: v}]])),
    ...Object.fromEntries(Object.entries($3).map(([k, v]) => ['$R/actions/jobs/' + k + '/logs', [${CODIGO_LOGS:-200}, v]])),
  }"
}
COMPLETO_DEV="{id: 401, name: 'check / completo', conclusion: 'success'}"
BASE_DEV="{id: 402, name: 'check / con base', conclusion: 'success'}"
BASE_SALTADA="{id: 402, name: 'check / con base', conclusion: 'skipped'}"
# «completo» of a develop run that reused its PR's «con base»: the pointer first (the script runs
# before the checkout), then the tree.
con_puntero() { printf '2026-12-09T10:00:00.0Z unho-ci-base-de=%s\n%s' "$2" "$(registro_de "$1")"; } # $1 tree, $2 run
por_arbol() { grep -qx "origen=" "$SALIDA_VERDE" && grep -qx "origen_arbol=https://github.com/unho-hq/prueba/actions/runs/$1" "$SALIDA_VERDE" && grep -qx "ejecucion=$1" "$SALIDA_VERDE"; }

dev_api "[$(corrida_dev 31 "$ARBOL")]" "{'/actions/runs/31/jobs': [$COMPLETO_DEV]}" "{401: \`$(registro_de "$ARBOL")\`}"
espera 0 "verde por árbol: otro commit de develop con el mismo código pasó el completo" verde
comprueba "da origen_arbol= (no origen=) con esa ejecución" por_arbol 31
comprueba "el resumen dice que es el mismo código y que corren los integrados" bash -c 'grep -q "Verde de develop (el mismo código), no se repite" "$0" && grep -q "solo corren los checks integrados" "$0" && grep -q "actions/runs/31" "$0"' "$RESUMEN"
comprueba "pregunta por el árbol del commit, las de develop en verde y el registro del completo" bash -c 'grep -q "^GET /repos/unho-hq/prueba/git/commits/$1 Bearer token-de-prueba$" "$0" && grep -q "^GET /repos/unho-hq/prueba/actions/workflows/ci.yml/runs?branch=develop&status=success&per_page=50 " "$0" && grep -q "^GET /repos/unho-hq/prueba/actions/jobs/401/logs " "$0"' "$API/peticiones.log" "$S"
dev_api "[$(corrida_dev 31 "$ARBOL"), $(corrida_dev 33 "$ARBOL")]" "{'/actions/runs/31/jobs': [$COMPLETO_DEV], '/actions/runs/33/jobs': [$COMPLETO_DEV]}" "{401: \`$(registro_de "$ARBOL")\`}"
espera 0 "verde por árbol: dos de develop con ese código" verde
comprueba "se queda con la más nueva" por_arbol 33
dev_api "[$(corrida_dev 31 "$ARBOL"), $(corrida_dev 11 "$ARBOL" "$S")]" "{'/actions/runs/31/jobs': [$COMPLETO_DEV], '/actions/runs/11/jobs': [$COMPLETO_DEV]}" "{401: \`$(registro_de "$ARBOL")\`}"
espera 0 "verde por árbol: si el mismo commit también pasó en develop, gana el mismo commit" verde
comprueba "da origen= (nada se repite) y no mira registros" bash -c 'grep -qx "origen=https://github.com/unho-hq/prueba/actions/runs/11" "$0" && grep -qx "origen_arbol=" "$0" && ! grep -q "/logs " "$1"' "$SALIDA_VERDE" "$API/peticiones.log"

dev_api "[$(corrida_dev 31 "$ARBOL")]" "{'/actions/runs/31/jobs': [$COMPLETO_DEV]}" "{401: \`$(registro_de "$OTRO_ARBOL")\`}"
espera 0 "verde por árbol: el registro del completo dice otro árbol" verde
comprueba "no reutiliza" entero
dev_api "[$(corrida_dev 31 "$ARBOL")]" "{'/actions/runs/31/jobs': [$COMPLETO_DEV]}" "{401: \`$(registro_de "$OTRO_ARBOL")$(registro_de "$ARBOL")\`}"
espera 0 "verde por árbol: solo cuenta la primera línea del árbol" verde
comprueba "no reutiliza" entero
dev_api "[$(corrida_dev 31 "$ARBOL")]" "{'/actions/runs/31/jobs': [$COMPLETO_DEV]}" "{401: '2026-12-09T10:00:05.0Z ✓ Todo en verde.'}"
espera 0 "verde por árbol: un CI de develop anterior a 1.12.0 (su registro no dice el árbol)" verde
comprueba "no reutiliza, y dice por qué" bash -c 'grep -qx "origen=" "$0" && grep -qx "origen_arbol=" "$0" && grep -q "CI anterior a 1.12.0" "$1"' "$SALIDA_VERDE" "$RESUMEN"
dev_api "[$(corrida_dev 31 "$OTRO_ARBOL")]" "{'/actions/runs/31/jobs': [$COMPLETO_DEV]}" "{401: \`$(registro_de "$ARBOL")\`}"
espera 0 "verde por árbol: develop en verde, pero de otro código" verde
comprueba "no reutiliza ni lee su registro, y dice por qué" bash -c 'grep -qx "origen_arbol=" "$0" && ! grep -q "/logs " "$1" && grep -q "ni ningún otro commit de \`develop\` con el mismo código" "$2"' "$SALIDA_VERDE" "$API/peticiones.log" "$RESUMEN"
dev_api "[$(corrida_dev 31 "$ARBOL")]" "{'/actions/runs/31/jobs': [{id: 401, name: 'check / completo', conclusion: 'failure'}]}" "{401: \`$(registro_de "$ARBOL")\`}"
espera 0 "verde por árbol: el completo de develop en rojo" verde
comprueba "no reutiliza, y dice por qué" bash -c 'grep -qx "origen_arbol=" "$0" && grep -q "no tiene en verde el trabajo «completo»" "$1"' "$SALIDA_VERDE" "$RESUMEN"
for caso in "pull_request develop|un pull request" "push main|una ejecución de main"; do
  read -r evento rama <<<"${caso%%|*}"
  dev_api "[$(corrida_dev 31 "$ARBOL" "$D" "$evento" "$rama")]" "{'/actions/runs/31/jobs': [$COMPLETO_DEV]}" "{401: \`$(registro_de "$ARBOL")\`}"
  espera 0 "verde por árbol: ${caso#*|} con el mismo código no cuenta" verde
  comprueba "  no reutiliza" entero
done
CODIGO_LOGS=403 dev_api "[$(corrida_dev 31 "$ARBOL")]" "{'/actions/runs/31/jobs': [$COMPLETO_DEV]}" "{401: \`$(registro_de "$ARBOL")\`}"
espera 0 "verde por árbol: sin poder leer el registro (403) no falla" verde
comprueba "se corre entero y dice qué añadir" bash -c 'grep -qx "origen_arbol=" "$0" && grep -q "añade \`actions: read\`" "$1"' "$SALIDA_VERDE" "$RESUMEN"
# Any failure while looking by tree runs the check entirely (exit 0, empty outputs), never a red job.
CODIGO_LOGS=500 dev_api "[$(corrida_dev 31 "$ARBOL")]" "{'/actions/runs/31/jobs': [$COMPLETO_DEV]}" "{401: \`$(registro_de "$ARBOL")\`}"
espera 0 "verde por árbol: GitHub falla (500) al bajar el registro" verde
comprueba "se corre entero" bash -c 'grep -qx "origen=" "$0" && grep -qx "origen_arbol=" "$0" && ! grep -q "^ejecucion=" "$0"' "$SALIDA_VERDE"
rutas_pr "{
  '$R/branches/develop': [200, {name: 'develop'}],
  '$R/git/commits/$S': [200, {sha: '$S', tree: {sha: '$ARBOL'}}],
  '$R/actions/workflows/ci.yml/runs': [200, {workflow_runs: [$(corrida_dev 31 "$ARBOL")]}],
  '$R/actions/runs/31/jobs': [500, {message: 'Server Error'}],
}"
espera 0 "verde por árbol: GitHub falla (500) al leer los trabajos" verde
comprueba "se corre entero" bash -c 'grep -qx "origen_arbol=" "$0" && ! grep -q "^ejecucion=" "$0"' "$SALIDA_VERDE"
rutas_pr "{
  '$R/branches/develop': [200, {name: 'develop'}],
  '$R/git/commits/$S': [200, {sha: '$S', tree: {sha: '$ARBOL'}}],
  '$R/actions/workflows/ci.yml/runs': [200, '<html>no es JSON</html>'],
}"
espera 0 "verde por árbol: una respuesta que no es JSON" verde
comprueba "se corre entero y dice por qué" bash -c 'grep -qx "origen_arbol=" "$0" && grep -q "no se ha podido mirar" "$1"' "$SALIDA_VERDE" "$RESUMEN"
rutas_pr "{
  '$R/branches/develop': [200, {name: 'develop'}],
  '$R/git/commits/$S': [200, null],
  '$R/actions/workflows/ci.yml/runs': [200, {workflow_runs: []}],
}"
espera 0 "verde por árbol: GitHub no dice el árbol del commit" verde
comprueba "se corre entero" bash -c 'grep -qx "origen_arbol=" "$0" && ! grep -q "^ejecucion=" "$0"' "$SALIDA_VERDE"

# With «con base».
dev_api "[$(corrida_dev 31 "$ARBOL")]" "{'/actions/runs/31/jobs': [$COMPLETO_DEV, $BASE_DEV]}" "{401: \`$(registro_de "$ARBOL")\`}"
espera 0 "verde por árbol: con base, y develop pasó los dos" verde POSTGRES=true
comprueba "reutiliza" por_arbol 31
dev_api "[$(corrida_dev 31 "$ARBOL")]" "{'/actions/runs/31/jobs': [$COMPLETO_DEV, {id: 402, name: 'check / con base', conclusion: 'failure'}]}" "{401: \`$(registro_de "$ARBOL")\`}"
espera 0 "verde por árbol: con base en rojo en develop" verde POSTGRES=true
comprueba "no reutiliza" entero
dev_api "[$(corrida_dev 31 "$ARBOL")]" "{'/actions/runs/31/jobs': [$COMPLETO_DEV, $BASE_SALTADA], '/actions/runs/21/jobs': [$RAPIDO, $BASE_PR]}" \
  "{401: \`$(con_puntero "$ARBOL" 21)\`, 302: \`$(registro_de "$ARBOL")\`}"
espera 0 "verde por árbol: «con base» saltado en develop porque ya pasó en su PR, sobre este código" verde POSTGRES=true
comprueba "reutiliza, tras mirar el «con base» del PR y su registro" bash -c 'grep -qx "origen_arbol=https://github.com/unho-hq/prueba/actions/runs/31" "$0" && grep -q "^GET /repos/unho-hq/prueba/actions/runs/21/jobs" "$1" && grep -q "^GET /repos/unho-hq/prueba/actions/jobs/302/logs " "$1"' "$SALIDA_VERDE" "$API/peticiones.log"
dev_api "[$(corrida_dev 31 "$ARBOL")]" "{'/actions/runs/31/jobs': [$COMPLETO_DEV, $BASE_SALTADA], '/actions/runs/21/jobs': [$RAPIDO, $BASE_PR]}" \
  "{401: \`$(con_puntero "$ARBOL" 21)\`, 302: \`$(registro_de "$OTRO_ARBOL")\`}"
espera 0 "verde por árbol: el «con base» del PR al que apunta probó otro código" verde POSTGRES=true
comprueba "no reutiliza" entero
dev_api "[$(corrida_dev 31 "$ARBOL")]" "{'/actions/runs/31/jobs': [$COMPLETO_DEV, $BASE_SALTADA], '/actions/runs/21/jobs': [$RAPIDO, {id: 302, name: 'check / con base', conclusion: 'failure'}]}" \
  "{401: \`$(con_puntero "$ARBOL" 21)\`, 302: \`$(registro_de "$ARBOL")\`}"
espera 0 "verde por árbol: el «con base» del PR al que apunta está en rojo" verde POSTGRES=true
comprueba "no reutiliza" entero
dev_api "[$(corrida_dev 31 "$ARBOL")]" "{'/actions/runs/31/jobs': [$COMPLETO_DEV, $BASE_SALTADA], '/actions/runs/21/jobs': [$RAPIDO, $BASE_PR]}" \
  "{401: \`$(registro_de "$ARBOL")\`, 302: \`$(registro_de "$ARBOL")\`}"
espera 0 "verde por árbol: «con base» saltado en develop sin puntero (repo sin base en develop)" verde POSTGRES=true
comprueba "no reutiliza" entero
dev_api "[$(corrida_dev 31 "$ARBOL")]" "{'/actions/runs/31/jobs': [$COMPLETO_DEV, $BASE_SALTADA], '/actions/runs/21/jobs': [$RAPIDO, {id: 302, name: 'check / con base', conclusion: 'skipped'}]}" \
  "{401: \`$(con_puntero "$ARBOL" 21)\`, 302: \`$(registro_de "$ARBOL")\`}"
espera 0 "verde por árbol: el puntero lleva a otro «con base» saltado (nunca en cadena)" verde POSTGRES=true
comprueba "no reutiliza" entero
# The same pointer on the fast path (this very commit): hub's usual case once develop skips «con base».
dev_api "[$(corrida_dev 11 "$ARBOL" "$S")]" "{'/actions/runs/11/jobs': [$COMPLETO_DEV, $BASE_SALTADA], '/actions/runs/21/jobs': [$RAPIDO, $BASE_PR]}" \
  "{401: \`$(con_puntero "$ARBOL" 21)\`, 302: \`$(registro_de "$ARBOL")\`}"
espera 0 "verde: el mismo commit, con «con base» saltado en develop porque ya pasó en su PR" verde POSTGRES=true
comprueba "reutiliza (origen=), tras mirar el «con base» del PR" bash -c 'grep -qx "origen=https://github.com/unho-hq/prueba/actions/runs/11" "$0" && grep -q "^GET /repos/unho-hq/prueba/actions/jobs/302/logs " "$1" && grep -q "«con base» sale como «saltado»" "$2"' "$SALIDA_VERDE" "$API/peticiones.log" "$RESUMEN"

# check.yml uses them only to skip work, never to turn red into green: on a push to main the whole
# check (develop's green), on a push to develop only rapido.* and «con base» (the PR's green).
CHECK_YML="$RAIZ/.github/workflows/check.yml"
comprueba "check.yml no pide permisos (hereda los del ci.yml que lo llama)" bash -c '! grep -q "^permissions:" "$0" && ! grep -q "^    permissions:" "$0"' "$CHECK_YML"
comprueba "solo mira develop en un push a main, y se puede apagar" test "$(grep -c "if: github.event_name == 'push' && github.ref == 'refs/heads/main' && inputs.reutilizar" "$CHECK_YML")" = 1
comprueba "solo mira el PR en un push a develop, y se puede apagar" test "$(grep -c "if: github.event_name == 'push' && github.ref == 'refs/heads/develop' && inputs.reutilizar" "$CHECK_YML")" = 1
comprueba "buscar un verde nunca pone el CI en rojo: los 5 pasos que lo buscan siguen si fallan" bash -c '[ "$(grep -c "^        continue-on-error: true$" "$0")" = 5 ] && [ "$(grep -A3 "inputs.reutilizar$" "$0" | grep -c "continue-on-error: true")" = 5 ]' "$CHECK_YML"
comprueba "los scripts se bajan para main y develop" test "$(grep -c "if: github.event_name == 'push' && (github.ref == 'refs/heads/main' || github.ref == 'refs/heads/develop') && inputs.reutilizar" "$CHECK_YML")" = 3
comprueba "el check solo se salta con un origen" bash -c 'grep -q "^        if: steps.verde.outputs.origen == .*$" "$0" && [ "$(grep -c "if: steps.verde.outputs.origen == ..\( &&\|$\)" "$0")" = 7 ]' "$CHECK_YML"
comprueba "«con base» solo se salta entero cuando el check encontró su verde (y sin pasos a medias)" bash -c 'grep -qx "    if: inputs.postgres && needs.check.outputs.base_hecha == .." "$0" && [ "$(grep -c "base_hecha" "$0")" = 2 ] && ! grep -q "Ya en verde" "$0"' "$CHECK_YML"
comprueba "base_hecha viene de develop (mismo commit o mismo árbol) o del PR" grep -qF "base_hecha: \${{ steps.verde.outputs.origen || steps.verde.outputs.origen_arbol || steps.pr.outputs.origen }}" "$CHECK_YML"
comprueba "con el verde del PR corre --sin-rapido; si no, el completo" grep -q "run: bash ./check.sh \${{ github.event_name == 'pull_request' && '--rapido' || (steps.pr.outputs.origen != '' && '--sin-rapido' || '') }}" "$CHECK_YML"
comprueba "con el verde de develop del mismo árbol: solo los integrados, de esta versión del CI y sin instalar nada" bash -c '[ "$(grep -c "if: steps.verde.outputs.origen == .. && steps.verde.outputs.origen_arbol == .. && (steps.pr.outputs.origen == .. || steps.arbol.outputs.completo == .si.) && hashFiles(" "$0")" = 3 ] && grep -qx "        if: steps.verde.outputs.origen == .. && steps.verde.outputs.origen_arbol == .." "$0" && grep -A5 "name: checks integrados" "$0" | grep -q "if: steps.verde.outputs.origen == .. && steps.verde.outputs.origen_arbol != ..$" && grep -qF "run: bash \"\$RUNNER_TEMP/unho-ci/bin/check\" --solo-integrados" "$0"' "$CHECK_YML"
comprueba "los dos trabajos escriben su árbol justo tras su checkout" bash -c '[ "$(grep -c "echo \"unho-ci-arbol=\$(git rev-parse '"'"'HEAD^{tree}'"'"')\"" "$0")" = 2 ] && [ "$(grep -A4 "uses: actions/checkout@v5$" "$0" | grep -c "name: Árbol probado")" = 2 ]' "$CHECK_YML"
comprueba "check.yml e imagen.yml bajan los scripts de la versión que se les da (de serie, v1)" bash -c 'for f in "$0" "$1"; do grep -q "^          ref: \${{ inputs.version }}$" "$f" && grep -A3 "^      version:$" "$f" | grep -q "default: v1$" && ! grep -q "^          ref: v1$" "$f" || exit 1; done' "$CHECK_YML" "$IMAGEN_YML"
comprueba "la plantilla de ci.yml da actions: read y pull-requests: read" bash -c 'grep -q "^  contents: read$" "$0" && grep -q "^  actions: read$" "$0" && grep -q "^  pull-requests: read$" "$0"' "$RAIZ/plantilla/ci.yml"

# Every ${{ … }} is still whole once YAML has read the file (v1.12.0: a « #» cut one and no app's CI
# could start). Needs PyYAML (GitHub's machines have it); without it, skipped.
PY_YAML=""
for p in python3 python; do
  if "$p" -c "import yaml" >/dev/null 2>&1; then PY_YAML=$p; break; fi
done
if [ -n "$PY_YAML" ]; then
  espera 0 "ninguna expresión \${{ }} de los workflows queda cortada por el YAML" "$PY_YAML" "$RAIZ/tests/expresiones_yaml.py" "$RAIZ"/.github/workflows/*.yml "$RAIZ"/plantilla/*.yml
  printf 'on: push\njobs:\n  a:\n    outputs:\n      x: ${{ format('"'"'el PR #{0}'"'"', 1) }}\n' >"$TMP/cortada.yml"
  espera 1 "una expresión cortada por « #» se detecta" "$PY_YAML" "$RAIZ/tests/expresiones_yaml.py" "$TMP/cortada.yml"
  printf 'on: push\njobs:\n  a:\n    outputs:\n      x: "${{ format('"'"'el PR #{0}'"'"', 1) }}"\n' >"$TMP/entera.yml"
  espera 0 "entre comillas dobles, la misma expresión está entera" "$PY_YAML" "$RAIZ/tests/expresiones_yaml.py" "$TMP/entera.yml"
else
  echo "# sin PyYAML en esta máquina: se salta la prueba de las expresiones (corre en el CI de este repo)"
fi

echo "1..$n"
if [ "$fallos" -gt 0 ]; then
  echo "# $fallos fallos"
  exit 1
fi
echo "# todo en verde"

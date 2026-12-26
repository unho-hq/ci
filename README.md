# ci

El CI común del ecosistema Unho (§12.6 del mapa). Todos los repos pasan los mismos checks, con el mismo `./check.sh`, en tu máquina y en el runner `pop-os`.

## Dos velocidades

| | Rápido (`./check.sh --rapido`) | Completo (`./check.sh`) |
|---|---|---|
| Cuándo | En cada PR | Tras fusionar, sobre `develop` y `main`, en segundo plano |
| Qué | Los checks integrados + los `rapido.*` del repo | Todo lo anterior + los `completo.*` (build, e2e, migraciones…) |
| Frena | El merge (y con él el despliegue en desarrollo) | **Solo el paso a producción** |

Los checks corren **en paralelo**; un push nuevo a la misma rama cancela la ejecución vieja.

**Llevar a producción no repite el completo (desde v1.10.0).** Ops lleva `develop` a producción poniendo `main` en ese mismo commit, que ya pasó el completo (y «con base», si lo usa) en `develop`. En un push a `main`, el primer paso (`bin/verde-de-develop.mjs`) busca con el token del propio workflow una ejecución del mismo `ci.yml`, en `develop`, de ese commit, por push o lanzada a mano (nunca un PR: ese es el rápido), en verde y con el trabajo «completo» (y «con base») en verde. Si la encuentra, «completo» acaba en verde en segundos sin volver a correr, y su resumen dice **«✓ Verde de develop, no se repite»** con el enlace a esa ejecución. Si no hay, no está en verde o no se puede leer, corre entero como siempre y el resumen dice por qué. Nunca convierte un rojo en verde: solo pasa el verde de `develop`. Para correrlo siempre: `with: { reutilizar: false }`.

**El mismo código con otro commit (desde v1.12.2).** Si `develop` pasa a `main` con un PR fusionado con *merge commit*, `main` recibe un commit nuevo con exactamente el árbol de git que ya probó `develop` (web, 09-12-2026: `main` 0ac8056 = `develop` bd7efe2, árbol cd93950). Antes se corría entero. Ahora, si no hay verde del mismo commit (que sigue siendo lo primero y lo más rápido), `verde-de-develop.mjs` busca la ejecución en verde más nueva de `develop` (de las 50 últimas en verde, hasta 5 con ese árbol) cuyo trabajo «completo» **dice en su registro que probó ese mismo árbol** (`unho-ci-arbol=…`, la primera línea, como en el PR). El código es el mismo, pero el commit no, así que en `main` corren solo los checks integrados (`check --solo-integrados`, de la misma versión del CI que el workflow, sin instalar nada): `autoria` mira también el commit de fusión. Su resumen dice **«✓ Verde de develop (el mismo código), no se repite»**. Si el registro no dice el árbol (CI anterior a 1.12.0) o dice otro, corre entero y lo dice.

**En un PR, cada subida cancela la imagen de la anterior (desde v1.12.4).** En `develop` y `main` no se cancela ninguna: cada commit tiene la suya, porque Ops la pone por su digest.

**Buscar un verde nunca pone el CI en rojo (desde v1.12.3).** Lo que falle al preguntar a GitHub (un 403, un 500, sin red, más de 30 s, una respuesta que no es JSON) ya hacía correr el check entero. Desde la 1.12.3 también los pasos que lo buscan llevan `continue-on-error`: bajar `unho-hq/ci`, `setup-node`, copiar los scripts y los dos scripts. Si uno falla (node muere, no se puede escribir la salida…), sus salidas quedan vacías y corre el check entero. `origen` solo se escribe después de comprobar el verde, así que un fallo nunca convierte un rojo en verde.

**«con base» ya no espera a un runner para decir «ya en verde» (desde v1.12.2).** Cuando el trabajo «completo» encuentra el verde (de `develop` en `main`, del PR en `develop`), el trabajo «con base» no corre: sale como **«saltado»** y no ocupa ningún runner (antes se ponía en cola, hasta ~15 min en hub, para escribir un aviso de 7 s). La decisión la toma «completo», que corre igual, así que no hace falta otra máquina. «Saltado» cuenta como pasado: la ejecución sale en verde, Ops cuenta `skipped` como verde (`consola/backend/src/servicios/github.ts`) y los repos privados del plan gratuito no tienen protección de ramas ni checks obligatorios (la API contesta 403), así que nada frena un merge. Si algún día se hace obligatorio «check / con base», GitHub también cuenta un trabajo saltado como pasado.

Para que `main` sepa luego que ese «con base» saltado de `develop` estaba en verde, `verde-del-pr.mjs` deja en el registro de «completo» `unho-ci-base-de=<ejecución del PR>`. Es solo un puntero: `verde-de-develop.mjs` mira esa ejecución y solo lo acepta si su «con base» está en verde y su registro dice el mismo árbol. Sin puntero, o si no cuadra, corre entero.

**Fusionar un PR no repite su rápido (desde v1.12.0).** Tras un merge squash, el commit nuevo de `develop` suele ser exactamente el código que ya pasó el rápido (y «con base») en su PR. En un push a `develop`, el paso `bin/verde-del-pr.mjs` busca con el token del workflow:

1. el PR fusionado en `develop` cuyo commit de fusión es este (`GET /commits/{sha}/pulls`);
2. el árbol de git de este commit;
3. las ejecuciones en verde del mismo `ci.yml` para la cabeza de ese PR, la más nueva primero;
4. en ellas, el trabajo «rápido» (y «con base») en verde **cuyo registro dice que probó ese mismo árbol**.

Por qué el registro: el CI de un PR no corre sobre la rama, sino sobre la fusión de prueba que hace GitHub con `develop` en ese momento. Así que «la cabeza del PR tiene el mismo árbol» no basta. Desde v1.12.0 cada trabajo escribe en su registro `unho-ci-arbol=<árbol>`, en un paso justo después del checkout y antes de que corra nada del repo. Solo cuenta la primera línea de cada registro.

Si lo encuentra:

- «completo» corre solo los checks integrados y los `completo.*` (`./check.sh --sin-rapido`). Los integrados siguen: `autoria` mira el commit nuevo, no solo el código.
- «con base» no corre: sale como «saltado» (desde v1.12.2; antes acababa en verde en segundos, tras esperar a un runner).
- «completo» dice **«✓ Verde del PR #N, no se repite»** con el enlace.

Corre entero, como antes, si:

- es un push directo o lo subió «Actualizar @unho»;
- `develop` cambió entre el CI del PR y la fusión;
- el CI del PR es anterior a 1.12.0 (su registro no dice el árbol);
- faltan permisos o GitHub no contesta.

En todos esos casos el resumen dice por qué. Nunca convierte un rojo en verde. `reutilizar: false` también lo apaga.

**Permisos.** Para leer las ejecuciones y sus registros, el `ci.yml` del repo tiene que dar **`actions: read`**; para encontrar el PR de un commit, **`pull-requests: read`** (además de `contents: read`; la plantilla ya los trae). `check.yml` no pide permisos a propósito: un workflow reutilizable no puede pedir más de lo que le da quien lo llama (el CI ni arrancaría), así que hereda los del `ci.yml`. Sin ellos, todo sigue como antes y el resumen dice qué añadir. Las librerías (sin `develop`) corren entero sin más.

**Códigos de salida:** 0 todo verde · 1 el código tiene algo que arreglar · 2 el CI está mal montado.

## Checks integrados (`checks/`)

| Check | Falla si… |
|---|---|
| `sin-bom` | Un fichero de texto empieza con BOM o tiene caracteres de control (dice cuál y en qué línea). Los binarios se saltan sin lista de extensiones: los que `.gitattributes` marca `binary` (o `-diff`), los que tienen un byte nulo en sus primeros 8000 bytes (la regla de git: `.wav`, `.png`, `.gz`, fuentes…) y los que no son UTF-8 (`.pdf`). Un solo proceso para todo el repo: menos de 1 s |
| `sin-secretos` | Hay un `.env`, una clave o un certificado en git; un token con forma de secreto en el código (un ejemplo falso se marca con `unho-ci: ignorar`); o material de la referencia |
| `env-example` | Un `.env.example` tiene valores |
| `autoria` | Un commit de la rama nombra a Claude como autor |
| `unho-yaml` | `unho.yaml` no tiene `version`, `app`, `nombre`, `ambito`, `tipo` válidos |

## Cómo lo usa un repo

Copia los tres ficheros de `plantilla/` (la plantilla de apps ya los trae):

- `check.sh` en la raíz: **no se toca**. Baja este repo en la versión que diga `check.conf` (la tag `v1`, que se mueve con los arreglos) y lo guarda en `~/.cache/unho-ci/`. Sin red, usa la copia.
- `check.conf`: qué checks y qué comandos tiene ese repo.
- `.github/workflows/ci.yml`: llama a `.github/workflows/check.yml@v1` de aquí, que corre en `pop-os`.

```
version = v1
integrados = sin-bom sin-secretos env-example autoria unho-yaml
rapido.pruebas = pnpm test
completo.build = pnpm build
```

Para probar un cambio de este repo en otro sin publicarlo: `UNHO_CI_LOCAL=C:/Dev/unho-hq/ci ./check.sh`.

## Pruebas con base (Postgres en el CI)

Las pruebas que necesitan Postgres leen `PRUEBAS_PG_URL` (o, en tu PC, `~/.unho/pg-dev.url`) y sin ella se saltan. En el CI no hay ninguna de las dos, así que se saltaban: un PR podía ponerse verde sin pasarlas. Ahora un repo puede pedir un **trabajo aparte, «con base»**, apagado de serie:

- Corre en `pop-os` **después** de que el rápido (o el completo) esté en verde, así que el rápido no tarda más.
- Arranca un **Postgres 17 de usar y tirar** solo para ese trabajo (`bin/postgres-ci`): contenedor `unho-ci-pg-<run>-<intento>` con la etiqueta `unho.ci=postgres`, un puerto libre de `127.0.0.1` que elige Docker, los datos en memoria (`tmpfs`, sin volumen), una clave al azar que solo vive en esa ejecución.
- Corre los comandos `base.<nombre>` de `check.conf` con `PRUEBAS_PG_URL` apuntándole (`./check.sh --base`).
- Lo **borra siempre** al acabar: al salir `check.sh` (también si falla o se cancela) y otra vez en un último paso `if: always()`. Si el runner muriera a medias, el contenedor se para y se borra solo a las 2 h.
- Nunca toca otros contenedores, redes ni el demonio de Docker: solo el contenedor que crea, y antes de borrar comprueba su nombre y su etiqueta.

**Encenderlo en un repo** (cuando la tag `v1` ya traiga esto; antes, el workflow no conoce la entrada y el CI del repo falla):

```diff
 # .github/workflows/ci.yml
 jobs:
   check:
     uses: unho-hq/ci/.github/workflows/check.yml@v1
+    with:
+      postgres: true
```

```diff
 # check.conf
+base.pruebas = npm test
```

Lo que se salta sin base sigue saltándose en el rápido; en «con base» corre todo (en `hub` y `core`, `npm test` entero). Sale como un check propio, «check / con base», para poder hacerlo obligatorio más adelante. Los repos que no lo piden lo ven como «saltado» y no cambia nada más.

En tu PC: `./check.sh --base` usa tu `PRUEBAS_PG_URL` o `~/.unho/pg-dev.url`; con Docker, `UNHO_CI_POSTGRES=docker ./check.sh --base` se monta su propio Postgres y lo borra al acabar.

Si el repo no usa el workflow reutilizable (Ops, `consola.yml`), basta un paso más en su propio trabajo:

```yaml
      - name: con base
        env:
          UNHO_CI_POSTGRES: docker
          UNHO_CI_PG_NOMBRE: unho-ci-pg-${{ github.run_id }}-${{ github.run_attempt }}
        run: bash ./check.sh --base
```

## Las apps se ponen al día solas (`@unho/*`)

`plantilla/actualizar-unho.yml` va en cada app como `.github/workflows/actualizar-unho.yml`. Cada hora (y cuando quieras desde Actions › «Actualizar @unho» › Run workflow) corre en `pop-os`:

1. `bin/actualizar-unho.mjs` mira en el registro de casa si hay una `@unho/core` o `@unho/ui` más nueva **de la misma versión mayor** (la promesa de la 1.x: nada rompe). Una 2.0 no se aplica nunca sola: solo avisa.
2. Si la hay: cambia `package.json` y el lock, y pasa el **CI completo**.
3. Todo verde → commit `chore(deps): update @unho/ui to 1.1.0` directo a la rama principal del repo (`develop` en las apps, que va a desarrollo; `main` en las librerías) y, si es una app, **lanza su CI sobre ese commit** y construye su imagen. CI completo en rojo → no toca nada; deja la rama `unho/actualizar` con el cambio y el workflow en rojo.
4. Si la rama avanzó mientras el trabajo esperaba a `pop-os` (el push no entra), `bin/subir-con-reintento` trae la rama, pone el cambio encima (rebase: solo cambian `package.json` y el lock) y vuelve a subir, hasta 3 veces. Si el rebase choca (por ejemplo, alguien ya puso al día @unho), no sube nada, no deja rama y acaba en verde con «La rama ya cambió y no se pudo rebasar; la próxima vuelta lo intentará de nuevo». Si tras el rebase no queda nada que subir, acaba sin más. La puerta sigue siendo honesta: el CI completo de aquí pasó sobre la rama de antes, así que el CI del repo vuelve a correr sobre el commit subido de verdad (abajo) y Ops solo lleva a producción commits con el CI en verde; la imagen es la de ese commit.

GitHub (plan gratuito) no deja que los workflows abran PR en la organización, así que la puerta es el CI completo antes de subir, en lugar del CI de un PR. Ningún token extra: solo el del propio workflow.

**Por qué lanza el CI.** Un push hecho con el token del workflow no arranca ningún otro workflow (regla de GitHub), así que el commit subido se quedaba sin ninguna ejecución de CI y Ops se negaba a llevarlo a producción («Ese commit de develop no tiene CI»). Ahora `bin/lanzar-ci` lanza el `ci.yml` del repo en esa rama con `workflow_dispatch` (el único evento que ese token sí puede arrancar): es un CI de verdad, con los mismos trabajos que un push (el completo y, si lo tiene, «con base»), nunca un verde inventado. Antes mira que la rama siga en ese commit: si alguien subió algo mientras tanto, ese commit nuevo ya lleva su CI y no lanza nada. Si no puede lanzarlo, el workflow sigue en verde y su resumen dice qué le falta al repo.

Lo que necesita cada app (ya está en `plantilla/`):

- `.github/workflows/actualizar-unho.yml` con `permissions: { contents: write, actions: write }`. Un workflow reutilizable no puede tener más permisos que quien lo llama: sin `actions: write`, «Actualizar @unho» ni arranca.
- `.github/workflows/ci.yml` con `workflow_dispatch:` en `on:`.
- Si su CI no es `ci.yml` (Ops: `consola.yml`), se dice en la llamada: `with: { ci: consola.yml }`.

## La imagen de cada app

`plantilla/imagen.yml` va en cada app como `.github/workflows/imagen.yml`. En cada push a `develop` (desarrollo) y a `main` (producción) construye la imagen en `pop-os` (`Dockerfile` de la app) y la sube al registro de casa (`127.0.0.1:5000`, en `pop-os`). El resumen del workflow dice la imagen por digest, que es lo que Ops despliega.

En cada pull request también se construye la imagen del commit de la rama, para las vistas previas de Ops. En Ops, desarrollo pone las de `develop` (o `main`) y producción solo las de `main`.

**Una imagen por rama y commit (`bin/subir-imagen`, desde v1.9.0).** Cada imagen lleva las etiquetas de Docker `unho.app`, `unho.commit` y `unho.rama` (la rama tal cual) y se sube con dos nombres:

| Etiqueta | Qué es | Quién la cambia |
|---|---|---|
| `<app>:<commit>-<rama>` (p. ej. `prueba:3f2a…-develop`, `prueba:3f2a…-feat-algo`) | La imagen de ese commit construida desde esa rama. Los caracteres que no caben en una etiqueta (`/`, espacios…) pasan a `-` y la rama se corta a 87 caracteres; la rama exacta está en `unho.rama` | **Nadie**: se escribe una vez. Si ya está en el registro, el trabajo no construye nada y da esa imagen (volver a lanzarlo no cambia nada) |
| `<app>:<commit>` | La de siempre, la que lee Ops hoy | `main` siempre (Ops busca ahí la de `main` del commit que lleva a producción); `develop` salvo que ya exista `<commit>-main`; un PR solo si el commit aún no tenía imagen |

**Por qué.** Al llevar develop a producción, Ops pone `main` en el mismo commit de `develop`, y la imagen de `main` de ese commit pisaba la etiqueta `<commit>` que había dejado `develop`: la imagen de `develop` desaparecía de la lista de Ops («no está en el registro» al ponerla en desarrollo) y el vigía llevó desarrollo hacia atrás (07-12-2026). Ahora la de `develop` sigue en `<commit>-develop`; para que Ops la vea, Ops tiene que leer también las etiquetas `<commit>-<rama>` (hasta entonces Ops funciona igual que antes).

**`main` reutiliza la imagen de `develop` (desde v1.10.0).** Al llevar a producción, `main` es exactamente el commit que `develop` ya construyó y probó. Si en el registro está `<commit>-develop`, la imagen de `main` no se vuelve a construir: es

```dockerfile
FROM <registro>/<app>@<digest de la de develop>
LABEL unho.rama=main
```

Las mismas capas que corrieron en desarrollo, con `unho.app` y `unho.commit` como estaban, más esa etiqueta. Sigue siendo una imagen propia con `unho.rama=main`, subida con las mismas reglas (`<commit>-main` una vez, `<commit>` la de `main`), así que Ops la encuentra igual para producción. Antes de usarla mira que la de `develop` diga ser de esa app y ese commit, y que la nueva lleve bien sus tres etiquetas. Si falta la de `develop`, no se puede bajar o algo no cuadra, se construye entera como antes, y el resumen dice por qué. Para hacerlo siempre desde el `Dockerfile`: `with: { reutilizar: false }`.

Es seguro porque **nada del entorno se hornea al construir**: `subir-imagen` no pasa ningún `--build-arg`, los `Dockerfile` de las apps no tienen `ARG`, y el entorno y la versión (`APP_ENTORNO`, `APP_VERSION`) los pone Ops al arrancar. Una app que algún día hornee algo que dependa de la rama tiene que llamar al workflow con `reutilizar: false` (o, mejor, leerlo al arrancar).

**El mismo código no se construye dos veces (desde v1.12.0).** Cada imagen construida desde el `Dockerfile` lleva además la etiqueta `unho.arbol`: el árbol de git de lo que se construyó de verdad. En un PR es la fusión de prueba de GitHub, no solo la rama. Solo se pone si la carpeta de la app está limpia en git (nada cambiado, suelto ni ignorado). Así lo que entra en la construcción es exactamente ese árbol.

Tras un merge squash, el commit nuevo de `develop` suele tener el mismo árbol que la imagen de su PR. Entonces la imagen de `develop` es:

```dockerfile
FROM <registro>/<app>@<digest de la imagen con ese árbol>
LABEL unho.commit="<este commit>" unho.rama="<esta rama>"
```

Las mismas capas y el mismo `ENV`, con `unho.app` y `unho.arbol` como estaban, y su commit y su rama. Ops la ve como una imagen más de `develop`, con `<commit>-develop` y `<commit>` como siempre.

Cómo la busca:

- en esta máquina (`docker image ls` por `unho.app` y `unho.arbol`), porque todas las imágenes de la app se construyen en ella;
- tiene que estar en el registro con ese digest;
- y, una vez bajada, decir la misma app y el mismo árbol.

No usa la API de GitHub ni pide permisos: lo que la hace segura es el árbol, no de qué PR venga. Si no hay ninguna, no se baja o algo no cuadra, se construye entera y el registro del trabajo dice por qué. `reutilizar: false` también lo apaga. Vale para cualquier rama (también un PR que vuelve a un código ya construido); en `main` primero se mira la de `develop` del mismo commit, como antes.

En pop-os buscar en la lista de imágenes tarda unos 6 s (hay más de 1 100). Construir la de `develop` con caché tardaba 35–60 s, casi todo en el constructor antiguo de Docker buscando su caché (ver «Medidas» más abajo).

`actualizar-unho` construye la imagen del commit que sube con el mismo script. Ninguno de los dos borra nada del registro.

**Una subida a la vez por app y commit (desde v1.11.0).** «Mirar el registro, construir, subir» no es atómico: con dos runners en `pop-os`, dos trabajos del mismo commit a la vez (la imagen de `actualizar-unho` y la del CI que lanza, o `develop` y `main` de una promoción) construían y subían los dos, y pisaban `<commit>-<rama>` (que se escribe una vez) o se peleaban por `<commit>`. Ahora `subir-imagen` coge un cerrojo (`flock`) en `/tmp/unho-ci-imagen-<app>-<árbol>.lock` (desde v1.12.0 por árbol de git; `<commit>` si no se sabe el árbol), que comparten todos los runners de la máquina, antes de mirar el registro, y lo suelta al acabar (también si el trabajo muere). El segundo espera (lo dice en su registro y en el resumen), vuelve a mirar y da la imagen que ya está, sin construir. Por árbol, un `develop` que empieza mientras aún se construye la imagen de su PR la espera y la reutiliza. Si espera más de 25 minutos, falla sin construir nada. Sin `flock` en la máquina, construye igual y lo dice. Los ficheros del cerrojo no se borran (borrarlos abre otra carrera); son de 0 bytes y `/tmp` se vacía al reiniciar.

Por lo mismo, el `check` ya no hace `pnpm config set store-dir` (escribía el fichero de configuración global, compartido por todos los runners): el almacén de pnpm se da con la variable `npm_config_store_dir`.

**Un runner para las imágenes (desde v1.12.1).** El trabajo `imagen` corre en el runner que tenga la etiqueta de la variable de la organización `UNHO_CI_ETIQUETA_IMAGENES` (en `pop-os`, `imagenes`: el runner `pop-os-2`, que solo hace imágenes). Sin la variable corre donde siempre, en `pop-os`, así que nada se queda esperando a un runner que no existe; borrarla es la vuelta atrás. Los checks y `actualizar-unho` siguen en `pop-os`. El runner lo monta `unho-ops` (`roles/runner`, `runbooks/runners.md`).

**Sin atestaciones (desde v1.12.1).** Con BuildKit (`docker-buildx`) y el almacén de imágenes de containerd, `docker build` añade de serie una atestación de procedencia y la imagen sube como un índice (la imagen y una entrada «unknown/unknown»). Ops lee la rama, el commit y la fecha de la configuración de un solo manifiesto, así que `subir-imagen` pone `BUILDX_NO_DEFAULT_ATTESTATIONS=1`: con BuildKit o sin él, cada imagen es un solo manifiesto, como hoy. El CI de este repo lo comprueba con Docker de verdad.

Si la app no está en la raíz del repo (Ops vive en `consola/`), se le pasa la carpeta:

```yaml
jobs:
  imagen:
    uses: unho-hq/ci/.github/workflows/imagen.yml@v1
    with:
      directorio: consola
```

## Medidas (09-12-2026, últimas 10 ejecuciones por app)

Mediana / máximo, en segundos. «Cola» es lo que el trabajo espera a que el único runner de `pop-os` quede libre; «trabajo» es lo que tarda.

| App, push a `develop` | CI: cola + trabajo | «con base»: cola + trabajo | Imagen: cola + trabajo (construir y subir) | Imagen lista |
|---|---|---|---|---|
| hub | 70/400 + 21/27 | 93/635 + 40/48 | 31/437 + 59/68 (52/60) | 82 / 503 |
| personal | 102/820 + 15/17 | — | 85/1022 + 44/63 (37/55) | 130 / 1086 |
| web | 19/77 + 27/29 | — | 30/755 + 20/29 (13/21) | 59 / 785 |
| plantilla | 32/597 + 14/16 | — | 61/1125 + 30/63 (24/57) | 87 / 1189 |

- **La cola manda.** El trabajo de verdad no pasa de 70 s; las colas llegan a 17 min cuando sale una `@unho/ui` y todas las apps se ponen al día a la vez en un solo runner.
- **«Imagen» no espera al CI.** Los dos workflows arrancan con el mismo push; solo se esperan porque comparten runner.
- **Construir con caché tarda 35–60 s, y no debería.** `pop-os` usa el constructor antiguo de Docker: no está instalado `docker-buildx`, así que no hay BuildKit, ni caché de npm en el `Dockerfile` (`RUN --mount=type=cache`, que hoy rompería la construcción). Con todo en caché, el primer `COPY` tarda ~37 s: busca su capa entre más de 1 100 imágenes que nunca se borran. Los `Dockerfile` de las apps ya copian el lock antes que el código, así que no hay que tocarlos.
- **Ops pone la imagen** de 30 a 80 s después de que esté lista: el vigilante pasa cada 60 s, y luego copia, arranca y comprueba la salud.

## Este repo

Es **público**: así cualquier repo privado lo baja y llama a su workflow sin claves. No tiene secretos, solo los checks. Su propio CI corre en las máquinas de GitHub, nunca en `pop-os`.

- `bash tests/probar.sh`: 371 pruebas (364 donde no hay `flock`, como Git Bash en Windows) con repos de usar y tirar (las de Postgres y las de la imagen, con un `docker`, un `curl` y un registro falsos que apuntan cada llamada; las de «verde de develop» y «verde del PR», con un GitHub falso que apunta cada petición).
- Las expresiones `${{ }}` de los workflows siguen enteras tras leerlos como YAML (`tests/expresiones_yaml.py`, con PyYAML; sin él se salta). Un ` #` sin comillas empieza un comentario de YAML: en la 1.12.0 cortó una expresión de `check.yml` y el CI de ninguna app podía arrancar.
- El CI de este repo llama a `check.yml`, `imagen.yml` y `actualizar-unho.yml` con trabajos que nunca corren (`if: false`, nada va a `pop-os`): GitHub los lee igual al empezar, así que un workflow que no se puede leer hace fallar el CI del PR antes de mover la `v1`.
- El CI de este repo, además, arranca y borra un Postgres de verdad con Docker (en la máquina de GitHub) y comprueba que no queda ni contenedor ni volumen; y prueba en un workflow reutilizable (`prueba-etiqueta.yml`) la forma de `runs-on` de `imagen.yml` (etiqueta por variable con valor de reserva).
- Y construye y sube imágenes de `develop` y de `main` del mismo commit a un registro de verdad (`registry:2`, en la máquina de GitHub) con `bin/subir-imagen`, y comprueba que `main` no esconde la de `develop`, que la de `main` reutiliza las capas de la de `develop` con `unho.rama=main`, el mismo `unho.commit` y el mismo `ENV`, y que un commit que solo llega a `main` se construye entero. También, que tras un squash `develop` reutiliza la imagen del PR del mismo árbol (mismas capas y `ENV`, con su `unho.commit` y `unho.rama`).
- Publicar: PR → merge → crear `v1.x.y` → probarla en una app de verdad → mover la tag `v1`.
- **Probar una versión antes de mover `v1` (desde v1.12.1).** En una app, en una rama, se fija la versión en los tres sitios, porque `check.yml` e `imagen.yml` bajan sus scripts aparte:

  ```yaml
  # .github/workflows/ci.yml           # .github/workflows/imagen.yml
  uses: unho-hq/ci/.github/workflows/check.yml@v1.12.1     uses: unho-hq/ci/.github/workflows/imagen.yml@v1.12.1
  with: { version: v1.12.1 }                                with: { version: v1.12.1 }
  ```

  y `version = v1.12.1` en `check.conf`. Cuando `v1` se mueve, todo vuelve a `v1`. Sin `with: version`, los scripts salen de `v1` aunque el workflow sea de otra versión.

**Pendiente (paso 6, con los paquetes):** la configuración compartida de Renovate.

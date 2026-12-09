#!/usr/bin/env node
// On a push to main: did this very code already pass the full check on develop?
//
// Why: Ops takes develop to production by moving main to develop's commit (fast-forward), so main
// gets exactly the commit develop already checked. Its push used to run the full check (and «con
// base») again: about 300 s of the only runner in hub, 70 s in web, for a result already known.
// A develop→main pull request merged with a merge commit gives main a NEW commit whose git tree is
// the very tree develop checked (web, 09-12-2026: main 0ac8056 = develop bd7efe2, tree cd93950): the
// same code, another commit.
//
// It looks, with the workflow's own token, for a run of the same CI workflow (the caller's ci.yml)
// on branch develop, from a push or a manual run (never a pull request: that is only the fast
// check), whose conclusion is success, with a green «completo» job and, when the caller uses
// Postgres, «con base» green (or skipped because it reused the pull request's green, see below):
//   1. on this very commit (the fast path: Ops' fast-forward). Nothing runs again;
//   2. otherwise, on another commit with this commit's tree. The tree must be what that run's
//      «completo» job says it checked out in its log (`unho-ci-arbol=<tree>`, its first such line,
//      written before any of the repo's code runs; ci ≥ 1.12.0). The code is the same but the commit
//      is not: check.yml still runs the integrated checks (`check --solo-integrados`), which also
//      look at the commit (autoria), and nothing that needs installing.
// The newest one wins.
//
// «con base» skipped on develop (ci ≥ 1.12.2): develop skips «con base» when its pull request
// already passed it on the same tree, and verde-del-pr.mjs writes `unho-ci-base-de=<run id>` in the
// «completo» job's log. That is only a pointer: this script reads that run's «con base» job and
// takes it only if it is green and its log says this very tree. Anything else: not reused.
//
// Found: writes to GITHUB_OUTPUT `origen=<run url>` (same commit) or `origen_arbol=<run url>` (same
// tree), and `ejecucion=<run id>`, and says it in the summary. Not found, not green, or GitHub
// cannot be read: origen and origen_arbol are empty and the check runs as before, saying why. It
// never fails the job and never makes up a green: the only green it passes on is develop's.
//
// The token needs «actions: read». check.yml inherits the caller's permissions, so the caller's
// ci.yml must grant it (plantilla/ci.yml does); without it GitHub answers 403/404 and the summary
// says what to add.
//
// Environment:
//   COMMIT              the commit being checked (full sha)
//   FLUJO_REF           github.workflow_ref of the caller (owner/repo/.github/workflows/ci.yml@ref)
//   POSTGRES            "true" when the caller runs «con base» (its develop run must have it green)
//   GH_TOKEN            the workflow's token
//   GITHUB_REPOSITORY   owner/name
//   GITHUB_API_URL      default https://api.github.com
//   GITHUB_SERVER_URL   default https://github.com
//   GITHUB_OUTPUT, GITHUB_STEP_SUMMARY
import { appendFileSync } from "node:fs";

const env = process.env;
const commit = env.COMMIT ?? "";
const repo = env.GITHUB_REPOSITORY ?? "";
const api = (env.GITHUB_API_URL || "https://api.github.com").replace(/\/+$/, "");
const conBase = env.POSTGRES === "true";
const SHA = /^[0-9a-f]{40}$/;
// At most this many develop runs with the same tree get their logs read (each read is a request).
const MAX_POR_ARBOL = 5;

const salida = (...lineas) => env.GITHUB_OUTPUT && appendFileSync(env.GITHUB_OUTPUT, `${lineas.join("\n")}\n`);
const resumen = (...lineas) => env.GITHUB_STEP_SUMMARY && appendFileSync(env.GITHUB_STEP_SUMMARY, `${lineas.join("\n")}\n`);

/** Nothing to reuse: the check runs entirely, as before. `motivo` is one Spanish line. */
function entero(motivo) {
  salida("origen=", "origen_arbol=");
  console.log(`Se corre el check entero: ${motivo}`);
  resumen("", `Se corre el check entero: ${motivo}`);
  process.exit(0);
}

// The caller's workflow file: owner/repo/.github/workflows/ci.yml@refs/heads/main → ci.yml
const flujo = /\/\.github\/workflows\/([A-Za-z0-9_.-]+\.ya?ml)@/.exec(env.FLUJO_REF ?? "")?.[1];
if (!SHA.test(commit)) entero(`falta el commit (COMMIT «${commit}»).`);
if (!/^[A-Za-z0-9_.-]+\/[A-Za-z0-9_.-]+$/.test(repo)) entero("falta el repo (GITHUB_REPOSITORY).");
if (!flujo) entero(`no se sabe qué workflow es (FLUJO_REF «${env.FLUJO_REF ?? ""}»).`);
if (!env.GH_TOKEN) entero("falta el token del workflow.");

/** GET a repo path; `si404` (optional) is what a 404 means for that path; `texto` reads the body as text. */
async function leer(ruta, si404, texto = false) {
  let r;
  try {
    r = await fetch(`${api}/repos/${repo}${ruta}`, {
      headers: { Authorization: `Bearer ${env.GH_TOKEN}`, Accept: "application/vnd.github+json", "X-GitHub-Api-Version": "2022-11-28" },
      signal: AbortSignal.timeout(30_000),
    });
  } catch (e) {
    entero(`no se ha podido preguntar a GitHub (${e instanceof Error ? e.message : String(e)}).`);
  }
  if (r.status === 404 && si404) entero(si404);
  if (r.status === 403 || r.status === 404) {
    entero(
      `GitHub no deja leer las ejecuciones (${r.status}). Para no repetirlo al llevar a producción, añade \`actions: read\` en \`permissions:\` del \`.github/workflows/${flujo}\` del repo (como en \`unho-hq/ci/plantilla/ci.yml\`).`,
    );
  }
  if (!r.ok) entero(`GitHub ha contestado ${r.status} a ${ruta.split("?")[0]}.`);
  return texto ? r.text() : r.json();
}

/** The value of the first `<clave>=<valor>` line of a job's log (a timestamp may come first), or null. */
function primeraDelRegistro(log, clave, valor) {
  const m = new RegExp(`^(?:\\S+ )?${clave}=(${valor})\\s*$`, "m").exec(String(log ?? ""));
  return m ? m[1] : null;
}
const arbolDelRegistro = (log) => primeraDelRegistro(log, "unho-ci-arbol", "[0-9a-f]{40}");
const baseDelRegistro = (log) => primeraDelRegistro(log, "unho-ci-base-de", "[0-9]{1,20}");

// A job of a reusable workflow is named «<caller job> / <job>».
const es = (nombre, cual) => nombre === cual || nombre.endsWith(` / ${cual}`);
const trabajo = (trabajos, cual) => trabajos.find((t) => es(String(t.name ?? ""), cual));

/** Green develop runs of the caller's workflow (push or manual) that also pass `y`, newest first. */
function verdesDeDevelop(ejecuciones, y) {
  return (Array.isArray(ejecuciones) ? ejecuciones : [])
    .filter(
      (e) =>
        e !== null &&
        typeof e === "object" &&
        Number.isSafeInteger(e.id) &&
        e.head_branch === "develop" &&
        (e.event === "push" || e.event === "workflow_dispatch") &&
        e.status === "completed" &&
        e.conclusion === "success" &&
        y(e),
    )
    .sort((a, b) => b.id - a.id);
}

async function trabajosDe(id) {
  const { jobs } = await leer(`/actions/runs/${id}/jobs?per_page=100`);
  return (Array.isArray(jobs) ? jobs : []).filter((t) => t !== null && typeof t === "object");
}

const registroDe = (t) => leer(`/actions/jobs/${t.id}/logs`, null, true);

let arbolGuardado;
/** This commit's git tree, from GitHub (asked once). */
async function arbolDelCommit() {
  if (arbolGuardado === undefined) {
    const datos = await leer(`/git/commits/${commit}`);
    arbolGuardado = String(datos?.tree?.sha ?? "");
    if (!SHA.test(arbolGuardado)) entero(`GitHub no dice el árbol de \`${commit.slice(0, 7)}\`.`);
  }
  return arbolGuardado;
}

/**
 * Does this develop run cover «con base»? Green; or skipped because develop reused its pull request's
 * green: then the «completo» log points at that run, whose «con base» must be green on this very tree.
 * `registroCompleto` gives the «completo» job's log (read only when needed).
 */
async function baseVale(trabajos, registroCompleto) {
  if (!conBase) return true;
  const base = trabajo(trabajos, "con base");
  if (base?.conclusion === "success") return true;
  if (base?.conclusion !== "skipped") return false;
  const otra = baseDelRegistro(await registroCompleto());
  if (!otra) return false;
  const suya = trabajo(await trabajosDe(otra), "con base");
  if (suya?.conclusion !== "success" || !Number.isSafeInteger(suya.id)) return false;
  return arbolDelRegistro(await registroDe(suya)) === (await arbolDelCommit());
}

/** The run's own link (one line, no spaces: it goes to GITHUB_OUTPUT). */
const enlace = (e) =>
  /^https:\/\/\S+$/.test(String(e.html_url ?? "")) ? e.html_url : `${env.GITHUB_SERVER_URL || "https://github.com"}/${repo}/actions/runs/${e.id}`;

const yBase = conBase ? " y «con base»" : "";
const saltaBase = conBase ? " El trabajo «con base» sale como «saltado»: ya está en verde." : "";

// Anything unexpected (an odd answer, a bug here) runs the check entirely: never a red job from this.
try {
  await buscar();
} catch (e) {
  entero(`no se ha podido mirar (${e instanceof Error ? e.message : String(e)}).`);
}

async function buscar() {
  const corto = commit.slice(0, 7);
  // Libraries (ui, core) only have main: nothing ever comes from develop there. Reading a branch only
  // needs «contents: read», so they never see the «actions: read» advice.
  await leer("/branches/develop", "el repo no tiene rama `develop`: no hay nada que reutilizar.");

  // 1. This very commit (Ops' fast-forward): nothing runs again.
  const mismoCommit = verdesDeDevelop(
    (await leer(`/actions/workflows/${encodeURIComponent(flujo)}/runs?head_sha=${commit}&branch=develop&status=success&per_page=20`))
      .workflow_runs,
    (e) => e.head_sha === commit,
  );
  let habiaVerde = mismoCommit.length > 0;
  for (const e of mismoCommit) {
    const trabajos = await trabajosDe(e.id);
    const completo = trabajo(trabajos, "completo");
    if (completo?.conclusion !== "success") continue;
    let registro;
    const registroCompleto = async () => (registro ??= Number.isSafeInteger(completo.id) ? await registroDe(completo) : "");
    if (!(await baseVale(trabajos, registroCompleto))) continue;
    const url = enlace(e);
    salida(`origen=${url}`, "origen_arbol=", `ejecucion=${e.id}`);
    console.log(`::notice title=Verde de develop::El commit ${corto} ya pasó el check completo${yBase} en develop: ${url}`);
    resumen(
      "",
      `### ✓ Verde de develop, no se repite`,
      "",
      `Este commit (\`${corto}\`) es el mismo que ya pasó en \`develop\` el check completo${yBase}: [ejecución ${e.id}](${url}). No se vuelve a correr.${saltaBase}`,
    );
    process.exit(0);
  }

  // 2. Another develop commit with this very code (a develop→main merge commit): the integrated
  //    checks still run here, the rest does not.
  const arbol = await arbolDelCommit();
  const mismoCodigo = verdesDeDevelop(
    (await leer(`/actions/workflows/${encodeURIComponent(flujo)}/runs?branch=develop&status=success&per_page=50`)).workflow_runs,
    (e) => e.head_sha !== commit && SHA.test(String(e.head_sha ?? "")) && e.head_commit?.tree_id === arbol,
  ).slice(0, MAX_POR_ARBOL);
  let sinArbol = false;
  for (const e of mismoCodigo) {
    habiaVerde = true;
    const trabajos = await trabajosDe(e.id);
    const completo = trabajo(trabajos, "completo");
    if (completo?.conclusion !== "success" || !Number.isSafeInteger(completo.id)) continue;
    const registro = await registroDe(completo);
    const probado = arbolDelRegistro(registro);
    if (probado !== arbol) {
      if (!probado) sinArbol = true;
      continue;
    }
    if (!(await baseVale(trabajos, async () => registro))) continue;
    const url = enlace(e);
    const suyo = String(e.head_sha).slice(0, 7);
    salida("origen=", `origen_arbol=${url}`, `ejecucion=${e.id}`);
    console.log(
      `::notice title=Verde de develop::El código de ${corto} (árbol ${arbol.slice(0, 7)}) ya pasó el check completo${yBase} en develop con el commit ${suyo}: ${url}`,
    );
    resumen(
      "",
      `### ✓ Verde de develop (el mismo código), no se repite`,
      "",
      `Este commit (\`${corto}\`) tiene exactamente el código (árbol \`${arbol.slice(0, 7)}\`) que ya pasó en \`develop\` el check completo${yBase} con el commit \`${suyo}\`: [ejecución ${e.id}](${url}). Aquí solo corren los checks integrados, que miran también el commit.${saltaBase}`,
    );
    process.exit(0);
  }

  if (!habiaVerde) {
    entero(
      `el commit \`${corto}\` no tiene un \`${flujo}\` de \`develop\` en verde, ni ningún otro commit de \`develop\` con el mismo código (árbol \`${arbol.slice(0, 7)}\`).`,
    );
  }
  entero(
    sinArbol
      ? `el \`${flujo}\` de \`develop\` con el mismo código (árbol \`${arbol.slice(0, 7)}\`) no dice en su registro qué árbol probó (CI anterior a 1.12.0).`
      : `el \`${flujo}\` de \`develop\` de \`${corto}\` (o del mismo código, árbol \`${arbol.slice(0, 7)}\`) no tiene en verde el trabajo «completo»${yBase}.`,
  );
}

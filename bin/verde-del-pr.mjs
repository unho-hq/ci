#!/usr/bin/env node
// On a push to develop: did this very code already pass the fast check (and «con base») in the pull
// request it was merged from?
//
// Why: a pull request runs the fast check (rapido.*) and, when the repo uses it, «con base». After
// the squash merge, develop's push ran the full check from scratch: rapido.* and base.* again on the
// same code, for a result already known (in hub: about 45 s of «con base» and the queue behind it on
// the only runner). What the pull request did not run (completo.*, and the integrated checks, which
// also look at the new commit) still runs.
//
// How it knows it is the same code. A pull request's check runs on GitHub's test merge (the branch
// merged into develop at that moment), not on the branch's head, so «the PR's head has the same tree»
// is not enough. Since 1.12.0 every check job writes the git tree it checked out in its own log, in
// a step that runs right after the checkout and before any of the repo's code:
//   unho-ci-arbol=<tree sha>
// This script reads it from the jobs' logs and compares it with the tree of the pushed commit. Only
// the first such line of a log counts (the repo's code runs later and cannot change it).
//
// It looks, with the workflow's own token:
//   1. the pull request merged into develop whose merge commit is this commit
//      (GET /commits/{sha}/pulls: needs «pull-requests: read»);
//   2. the tree of this commit (GET /git/commits/{sha});
//   3. the runs of the same CI workflow for that pull request's head, green
//      (needs «actions: read»), newest first;
//   4. in each, a green «rápido» job (and «con base» when the caller uses Postgres) whose log says
//      this very tree.
// Found: writes origen=<run url>, ejecucion=<run id> and pr=<number> to GITHUB_OUTPUT and says it in
// the summary; check.yml then runs `check.sh --sin-rapido` and skips the «con base» job. With «con
// base», it also writes `unho-ci-base-de=<run id>` in the job's log: a later push to main of this
// code follows that pointer to the PR's «con base» (bin/verde-de-develop.mjs). Anything else
// (a direct push, «Actualizar @unho», develop moved while the PR waited, a CI older than 1.12.0, no
// permission, GitHub down): origen is empty and the check runs entirely, as before. It never fails the
// job and never makes up a green: the only green it passes on is the PR's, for the same code.
//
// Environment:
//   COMMIT              the pushed commit (full sha)
//   FLUJO_REF           github.workflow_ref of the caller (owner/repo/.github/workflows/ci.yml@ref)
//   POSTGRES            "true" when the caller runs «con base» (the PR must have it green too)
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

const salida = (...lineas) => env.GITHUB_OUTPUT && appendFileSync(env.GITHUB_OUTPUT, `${lineas.join("\n")}\n`);
const resumen = (...lineas) => env.GITHUB_STEP_SUMMARY && appendFileSync(env.GITHUB_STEP_SUMMARY, `${lineas.join("\n")}\n`);

/** Nothing to reuse: the check runs entirely, as before. `motivo` is one Spanish line. */
function entero(motivo) {
  salida("origen=");
  console.log(`Se corre el check entero: ${motivo}`);
  resumen("", `Se corre el check entero: ${motivo}`);
  process.exit(0);
}

const flujo = /\/\.github\/workflows\/([A-Za-z0-9_.-]+\.ya?ml)@/.exec(env.FLUJO_REF ?? "")?.[1];
if (!SHA.test(commit)) entero(`falta el commit (COMMIT «${commit}»).`);
if (!/^[A-Za-z0-9_.-]+\/[A-Za-z0-9_.-]+$/.test(repo)) entero("falta el repo (GITHUB_REPOSITORY).");
if (!flujo) entero(`no se sabe qué workflow es (FLUJO_REF «${env.FLUJO_REF ?? ""}»).`);
if (!env.GH_TOKEN) entero("falta el token del workflow.");

const permiso = (cual, codigo) =>
  `GitHub no deja leer ${cual === "pull-requests" ? "los PR de este commit" : "las ejecuciones del CI"} (${codigo}). Para no repetir lo que ya pasó en el PR, añade \`${cual}: read\` en \`permissions:\` del \`.github/workflows/${flujo}\` del repo (como en \`unho-hq/ci/plantilla/ci.yml\`).`;

/** GET a repo path. `cual` names the permission a 403/404 points at; `texto` reads the body as text. */
async function leer(ruta, cual, texto = false) {
  let r;
  try {
    r = await fetch(`${api}/repos/${repo}${ruta}`, {
      headers: { Authorization: `Bearer ${env.GH_TOKEN}`, Accept: "application/vnd.github+json", "X-GitHub-Api-Version": "2022-11-28" },
      signal: AbortSignal.timeout(30_000),
    });
  } catch (e) {
    entero(`no se ha podido preguntar a GitHub (${e instanceof Error ? e.message : String(e)}).`);
  }
  if ((r.status === 403 || r.status === 404) && cual) entero(permiso(cual, r.status));
  if (!r.ok) entero(`GitHub ha contestado ${r.status} a ${ruta.split("?")[0]}.`);
  return texto ? r.text() : r.json();
}

/** The tree a job's log says it checked out: the first `unho-ci-arbol=<sha>` line, or null. */
function arbolDelRegistro(log) {
  const m = /^(?:\S+ )?unho-ci-arbol=([0-9a-f]{40})\s*$/m.exec(String(log ?? ""));
  return m ? m[1] : null;
}

// Anything unexpected (an odd answer, a bug here) runs the check entirely: never a red job from this.
try {
  await buscar();
} catch (e) {
  entero(`no se ha podido mirar (${e instanceof Error ? e.message : String(e)}).`);
}

async function buscar() {
  const corto = commit.slice(0, 7);
  const prs = await leer(`/commits/${commit}/pulls`, "pull-requests");
  const pr = (Array.isArray(prs) ? prs : []).find(
    (p) =>
      p !== null &&
      typeof p === "object" &&
      Number.isSafeInteger(p.number) &&
      p.merged_at &&
      p.merge_commit_sha === commit &&
      p.base?.ref === "develop" &&
      SHA.test(String(p.head?.sha ?? "")),
  );
  if (!pr) entero(`\`${corto}\` no es la fusión de un PR en \`develop\` (un push directo, o lo subió «Actualizar @unho»).`);

  const datos = await leer(`/git/commits/${commit}`);
  const arbol = String(datos?.tree?.sha ?? "");
  if (!SHA.test(arbol)) entero(`GitHub no dice el árbol de \`${corto}\`.`);

  const cabeza = pr.head.sha;
  const ejecuciones = (
    await leer(`/actions/workflows/${encodeURIComponent(flujo)}/runs?event=pull_request&head_sha=${cabeza}&status=success&per_page=20`, "actions")
  ).workflow_runs;
  const candidatas = (Array.isArray(ejecuciones) ? ejecuciones : [])
    .filter(
      (e) =>
        e !== null &&
        typeof e === "object" &&
        Number.isSafeInteger(e.id) &&
        e.head_sha === cabeza &&
        e.event === "pull_request" &&
        e.status === "completed" &&
        e.conclusion === "success",
    )
    .sort((a, b) => b.id - a.id);
  if (!candidatas.length) entero(`el PR #${pr.number} no tiene un \`${flujo}\` en verde de su último commit (\`${cabeza.slice(0, 7)}\`).`);

  // A job of a reusable workflow is named «<caller job> / <job>».
  const es = (nombre, cual) => nombre === cual || nombre.endsWith(` / ${cual}`);
  const necesarios = conBase ? ["rápido", "con base"] : ["rápido"];
  let otroCodigo = false;
  ejecucion: for (const e of candidatas) {
    const { jobs } = await leer(`/actions/runs/${e.id}/jobs?per_page=100`, "actions");
    const trabajos = (Array.isArray(jobs) ? jobs : []).filter((t) => t !== null && typeof t === "object");
    for (const cual of necesarios) {
      const t = trabajos.find((j) => es(String(j.name ?? ""), cual) && j.conclusion === "success" && Number.isSafeInteger(j.id));
      if (!t) continue ejecucion;
      const probado = arbolDelRegistro(await leer(`/actions/jobs/${t.id}/logs`, "actions", true));
      if (probado !== arbol) {
        if (probado) otroCodigo = true;
        continue ejecucion;
      }
    }
    // One line, no spaces: it goes to GITHUB_OUTPUT.
    const url = /^https:\/\/\S+$/.test(String(e.html_url ?? ""))
      ? e.html_url
      : `${env.GITHUB_SERVER_URL || "https://github.com"}/${repo}/actions/runs/${e.id}`;
    salida(`origen=${url}`, `ejecucion=${e.id}`, `pr=${pr.number}`);
    // In this job's log, before any of the repo's code: «con base» is skipped here because of that
    // run. A push to main of this code reads it (bin/verde-de-develop.mjs) and checks that run itself.
    if (conBase) console.log(`unho-ci-base-de=${e.id}`);
    console.log(
      `::notice title=Verde del PR::El código de ${corto} (árbol ${arbol.slice(0, 7)}) ya pasó el rápido${conBase ? " y «con base»" : ""} en el PR #${pr.number}: ${url}`,
    );
    resumen(
      "",
      `### ✓ Verde del PR #${pr.number}, no se repite`,
      "",
      `Este commit (\`${corto}\`) es exactamente el código (árbol \`${arbol.slice(0, 7)}\`) que ya pasó el rápido${conBase ? " y «con base»" : ""} en el PR #${pr.number}: [ejecución ${e.id}](${url}). Aquí solo corren los checks integrados y los \`completo.*\`.${conBase ? " El trabajo «con base» sale como «saltado»: ya está en verde." : ""}`,
    );
    process.exit(0);
  }
  entero(
    otroCodigo
      ? `el PR #${pr.number} pasó el rápido sobre otro código (\`develop\` cambió entre su CI y la fusión).`
      : `ningún \`${flujo}\` en verde del PR #${pr.number} dice qué código probó${conBase ? " en «rápido» y «con base»" : ""} (CI anterior a 1.12.0).`,
  );
}

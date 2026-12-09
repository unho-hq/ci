#!/usr/bin/env node
// On a push to main: does this very commit already have a green full check on develop?
//
// Why: Ops takes develop to production by moving main to develop's commit (fast-forward), so main
// gets exactly the commit develop already checked. Its push used to run the full check (and «con
// base») again: about 300 s of the only runner in hub, 70 s in web, for a result already known.
//
// It looks, with the workflow's own token, for a run of the same CI workflow (the caller's ci.yml)
// on branch develop, on this commit, from a push or a manual run (never a pull request: that is
// only the fast check), whose conclusion is success, and inside it for a green «completo» job and,
// when the caller uses Postgres, a green «con base» job. The newest one wins.
//
// Found: writes origen=<run url> and ejecucion=<run id> to GITHUB_OUTPUT and says it in the
// summary; check.yml then skips the work and the job ends green in seconds, pointing at that run.
// Not found, not green, or GitHub cannot be read: origen is empty and the check runs as before.
// It never fails the job and never makes up a green: the only green it passes on is develop's.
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

const salida = (...lineas) => env.GITHUB_OUTPUT && appendFileSync(env.GITHUB_OUTPUT, `${lineas.join("\n")}\n`);
const resumen = (...lineas) => env.GITHUB_STEP_SUMMARY && appendFileSync(env.GITHUB_STEP_SUMMARY, `${lineas.join("\n")}\n`);

/** Nothing to reuse: the check runs entirely, as before. `motivo` is one Spanish line. */
function entero(motivo) {
  salida("origen=");
  console.log(`Se corre el check entero: ${motivo}`);
  resumen("", `Se corre el check entero: ${motivo}`);
  process.exit(0);
}

// The caller's workflow file: owner/repo/.github/workflows/ci.yml@refs/heads/main → ci.yml
const flujo = /\/\.github\/workflows\/([A-Za-z0-9_.-]+\.ya?ml)@/.exec(env.FLUJO_REF ?? "")?.[1];
if (!/^[0-9a-f]{40}$/.test(commit)) entero(`falta el commit (COMMIT «${commit}»).`);
if (!/^[A-Za-z0-9_.-]+\/[A-Za-z0-9_.-]+$/.test(repo)) entero("falta el repo (GITHUB_REPOSITORY).");
if (!flujo) entero(`no se sabe qué workflow es (FLUJO_REF «${env.FLUJO_REF ?? ""}»).`);
if (!env.GH_TOKEN) entero("falta el token del workflow.");

/** GET a repo path; `si404` (optional) is what a 404 means for that path. */
async function leer(ruta, si404) {
  let r;
  try {
    r = await fetch(`${api}/repos/${repo}${ruta}`, {
      headers: { Authorization: `Bearer ${env.GH_TOKEN}`, Accept: "application/vnd.github+json", "X-GitHub-Api-Version": "2022-11-28" },
      signal: AbortSignal.timeout(20_000),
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
  if (!r.ok) entero(`GitHub ha contestado ${r.status} al buscar las ejecuciones.`);
  return r.json();
}

// Anything unexpected (an odd answer, a bug here) runs the check entirely: never a red job from this.
try {
  await buscar();
} catch (e) {
  entero(`no se ha podido mirar (${e instanceof Error ? e.message : String(e)}).`);
}

async function buscar() {
  // Libraries (ui, core) only have main: nothing ever comes from develop there. Reading a branch only
  // needs «contents: read», so they never see the «actions: read» advice.
  await leer("/branches/develop", "el repo no tiene rama `develop`: no hay nada que reutilizar.");

  const ejecuciones = (
    await leer(`/actions/workflows/${encodeURIComponent(flujo)}/runs?head_sha=${commit}&branch=develop&status=success&per_page=20`)
  ).workflow_runs;
  const candidatas = (Array.isArray(ejecuciones) ? ejecuciones : [])
    .filter(
      (e) =>
        e !== null &&
        typeof e === "object" &&
        Number.isSafeInteger(e.id) &&
        e.head_sha === commit &&
        e.head_branch === "develop" &&
        (e.event === "push" || e.event === "workflow_dispatch") &&
        e.status === "completed" &&
        e.conclusion === "success",
    )
    .sort((a, b) => b.id - a.id);
  if (!candidatas.length) entero(`el commit \`${commit.slice(0, 7)}\` no tiene un \`${flujo}\` de \`develop\` en verde.`);

  // A job of a reusable workflow is named «<caller job> / <job>».
  const es = (nombre, cual) => nombre === cual || nombre.endsWith(` / ${cual}`);
  for (const e of candidatas) {
    const { jobs } = await leer(`/actions/runs/${e.id}/jobs?per_page=100`);
    const trabajos = Array.isArray(jobs) ? jobs : [];
    const verde = (cual) => trabajos.some((t) => t !== null && es(String(t.name ?? ""), cual) && t.conclusion === "success");
    if (!verde("completo")) continue;
    if (conBase && !verde("con base")) continue;
    // One line, no spaces: it goes to GITHUB_OUTPUT.
    const url = /^https:\/\/\S+$/.test(String(e.html_url ?? ""))
      ? e.html_url
      : `${env.GITHUB_SERVER_URL || "https://github.com"}/${repo}/actions/runs/${e.id}`;
    salida(`origen=${url}`, `ejecucion=${e.id}`);
    console.log(`::notice title=Verde de develop::El commit ${commit.slice(0, 7)} ya pasó el check completo${conBase ? " y «con base»" : ""} en develop: ${url}`);
    resumen(
      "",
      `### ✓ Verde de develop, no se repite`,
      "",
      `Este commit (\`${commit.slice(0, 7)}\`) es el mismo que ya pasó en \`develop\` el check completo${conBase ? " y «con base»" : ""}: [ejecución ${e.id}](${url}). No se vuelve a correr.`,
    );
    process.exit(0);
  }
  entero(
    `el \`${flujo}\` de \`develop\` de \`${commit.slice(0, 7)}\` no tiene en verde el trabajo «completo»${conBase ? " y «con base»" : ""}.`,
  );
}

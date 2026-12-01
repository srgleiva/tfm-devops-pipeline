"""Recolector de datos para el dashboard del TFM.

Lee de la API REST de GitHub las ejecuciones de los workflows, los resultados de las
pruebas (informes JUnit guardados como artefactos), los despliegues, las pull requests,
los hitos y las incidencias, y los guarda en PostgreSQL. Después recrea las vistas SQL
que consulta Grafana.

Variables de entorno:
    GITHUB_TOKEN       token con permiso de lectura (en Actions, el GITHUB_TOKEN del workflow)
    GITHUB_REPOSITORY  propietario/repositorio
    DATABASE_URL       cadena de conexión de PostgreSQL (postgresql://...)
"""

from __future__ import annotations

import io
import os
import sys
import zipfile
import xml.etree.ElementTree as ET
from datetime import datetime
from pathlib import Path

import psycopg
import requests

API = "https://api.github.com"
WORKFLOWS = {"CI", "Despliegue"}
SQL_DIR = Path(__file__).parent / "sql"


class GitHub:
    def __init__(self, token: str, repo: str) -> None:
        self.repo = repo
        self.session = requests.Session()
        self.session.headers.update({
            "Authorization": f"Bearer {token}",
            "Accept": "application/vnd.github+json",
            "X-GitHub-Api-Version": "2022-11-28",
        })

    def get(self, path: str, **params):
        url = path if path.startswith("http") else f"{API}/repos/{self.repo}/{path}"
        response = self.session.get(url, params=params, timeout=30)
        response.raise_for_status()
        return response

    def download(self, url: str) -> bytes:
        """Descarga un artefacto. La API responde con una redirección a un almacenamiento
        externo, que se sigue con una petición limpia (sin las cabeceras de la API)."""
        response = self.session.get(url, allow_redirects=False, timeout=60)
        if response.status_code in (301, 302, 303, 307, 308):
            response = requests.get(response.headers["Location"], timeout=120)
        response.raise_for_status()
        return response.content

    def paginate(self, path: str, key: str | None = None, **params):
        """Recorre todas las páginas de un listado de la API."""
        params.setdefault("per_page", 100)
        url = f"{API}/repos/{self.repo}/{path}"
        while url:
            response = self.session.get(url, params=params, timeout=30)
            response.raise_for_status()
            data = response.json()
            yield from (data[key] if key else data)
            url = response.links.get("next", {}).get("url")
            params = {}


def ts(value: str | None) -> datetime | None:
    return datetime.fromisoformat(value.replace("Z", "+00:00")) if value else None


def level_of(artifact: str, report: str) -> str:
    """Nivel de prueba a partir del nombre del artefacto y del informe JUnit."""
    if "staging" in artifact:
        return "e2e-staging"
    if "e2e" in report or artifact.startswith("e2e"):
        return "e2e"
    if "vitest" in report or artifact.startswith("frontend"):
        return "frontend"
    if "integration" in report:
        return "integracion-api"
    if "unit" in report:
        return "unitarias-api"
    return "otras"


def parse_junit(content: bytes) -> dict[str, float]:
    """Totales de un informe JUnit (raíz <testsuites> o <testsuite>)."""
    root = ET.fromstring(content)
    suites = [root] if root.tag == "testsuite" else root.findall("testsuite")
    totals = {"tests": 0, "failures": 0, "errors": 0, "skipped": 0, "time": 0.0}
    for suite in suites:
        for key in ("tests", "failures", "errors", "skipped"):
            value = suite.get(key)
            if value is None and key == "skipped":
                value = suite.get("disabled")
            totals[key] += int(float(value or 0))
        totals["time"] += float(suite.get("time") or 0)
    if root.tag == "testsuites" and not suites:
        for key in ("tests", "failures", "errors", "skipped"):
            totals[key] = int(float(root.get(key) or 0))
        totals["time"] = float(root.get("time") or 0)
    return totals


def collect_runs(gh: GitHub, db: psycopg.Connection) -> int:
    count = 0
    for run in gh.paginate("actions/runs", key="workflow_runs"):
        if run["name"] not in WORKFLOWS:
            continue
        started, updated = ts(run.get("run_started_at")), ts(run.get("updated_at"))
        duration = int((updated - started).total_seconds()) if started and updated else None
        db.execute(
            """
            INSERT INTO workflow_runs (id, workflow, run_number, event, branch, head_sha, status,
                conclusion, created_at, run_started_at, updated_at, duration_s, html_url)
            VALUES (%s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s)
            ON CONFLICT (id) DO UPDATE SET status = EXCLUDED.status, conclusion = EXCLUDED.conclusion,
                updated_at = EXCLUDED.updated_at, duration_s = EXCLUDED.duration_s
            """,
            (run["id"], run["name"], run["run_number"], run["event"], run["head_branch"],
             run["head_sha"], run["status"], run["conclusion"], ts(run["created_at"]),
             started, updated, duration, run["html_url"]),
        )
        count += 1
    return count


def collect_test_reports(gh: GitHub, db: psycopg.Connection) -> int:
    """Descarga los artefactos de las ejecuciones terminadas que aún no se han procesado."""
    pending = db.execute(
        """
        SELECT id FROM workflow_runs r
        WHERE r.status = 'completed'
          AND NOT EXISTS (SELECT 1 FROM processed_artifacts p WHERE p.run_id = r.id)
        ORDER BY r.created_at
        """
    ).fetchall()
    reports = 0
    for (run_id,) in pending:
        artifacts = gh.get(f"actions/runs/{run_id}/artifacts").json()["artifacts"]
        for artifact in artifacts:
            if artifact.get("expired"):
                continue
            try:
                archive = zipfile.ZipFile(io.BytesIO(gh.download(artifact["archive_download_url"])))
            except (zipfile.BadZipFile, requests.RequestException) as error:
                print(f"  No se ha podido descargar {artifact['name']} (ejecución {run_id}): {error}",
                      file=sys.stderr)
                continue
            for name in archive.namelist():
                if not (name.endswith(".xml") and "junit" in name.lower()):
                    continue
                try:
                    totals = parse_junit(archive.read(name))
                except ET.ParseError:
                    print(f"  Informe no válido: {artifact['name']}/{name}", file=sys.stderr)
                    continue
                report = Path(name).stem
                db.execute(
                    """
                    INSERT INTO test_reports (run_id, artifact, report, level, tests, failures, errors, skipped, time_s)
                    VALUES (%s, %s, %s, %s, %s, %s, %s, %s, %s)
                    ON CONFLICT (run_id, artifact, report) DO NOTHING
                    """,
                    (run_id, artifact["name"], report, level_of(artifact["name"], report),
                     totals["tests"], totals["failures"], totals["errors"], totals["skipped"], totals["time"]),
                )
                reports += 1
        db.execute("INSERT INTO processed_artifacts (run_id) VALUES (%s) ON CONFLICT DO NOTHING", (run_id,))
    return reports


def first_commit_at(gh: GitHub, number: int) -> datetime | None:
    commits = gh.get(f"pulls/{number}/commits", per_page=100).json()
    dates = [ts(c["commit"]["author"]["date"]) for c in commits if c.get("commit")]
    return min(dates) if dates else None


def collect_pull_requests(gh: GitHub, db: psycopg.Connection) -> int:
    count = 0
    for pr in gh.paginate("pulls", state="all"):
        known = db.execute(
            "SELECT first_commit_at FROM pull_requests WHERE number = %s", (pr["number"],)
        ).fetchone()
        first = known[0] if known and known[0] else first_commit_at(gh, pr["number"])
        db.execute(
            """
            INSERT INTO pull_requests (number, title, author, state, labels, created_at, merged_at,
                closed_at, merge_commit_sha, first_commit_at, html_url)
            VALUES (%s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s)
            ON CONFLICT (number) DO UPDATE SET title = EXCLUDED.title, state = EXCLUDED.state,
                labels = EXCLUDED.labels, merged_at = EXCLUDED.merged_at, closed_at = EXCLUDED.closed_at,
                merge_commit_sha = EXCLUDED.merge_commit_sha, first_commit_at = EXCLUDED.first_commit_at
            """,
            (pr["number"], pr["title"], pr["user"]["login"], pr["state"],
             [label["name"] for label in pr["labels"]], ts(pr["created_at"]), ts(pr.get("merged_at")),
             ts(pr.get("closed_at")), pr.get("merge_commit_sha"), first, pr["html_url"]),
        )
        count += 1
    return count


def deployment_result(statuses: list[dict]) -> tuple[str, datetime | None]:
    """Estado final de un despliegue. GitHub marca como "inactive" los despliegues
    sustituidos por otro posterior, así que se busca si alguna vez llegó a "success"."""
    for state in ("success", "failure", "error"):
        matching = [s for s in statuses if s["state"] == state]
        if matching:
            final = "success" if state == "success" else "failure"
            return final, min(ts(s["created_at"]) for s in matching)
    return "pending", None


def collect_deployments(gh: GitHub, db: psycopg.Connection) -> int:
    count = 0
    for deployment in gh.paginate("deployments"):
        status, finished = deployment_result(
            gh.get(f"deployments/{deployment['id']}/statuses", per_page=100).json()
        )
        known = db.execute("SELECT pr_number FROM deployments WHERE id = %s", (deployment["id"],)).fetchone()
        if known and known[0]:
            pr_number = known[0]
        else:
            pulls = gh.get(f"commits/{deployment['sha']}/pulls").json()
            merged = [p for p in pulls if p.get("merged_at")]
            pr_number = (merged or pulls or [{}])[0].get("number")
        db.execute(
            """
            INSERT INTO deployments (id, environment, sha, created_at, status, finished_at, pr_number)
            VALUES (%s, %s, %s, %s, %s, %s, %s)
            ON CONFLICT (id) DO UPDATE SET status = EXCLUDED.status, finished_at = EXCLUDED.finished_at,
                pr_number = EXCLUDED.pr_number
            """,
            (deployment["id"], deployment["environment"], deployment["sha"], ts(deployment["created_at"]),
             status, finished, pr_number),
        )
        count += 1
    return count


def collect_project(gh: GitHub, db: psycopg.Connection) -> tuple[int, int]:
    milestones = 0
    for m in gh.paginate("milestones", state="all"):
        db.execute(
            """
            INSERT INTO milestones (number, title, state, due_on, open_issues, closed_issues)
            VALUES (%s, %s, %s, %s, %s, %s)
            ON CONFLICT (number) DO UPDATE SET title = EXCLUDED.title, state = EXCLUDED.state,
                due_on = EXCLUDED.due_on, open_issues = EXCLUDED.open_issues,
                closed_issues = EXCLUDED.closed_issues
            """,
            (m["number"], m["title"], m["state"], ts(m.get("due_on")), m["open_issues"], m["closed_issues"]),
        )
        milestones += 1

    issues = 0
    for issue in gh.paginate("issues", state="all"):
        if "pull_request" in issue:  # la API de incidencias también devuelve las pull requests
            continue
        db.execute(
            """
            INSERT INTO issues (number, title, state, labels, milestone, created_at, closed_at, html_url)
            VALUES (%s, %s, %s, %s, %s, %s, %s, %s)
            ON CONFLICT (number) DO UPDATE SET title = EXCLUDED.title, state = EXCLUDED.state,
                labels = EXCLUDED.labels, milestone = EXCLUDED.milestone, closed_at = EXCLUDED.closed_at
            """,
            (issue["number"], issue["title"], issue["state"], [label["name"] for label in issue["labels"]],
             (issue.get("milestone") or {}).get("title"), ts(issue["created_at"]),
             ts(issue.get("closed_at")), issue["html_url"]),
        )
        issues += 1
    return milestones, issues


def main() -> None:
    gh = GitHub(os.environ["GITHUB_TOKEN"], os.environ["GITHUB_REPOSITORY"])
    with psycopg.connect(os.environ["DATABASE_URL"], autocommit=False) as db:
        db.execute((SQL_DIR / "schema.sql").read_text(encoding="utf-8"))
        runs = collect_runs(gh, db)
        reports = collect_test_reports(gh, db)
        prs = collect_pull_requests(gh, db)
        deployments = collect_deployments(gh, db)
        milestones, issues = collect_project(gh, db)
        db.execute((SQL_DIR / "views.sql").read_text(encoding="utf-8"))
        summary = (f"{runs} ejecuciones, {reports} informes de pruebas nuevos, {prs} pull requests, "
                   f"{deployments} despliegues, {milestones} hitos, {issues} incidencias")
        db.execute("INSERT INTO collector_runs (summary) VALUES (%s)", (summary,))
        db.commit()
    print(f"Recogida completada: {summary}")


if __name__ == "__main__":
    main()

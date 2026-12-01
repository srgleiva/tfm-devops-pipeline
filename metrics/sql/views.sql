-- Vistas que consulta Grafana. Se recrean en cada ejecución del recolector.
-- Definiciones de las métricas DORA (https://dora.dev/guides/dora-metrics/), adaptadas al proyecto:
--   * Frecuencia de despliegue: despliegues correctos en producción por día.
--   * Tiempo de entrega de cambios (lead time): desde el primer commit de la pull request
--     hasta que el cambio está desplegado correctamente en producción.
--   * Tasa de fallo de cambios: despliegues en producción que fallan o provocan un incidente
--     (incidencia con la etiqueta "incident" abierta antes del siguiente despliegue).
--   * Tiempo de recuperación: desde que se abre una incidencia "incident" hasta que se cierra.
--   * Tasa de retrabajo: despliegues en producción no planificados para corregir un fallo
--     (pull request con la etiqueta "hotfix").

DROP VIEW IF EXISTS v_dora_summary, v_dora_deploys_per_day, v_dora_lead_time,
    v_dora_recovery, v_prod_deployments, v_tests_by_run, v_tests_last_main,
    v_pipeline_runs, v_milestone_progress, v_issues_by_state CASCADE;

-- Despliegues en producción con su PR, su lead time y si fallaron o provocaron un incidente.
CREATE VIEW v_prod_deployments AS
WITH d AS (
    SELECT d.*,
           LEAD(d.created_at) OVER (ORDER BY d.created_at) AS next_created_at
    FROM deployments d
    WHERE d.environment = 'production' AND d.status IN ('success', 'failure')
)
SELECT d.id,
       d.sha,
       d.created_at,
       d.finished_at,
       d.status,
       d.pr_number,
       p.title AS pr_title,
       COALESCE('hotfix' = ANY (p.labels), false) AS is_rework,
       (EXTRACT(EPOCH FROM (d.finished_at - COALESCE(p.first_commit_at, p.created_at))) / 3600.0)::float8 AS lead_time_h,
       (d.status = 'failure' OR EXISTS (
            SELECT 1 FROM issues i
            WHERE 'incident' = ANY (i.labels)
              AND i.created_at >= d.finished_at
              AND (d.next_created_at IS NULL OR i.created_at < d.next_created_at)
       )) AS caused_failure
FROM d
LEFT JOIN pull_requests p ON p.number = d.pr_number;

CREATE VIEW v_dora_deploys_per_day AS
SELECT date_trunc('day', finished_at) AS day,
       COUNT(*) FILTER (WHERE status = 'success') AS deployments,
       COUNT(*) FILTER (WHERE status = 'failure') AS failed
FROM v_prod_deployments
GROUP BY 1;

CREATE VIEW v_dora_lead_time AS
SELECT finished_at AS time, pr_number, pr_title, lead_time_h
FROM v_prod_deployments
WHERE status = 'success' AND lead_time_h IS NOT NULL;

CREATE VIEW v_dora_recovery AS
SELECT number, title, created_at, closed_at, state,
       (EXTRACT(EPOCH FROM (COALESCE(closed_at, now()) - created_at)) / 3600.0)::float8 AS recovery_h
FROM issues
WHERE 'incident' = ANY (labels);

-- Resumen de las cinco métricas en los últimos 30 días.
CREATE VIEW v_dora_summary AS
WITH w AS (SELECT * FROM v_prod_deployments WHERE finished_at >= now() - interval '30 days')
SELECT
    (SELECT COUNT(*) FILTER (WHERE status = 'success') FROM w)::numeric
        / GREATEST(1, LEAST(30, EXTRACT(DAY FROM now() - (SELECT MIN(finished_at) FROM w)) + 1))
        AS deploys_per_day,
    (SELECT percentile_cont(0.5) WITHIN GROUP (ORDER BY lead_time_h) FROM w WHERE status = 'success')
        AS lead_time_median_h,
    (SELECT 100.0 * COUNT(*) FILTER (WHERE caused_failure) / NULLIF(COUNT(*), 0) FROM w)
        AS change_failure_rate_pct,
    (SELECT percentile_cont(0.5) WITHIN GROUP (ORDER BY recovery_h) FROM v_dora_recovery
        WHERE state = 'closed' AND closed_at >= now() - interval '30 days')
        AS recovery_median_h,
    (SELECT 100.0 * COUNT(*) FILTER (WHERE is_rework) / NULLIF(COUNT(*), 0) FROM w WHERE status = 'success')
        AS rework_rate_pct;

-- Pruebas: totales por ejecución y nivel.
CREATE VIEW v_tests_by_run AS
SELECT r.id AS run_id, r.workflow, r.event, r.branch, r.head_sha, r.created_at, r.conclusion,
       t.level,
       SUM(t.tests) AS tests,
       SUM(t.failures + t.errors) AS failed,
       SUM(t.skipped) AS skipped,
       SUM(t.tests - t.failures - t.errors - t.skipped) AS passed,
       SUM(t.time_s) AS time_s
FROM workflow_runs r
JOIN test_reports t ON t.run_id = r.id
GROUP BY r.id, t.level;

-- Última ejecución de CI en main con resultados de pruebas.
CREATE VIEW v_tests_last_main AS
SELECT * FROM v_tests_by_run
WHERE run_id = (
    SELECT r.id FROM workflow_runs r
    WHERE r.workflow = 'CI' AND r.branch = 'main' AND r.event = 'push'
      AND EXISTS (SELECT 1 FROM test_reports t WHERE t.run_id = r.id)
    ORDER BY r.created_at DESC LIMIT 1
);

CREATE VIEW v_pipeline_runs AS
SELECT id, workflow, run_number, event, branch, conclusion, created_at,
       duration_s / 60.0 AS duration_min, html_url
FROM workflow_runs
WHERE status = 'completed';

-- Avance del proyecto.
CREATE VIEW v_milestone_progress AS
SELECT title, state, due_on, open_issues, closed_issues,
       open_issues + closed_issues AS total_issues,
       CASE WHEN open_issues + closed_issues = 0 THEN 0
            ELSE 100.0 * closed_issues / (open_issues + closed_issues) END AS progress_pct
FROM milestones;

CREATE VIEW v_issues_by_state AS
SELECT COALESCE(milestone, '(sin hito)') AS milestone, state, COUNT(*) AS issues
FROM issues
WHERE NOT ('incident' = ANY (labels))
GROUP BY 1, 2;

-- Modelo de datos del dashboard. Lo crea (si no existe) el recolector en cada ejecución.

-- Ejecuciones de los workflows de CI y de despliegue.
CREATE TABLE IF NOT EXISTS workflow_runs (
    id              BIGINT PRIMARY KEY,
    workflow        TEXT NOT NULL,
    run_number      INT,
    event           TEXT,
    branch          TEXT,
    head_sha        TEXT,
    status          TEXT,
    conclusion      TEXT,
    created_at      TIMESTAMPTZ,
    run_started_at  TIMESTAMPTZ,
    updated_at      TIMESTAMPTZ,
    duration_s      INT,
    html_url        TEXT
);

-- Resultados de pruebas (un registro por informe JUnit de cada ejecución).
CREATE TABLE IF NOT EXISTS test_reports (
    run_id      BIGINT NOT NULL REFERENCES workflow_runs(id) ON DELETE CASCADE,
    artifact    TEXT NOT NULL,
    report      TEXT NOT NULL,
    level       TEXT NOT NULL,          -- unitarias-api, integracion-api, frontend, e2e, e2e-staging
    tests       INT NOT NULL,
    failures    INT NOT NULL,
    errors      INT NOT NULL,
    skipped     INT NOT NULL,
    time_s      NUMERIC,
    PRIMARY KEY (run_id, artifact, report)
);

-- Ejecuciones cuyos artefactos ya se han procesado (para no descargarlos otra vez).
CREATE TABLE IF NOT EXISTS processed_artifacts (
    run_id  BIGINT PRIMARY KEY
);

-- Despliegues registrados por GitHub (un job con "environment:").
CREATE TABLE IF NOT EXISTS deployments (
    id           BIGINT PRIMARY KEY,
    environment  TEXT NOT NULL,
    sha          TEXT NOT NULL,
    created_at   TIMESTAMPTZ NOT NULL,
    status       TEXT,                  -- success, failure, pending
    finished_at  TIMESTAMPTZ,
    pr_number    INT
);

CREATE TABLE IF NOT EXISTS pull_requests (
    number           INT PRIMARY KEY,
    title            TEXT,
    author           TEXT,
    state            TEXT,
    labels           TEXT[] NOT NULL DEFAULT '{}',
    created_at       TIMESTAMPTZ,
    merged_at        TIMESTAMPTZ,
    closed_at        TIMESTAMPTZ,
    merge_commit_sha TEXT,
    first_commit_at  TIMESTAMPTZ,
    html_url         TEXT
);

CREATE TABLE IF NOT EXISTS milestones (
    number         INT PRIMARY KEY,
    title          TEXT,
    state          TEXT,
    due_on         TIMESTAMPTZ,
    open_issues    INT,
    closed_issues  INT
);

CREATE TABLE IF NOT EXISTS issues (
    number     INT PRIMARY KEY,
    title      TEXT,
    state      TEXT,
    labels     TEXT[] NOT NULL DEFAULT '{}',
    milestone  TEXT,
    created_at TIMESTAMPTZ,
    closed_at  TIMESTAMPTZ,
    html_url   TEXT
);

CREATE TABLE IF NOT EXISTS collector_runs (
    finished_at TIMESTAMPTZ PRIMARY KEY DEFAULT now(),
    summary     TEXT
);

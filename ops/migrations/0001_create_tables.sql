-- 管理 DB の表を作る(PostgreSQL)。正本は docs/specs/latest/_cross-cutting/datastore/rdb-schema.yaml
-- 日時はタイムゾーンなしの timestamp(値はサーバーのローカル時刻)
-- 使い方: psql -X -v ON_ERROR_STOP=1 -f 0001_create_tables.sql "service=<参照名>"

BEGIN;

CREATE TABLE parallel_runs (
  run_id text NOT NULL,
  parent_run_id text,
  job_id text NOT NULL,
  parameters text NOT NULL,
  execution_spec_uri text NOT NULL,
  status text NOT NULL CHECK (status IN ('STARTED', 'RUNNING', 'COMPLETED', 'ABORTED')),
  requested_at timestamp NOT NULL,
  completed_at timestamp,
  PRIMARY KEY (run_id),
  FOREIGN KEY (parent_run_id) REFERENCES parallel_runs (run_id) ON DELETE RESTRICT
);
CREATE INDEX idx_parallel_runs_parent_run_id ON parallel_runs (parent_run_id);

CREATE TABLE slot_executions (
  run_id text NOT NULL,
  slot text NOT NULL CHECK (slot IN ('blue', 'green')),
  mode text NOT NULL CHECK (mode IN ('foreground', 'background')),
  pid integer,
  artifact_dir text NOT NULL,
  status text NOT NULL CHECK (status IN ('RUNNING', 'SUCCEEDED', 'FAILED', 'ABORTED')),
  exit_code integer,
  started_at timestamp NOT NULL,
  completed_at timestamp,
  PRIMARY KEY (run_id, slot),
  FOREIGN KEY (run_id) REFERENCES parallel_runs (run_id) ON DELETE RESTRICT
);

CREATE TABLE rapid_runs (
  run_id text NOT NULL,
  blue_status text CHECK (blue_status IN ('SUCCEEDED', 'FAILED')),
  green_status text CHECK (green_status IN ('SUCCEEDED', 'FAILED')),
  blue_completed_at timestamp,
  green_completed_at timestamp,
  completion_status text NOT NULL CHECK (completion_status IN ('PENDING', 'ONE_COMPLETED', 'BOTH_SUCCEEDED', 'ANY_FAILED', 'REQUEST_CREATED')),
  PRIMARY KEY (run_id),
  FOREIGN KEY (run_id) REFERENCES parallel_runs (run_id) ON DELETE RESTRICT
);

CREATE TABLE rapid_crosscheck_requests (
  run_id text NOT NULL,
  job_id text NOT NULL,
  parameters text NOT NULL,
  blue_exit_code integer NOT NULL,
  green_exit_code integer NOT NULL,
  status text NOT NULL CHECK (status IN ('REQUESTED', 'CLAIMED', 'RUNNING', 'SUCCEEDED', 'FAILED', 'ABORTED')),
  worker_id text,
  lease_until timestamp,
  requested_at timestamp NOT NULL,
  started_at timestamp,
  completed_at timestamp,
  exit_code integer,
  stdout text,
  stderr text,
  error_summary text,
  PRIMARY KEY (run_id),
  FOREIGN KEY (run_id) REFERENCES parallel_runs (run_id) ON DELETE RESTRICT
);
CREATE INDEX idx_rapid_crosscheck_requests_status_requested_at ON rapid_crosscheck_requests (status, requested_at);
CREATE INDEX idx_rapid_crosscheck_requests_status_lease_until ON rapid_crosscheck_requests (status, lease_until);

CREATE TABLE final_crosscheck_requests (
  final_crosscheck_id text NOT NULL,
  status text NOT NULL CHECK (status IN ('REQUESTED', 'CLAIMED', 'RUNNING', 'SUCCEEDED', 'FAILED', 'ABORTED')),
  worker_id text,
  lease_until timestamp,
  requested_at timestamp NOT NULL,
  started_at timestamp,
  completed_at timestamp,
  exit_code integer,
  stdout text,
  stderr text,
  error_summary text,
  PRIMARY KEY (final_crosscheck_id)
);
CREATE INDEX idx_final_crosscheck_requests_status_requested_at ON final_crosscheck_requests (status, requested_at);
CREATE INDEX idx_final_crosscheck_requests_status_lease_until ON final_crosscheck_requests (status, lease_until);

CREATE TABLE monitor_records (
  run_id text NOT NULL,
  role text NOT NULL CHECK (role IN ('blue', 'green', 'rapid-crosscheck')),
  target_type text NOT NULL CHECK (target_type IN ('background_slot', 'rapid_request')),
  job_id text NOT NULL,
  monitor_status text NOT NULL CHECK (monitor_status IN ('NOT_MONITORED', 'MONITORING', 'HANG_SUSPECTED_NOTIFIED', 'EXEC_ERROR_NOTIFIED', 'COMPARE_ERROR_NOTIFIED', 'COMPLETED')),
  started_at timestamp NOT NULL,
  elapsed_minutes integer NOT NULL,
  hang_detect_limit_minutes integer NOT NULL,
  hang_suspected_at timestamp,
  alerted_at timestamp,
  elapsed_minutes_at_alert integer,
  judged_at timestamp NOT NULL,
  PRIMARY KEY (run_id, role)
);
CREATE INDEX idx_monitor_records_job_id_role_judged_at ON monitor_records (job_id, role, judged_at);
CREATE INDEX idx_monitor_records_monitor_status ON monitor_records (monitor_status);

COMMIT;

# RelayGate

A strangler-facade execution gateway for running a legacy (blue) and a new (green) implementation side by side from the same job scheduler definition, with automated cross-checking.

[![ci](https://github.com/suwa-sh/relay-gate/actions/workflows/ci.yml/badge.svg)](https://github.com/suwa-sh/relay-gate/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)

[日本語 README](README.ja.md) — Internal documentation (`docs/`, code comments) is written in Japanese.

> **Status**: Specification phase complete; implementation is in progress (spec-driven, tests-first — the CI test gates stay red until each use case is implemented). The production path (the `relay-gate.sh` entry point, the facade, the standard runner, stop requests, records for dropped SSH connections), the configuration check, the patrol that finds anomalies (`hang-detector.sh`), the anomaly list (`list-anomalies.sh`), the cleanup of old records (`housekeep.sh`), optional containers, rapid and final cross-checks, and the abort and rerun commands are implemented.

## Overview

![RelayGate — strangler-facade parallel run gateway](docs/assets/ogp.png)

Migrating a batch system to a new implementation is risky when you cannot prove the new one behaves identically. RelayGate lets a job scheduler keep calling one job definition, while a feature-flagged facade launches both the current (blue) and the new (green) implementation in parallel. The production (foreground) side is started first and never waits for the verification (background) side. Only the foreground result is returned to the scheduler; per-job rapid cross-checks and daily full-volume final cross-checks compare the outputs of both implementations so that operators can decide the cutover based on evidence.

RelayGate targets air-gapped, on-premises Linux environments. It is built around shell scripts, SSH, and an RDB used as both a job queue and a management database — no internet access or cloud services required.

## Features

- **Config-only cutover** — switch between parallel operation and single production by changing feature flags (`BLUE_MODE` / `GREEN_MODE`), not job definitions
- **Production first** — the foreground slot is started before anything else; a broken verification setting or an unavailable management database does not stop production
- **Scheduler contract preserved** — stdout, stderr, and exit code of the foreground slot are relayed unchanged to the job scheduler, as a rule. RelayGate itself only returns 0, 2, 3, or 6. When it ends for its own reasons (a lost SSH connection, a stop request, an unknown result) it exits with 6 and adds one status line at the end of stderr that tells what happened and whether a rerun is safe. The exceptions are listed in the CLI command contract
- **Single entry point** — the scheduler and operators call only `relay-gate.sh`; the job definition stays the same with or without containers
- **Stop on request** — a stop signal or an abort command actually stops the job, on the production side as well, and records the stop only after confirming it
- **Two-stage verification** — asynchronous per-job rapid cross-checks for investigation, plus daily full-volume final cross-checks as the formal release evidence
- **Patrol without side effects** — a periodic detector alerts on stuck or failed background runs and on production-side anomalies (lost receiver, vanished run, unknown result, unconfirmed stop); it never aborts or reruns anything automatically
- **Anomaly list** — `list-anomalies.sh` shows unresolved anomalies, whether the job is still running, and its real exit code, even while the management database is down
- **Housekeeping** — a daily job (`housekeep.sh`) deletes the artifacts and database rows of finished runs after a retention period (90 days by default); unfinished runs are never deleted
- **Traceable reruns** — background reruns reuse the original frozen `execution-spec.json` and chain `run_id` → `parent_run_id` for a full audit trail
- **Containers are optional** — the default is to run directly on the host; running in containers (Podman, Docker, and the like) can be selected by configuration, with a small first process (`entrypoint.sh`) and an image-building guide

## Architecture

```mermaid
flowchart LR
  Scheduler[Job scheduler] --> Entry[relay-gate.sh]
  Entry --> Facade[RelayGate facade]
  Facade --> Blue[Blue slot: current impl]
  Facade --> Green[Green slot: new impl]
  Blue --> Rapid[Rapid cross-check]
  Green --> Rapid
  Scheduler --> Final[Final cross-check]
  Scheduler --> Hang[Hang detector]
  Rapid --> Operator[Operator]
  Final --> Operator
  Hang --> Operator
```

`relay-gate.sh` is the only entry point; it starts the facade for production, starts verification separately, and returns the production result. The facade selects slots via feature flags and relays only the foreground result. Cross-check workers poll an RDB-backed job queue with lease/claim exclusion. See `docs/README.md` for the full model (C1–C4, data model, state machines).

## Getting Started

The runtime is only partly implemented: the production path (`relay-gate.sh`, the facade, the standard runner), the configuration check, the patrol that finds anomalies, the anomaly list, and the cleanup of old records exist; cross-checks and the other operations commands do not yet. What you can do today is explore the full specification set:

```bash
git clone https://github.com/suwa-sh/relay-gate.git
cd relay-gate
less docs/README.md
```

Start reading the specs at [`docs/README.md`](docs/README.md).

RelayGate needs `bash`, `flock`, `setsid`, and common core utilities on the server (plus `ssh` for remote targets and `psql` for the management database). The full list and a one-line check are in the [user guide](docs/guide/container-images.md) (Japanese).

## Documentation

| Document | Summary |
|---|---|
| [`docs/README.md`](docs/README.md) | Auto-generated navigation over all specification artifacts (USDM / RDRA / NFR / architecture / infra / specs) |
| [`docs/guide/job-selection.md`](docs/guide/job-selection.md) | User manual (Japanese): which scheduler jobs to launch through RelayGate, and how to handle inputs that production removes |
| [`docs/guide/rapid-crosscheck.md`](docs/guide/rapid-crosscheck.md) | User manual (Japanese): setting up rapid cross-checks, writing the comparison tool, running the worker, and reading the results |
| [`docs/guide/final-crosscheck.md`](docs/guide/final-crosscheck.md) | User manual (Japanese): setting up the daily full cross-check used for release decisions, and reading its results |
| [`docs/guide/background-order.md`](docs/guide/background-order.md) | User manual (Japanese): how the verification side follows the production order, and what to do when a predecessor fails |
| [`docs/guide/recovery.md`](docs/guide/recovery.md) | User manual (Japanese): handling anomalies — aborting runs, rerunning the verification side or a comparison, tracing reruns, and tuning hang detection |
| [`docs/guide/container-images.md`](docs/guide/container-images.md) | User manual (Japanese): checking the required commands, building images for running in containers, and what to verify at every installation and update |
| [`docs/specs/latest/`](docs/specs/latest/) | The implementation source of truth: use-case specs, CLI command contract, RDB schema |
| [`docs/development/README.md`](docs/development/README.md) | Developer manual: environment setup, test layers, and the spec-driven workflow |
| [`docs/todo.md`](docs/todo.md) | Deferred decisions (adopted conservative defaults; revisit when real operational values are known) |
| [Issues](https://github.com/suwa-sh/relay-gate/issues) | Help and questions |
| [`CONTRIBUTING.md`](CONTRIBUTING.md) | How to contribute |

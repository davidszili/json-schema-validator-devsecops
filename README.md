# DevSecOps pipeline for JSON Schema Validator

Capstone project for the AppSecEngineer Certified DevSecOps Professional exam.

A GitHub Actions pipeline builds the deliberately vulnerable [JSON Schema Validator](https://github.com/appsecengineer/json-schema-validator) (Node.js, Express, Docker) and runs five security stages against it: **SBOM, SAST, DAST, SCA and secrets scanning**. Every stage imports its report into one product in **DefectDojo**, and a final **security gate** reads the aggregated result back from DefectDojo.

The application is left vulnerable on purpose. The goal is to detect and report its weaknesses, not to fix them.

## Contents

- [Architecture](#architecture)
- [Pipeline stages](#pipeline-stages)
- [DefectDojo integration](#defectdojo-integration)
- [Security gate](#security-gate)
- [Hardening the pipeline itself](#hardening-the-pipeline-itself)
- [Results](#results)
- [Screenshots](#screenshots)
- [Observations and remediation advice](#observations-and-remediation-advice)
- [How to reproduce](#how-to-reproduce)
- [Repository layout](#repository-layout)

## Architecture

```mermaid
flowchart LR
  dev["git push / Run workflow"] --> gh[GitHub Actions]
  gh --> runner["Self-hosted runner (WSL2 Ubuntu)"]
  runner --> build["build: docker build jsv-app"]
  build --> sbom["sbom: Syft + Grype"]
  build --> sast["sast: Semgrep"]
  build --> dast["dast: ZAP API scan"]
  build --> sca["sca: npm audit"]
  runner --> secrets["secrets: Gitleaks"]
  sbom --> dd[("DefectDojo")]
  sast --> dd
  dast --> dd
  sca --> dd
  secrets --> dd
  dd --> gate["gate: active findings per severity"]
```

- **CI/CD:** GitHub Actions, one workflow: [`.github/workflows/devsecops.yml`](.github/workflows/devsecops.yml).
- **Runner:** a self-hosted runner on WSL2 Ubuntu 22.04, running as a systemd service. Every scanner runs as a Docker container on the same native Docker Engine (29.5.2), so no scanner is installed on the host.
- **DefectDojo:** the official Docker Compose deployment (version 3.5.x) on the same machine at `http://localhost:8080`. A self-hosted runner can reach it directly; GitHub-hosted runners could not without exposing DefectDojo to the internet.
- **Runner safety:** the repository stayed private while the runner was registered, the workflow only triggers on `push` to `main` and manual runs (never on pull requests), and the runner was removed before the repository was made public.

## Pipeline stages

| Job | Stage | Tool and version | Target | Report | DefectDojo scan type / test |
|---|---|---|---|---|---|
| `build` | Build | Docker | `Dockerfile` (`node:10`) | image `jsv-app:<sha>` | – |
| `sbom` | SBOM | Syft 1.57.2, then Grype 0.122.1 on the SBOM | built image | `sbom.cdx.json` (CycloneDX), `grype.json` | `Anchore Grype` / `SBOM - Grype` |
| `sast` | SAST | Semgrep CE 1.186.0 (`p/default`, `p/nodejs`, `p/dockerfile`) | source, Dockerfile, workflow | `semgrep.json` | `Semgrep JSON Report` / `SAST - Semgrep` |
| `dast` | DAST | OWASP ZAP stable, `zap-api-scan.py` | running container, driven by [`openapi.yaml`](openapi.yaml) | `zap.xml`, `zap.html` | `ZAP Scan` / `DAST - ZAP` |
| `sca` | SCA | npm audit (npm 10.8.2 in `node:20`) | generated `package-lock.json` | `npm-audit.json` | `NPM Audit v7+ Scan` / `SCA - npm audit` |
| `secrets` | Secrets | Gitleaks 8.30.1 | full git history | `gitleaks.json` | `Gitleaks Scan` / `Secrets - Gitleaks` |
| `gate` | Gate | DefectDojo API | product `json-schema-validator` | run summary table | – |

Design notes:

- **SBOM vs SCA.** The SBOM stage generates a CycloneDX SBOM of the whole image, then Grype analyses that SBOM file, so it covers OS packages and every Node package in the image. SCA covers only the application's declared npm dependency tree.
- **DAST needs an API definition.** The app has one JSON endpoint (`POST /signup`) and no HTML, so a spider finds nothing. ZAP's API scan reads [`openapi.yaml`](openapi.yaml) and calls the endpoint on a private Docker network (`jsv-net`). The app never publishes a host port.
- **One runner, one Docker daemon.** All jobs run on the same runner, so the image built in `build` is available to later jobs without a registry.
- **Findings never break the upload.** Scanners signal findings through their exit code, so every scan step tolerates a non-zero exit and the report is always imported. Pass or fail is decided by the gate.
- **Artifacts.** Every scan job uploads its raw reports as a workflow artifact.

## DefectDojo integration

All stages use one helper, [`scripts/dd-import.sh`](scripts/dd-import.sh), which calls `POST /api/v2/reimport-scan/`:

- `auto_create_context=true` creates the product type `DevSecOps Capstone`, product `json-schema-validator` and engagement `CI/CD pipeline` on the first run.
- Each stage uses a **fixed `test_title`**. A reimport selects the latest test that matches both scan type and title, so every stage keeps one test and its history, and one stage's run never closes another stage's findings.
- `close_old_findings=true` closes findings that disappear from a later report. This is how the pipeline fixes below show up as **mitigated** in DefectDojo.
- `build_id`, `commit_hash` and `branch_tag` come from the Actions run, so each test shows which run and commit last updated it.

## Security gate

The `gate` job runs after all five scans. It reads the product's active findings per severity from the DefectDojo API and writes them as a table to the run's summary page.

- On `push` it only reports, so the pipeline stays green.
- When the workflow is started manually with **`enforce_gate=true`**, it fails the run if any active Critical finding exists. Run #7 shows this: it was blocked by 145 active Critical findings ([screenshot](docs/screenshots/03-gate-enforced-summary.png)).

## Hardening the pipeline itself

When the workflow file was added, Semgrep started scanning it too and reported **13 findings in the pipeline**:

- 11 × `github-actions-mutable-action-tag`: actions referenced by movable tags such as `@v5`.
- 2 × `gha-workflow-env-secret`: `DD_URL` and `DD_API_KEY` exposed to every step through the workflow-level `env`.

The fixes, in commit `36a43fa`:

- `actions/checkout` and `actions/upload-artifact` are pinned to full commit SHAs, with the version in a comment.
- The DefectDojo secrets are set only on the five import steps. Build, scan and app steps never see the API key.
- Every scanner image is pinned to an exact version and digest, set once at the top of the workflow.

The next run reimported a Semgrep report without those 13 findings, and DefectDojo marked them **mitigated** ([screenshot](docs/screenshots/16-dd-sast-mitigated.png)). SAST is back to the three application findings.

## Results

Final run: [#6](https://github.com/davidszili/json-schema-validator-devsecops/actions/runs/46924985182), commit `a0b9fb6`, all seven jobs green.

| Test (DefectDojo) | Active findings | Notes |
|---|---:|---|
| SBOM - Grype | 3,398 | 145 Critical, 508 High, 485 Medium, 236 Low, 2,024 Info. Almost all from the end-of-life `node:10` (Debian 9) base image |
| SAST - Semgrep | 3 (+13 mitigated) | Dockerfile runs as root (`missing-user`, High); no CSRF middleware in `index.js` and `solution-index.js` (Low) |
| DAST - ZAP | 6 | `X-Powered-By` leak, missing `X-Content-Type-Options`, missing `Cross-Origin-Resource-Policy`, unexpected `Content-Type` on 404 responses. 117 ZAP rules passed, no `FAIL-NEW` |
| SCA - npm audit | 0 | The caret ranges in `package.json` resolve to patched releases at build time |
| Secrets - Gitleaks | 0 | 9 commits scanned, no leaks |
| **Product total** | **3,407** | Critical 145, High 509, Medium 485, Low 242, Info 2,026 |

Zero findings in SCA and secrets are valid results: each stage ran, produced a report and updated its DefectDojo test.

## Screenshots

### GitHub Actions

| | |
|---|---|
| Workflow runs: green push runs and the gate-enforced red run | ![runs](docs/screenshots/01-actions-runs.png) |
| Run graph: build, five scans, gate; gate summary table | ![graph](docs/screenshots/02-run-graph.png) |
| Enforced gate blocks the run (145 active Critical) | ![gate summary](docs/screenshots/03-gate-enforced-summary.png) |
| Enforced gate job log | ![gate log](docs/screenshots/04-gate-enforced-fail.png) |
| SBOM job: Grype and the DefectDojo import statistics | ![sbom](docs/screenshots/05-sbom-log.png) |
| SAST job: Semgrep summary and import | ![sast](docs/screenshots/06-sast-log.png) |
| DAST job: ZAP API scan results and import | ![dast](docs/screenshots/07-dast-log.png) |
| Secrets job: Gitleaks, 9 commits, no leaks | ![secrets](docs/screenshots/08a-secrets-log.png) |
| SCA job: npm audit, 0 vulnerabilities | ![sca](docs/screenshots/08b-sca-log.png) |
| Report artifacts and gate summary | ![artifacts](docs/screenshots/09-artifacts.png) |

### DefectDojo

| | |
|---|---|
| Dashboard | ![dashboard](docs/screenshots/10-dd-dashboard.png) |
| Engagement `CI/CD pipeline` with all five tests | ![engagement](docs/screenshots/11-dd-engagement.png) |
| Open findings, Critical first | ![findings](docs/screenshots/12-dd-findings-critical.png) |
| Grype finding: CVE-2022-2068 in openssl | ![grype](docs/screenshots/13-dd-finding-grype.png) |
| Semgrep finding: container runs as root | ![semgrep](docs/screenshots/14-dd-finding-semgrep.png) |
| ZAP finding: `X-Powered-By` header leak | ![zap](docs/screenshots/15-dd-finding-zap.png) |
| SAST test: 13 pipeline findings mitigated | ![mitigated](docs/screenshots/16-dd-sast-mitigated.png) |
| Product metrics | ![metrics](docs/screenshots/17-dd-metrics.png) |

## Observations and remediation advice

| Weakness | Found by | Advice |
|---|---|---|
| End-of-life base image `node:10` (Debian 9) with 145 Critical CVEs | SBOM - Grype | Move to a supported, slim base such as `node:22-alpine` or a distroless Node image, and rebuild regularly |
| Container runs as root | SAST - Semgrep | Add `USER node` (or another non-root user) after installing dependencies |
| Information leak and missing headers | DAST - ZAP | `app.disable('x-powered-by')`; add security headers, for example with `helmet` |
| No lockfile; `package-lock.json` is gitignored | Review (SCA had to generate one) | Commit the lockfile and use `npm ci`, so builds are reproducible and SCA scans what actually ships |
| Weak input validation | Code review | Use the strict schema from `solution-index.js` (length limits, patterns, `email` required); `type: "email"` is not a valid JSON Schema type, use `type: "string", format: "email"` |
| Double response on validation failure | Code review | `return` after `res.status(400).send(...)`; the handler currently also calls `res.json`, which raises "Cannot set headers after they are sent" |
| Misleading log | Code review | The log says port 3000 but the app listens on 8080 |

## How to reproduce

1. **DefectDojo:** `git clone https://github.com/DefectDojo/django-DefectDojo && cd django-DefectDojo && docker compose up -d`. Read the admin password with `docker compose logs initializer | grep "Admin password:"`, log in at `http://localhost:8080`, and copy the API v2 key from `/api/key-v2`.
2. **Repository secrets:** `DD_URL` (`http://localhost:8080`) and `DD_API_KEY`.
3. **Runner:** register a self-hosted Linux runner for the repository on the same machine (Settings → Actions → Runners), with Docker usable by the runner user without `sudo`. Keep the repository private while the runner is registered.
4. **Run:** push to `main`, or start the **DevSecOps** workflow manually. Tick `enforce_gate` to see the gate block the run.
5. Open the product `json-schema-validator` in DefectDojo.

## Repository layout

```text
.
├── .github/workflows/devsecops.yml   # the pipeline
├── scripts/dd-import.sh              # DefectDojo reimport helper
├── openapi.yaml                      # API definition used by ZAP
├── docs/
│   ├── screenshots/                  # evidence
│   └── APP_README.md                 # the application's original README
├── Dockerfile                        # deliberately vulnerable app (unchanged)
├── index.js                          # vulnerable version (unchanged)
├── solution-index.js                 # stricter schema from the original lab
└── package.json
```

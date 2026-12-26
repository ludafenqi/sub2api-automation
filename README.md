# Sub2API Automation

This public repository automates the unmodified upstream fork at
[ludafenqi/sub2api](https://github.com/ludafenqi/sub2api).

## Operating model

- ludafenqi/sub2api main is the only application branch. It is kept in sync with
  Wei-Shaw/sub2api main; there is no custom development branch.
- This repository contains automation only. It does not modify application code.
- A daily job checks upstream. When upstream advances, it syncs the fork and
  dispatches a test-image build for the exact resulting commit.
- Test images are pushed to ghcr.io/ludafenqi/sub2api:test-<40-char-commit-sha>.
- Publishing is a separate manual workflow. It promotes an already-built test
  image to immutable sha-<commit-sha> and mutable latest tags.
- Deployment is a separate manual workflow. It only replaces the Sub2API app
  service, takes a PostgreSQL dump first, leaves PostgreSQL and Redis running,
  checks the new app health, and restores the previous app image if health fails.

## One-time setup

### 1. Add the upstream-sync token

Create one fine-grained personal access token limited to ludafenqi/sub2api:

- SUB2API_SYNC_TOKEN: repository access `Only select repositories` -> `ludafenqi/sub2api`, with `Contents: Read and write` and `Workflows: Read and write` (the latter is required because upstream commits may add or update `.github/workflows/*` files).
- `Metadata: Read-only` is automatically selected. Do not use a broad classic token if fine-grained tokens are available.
- Add it as an Actions repository secret named `SUB2API_SYNC_TOKEN` in `ludafenqi/sub2api-automation`.
- The `repository_dispatch` event that triggers the test-image build uses the workflow's built-in `GITHUB_TOKEN` with `contents: write`; no separate dispatch token is needed.

### 2. Enable Actions and package publishing

In Settings → Actions → General, allow GitHub Actions and use the
workflow-declared GITHUB_TOKEN permissions. For an actual human approval gate,
configure required reviewers for the `release-approval` and `production-deploy`
environments under Settings → Environments. The workflow dispatch and explicit
confirmation inputs remain mandatory even without environment reviewers.

The test-build workflow uses GITHUB_TOKEN with packages: write to publish
the container package. The package is named ghcr.io/ludafenqi/sub2api.
After the first successful image build, open the package settings and set
visibility to Public if the VPS should pull without registry credentials.
If it remains private, configure registry login on the VPS before deployment.

### 3. Configure deployment secrets only when ready to deploy

Add these Actions secrets when the VPS deployment target is confirmed:

| Secret | Meaning |
|---|---|
| VPS_HOST | VPS hostname or IP |
| VPS_USER | SSH account with permission to run Docker Compose |
| VPS_SSH_PRIVATE_KEY | Dedicated SSH private key for deployment |
| VPS_SSH_KNOWN_HOSTS | Verified SSH host-key line(s); do not generate trust at runtime |
| VPS_DEPLOY_PATH | Directory containing the existing Sub2API Compose project |
| VPS_COMPOSE_FILE | Compose file path, relative to deploy path or absolute |
| VPS_DB_SERVICE | PostgreSQL Compose service name; normally postgres |
| GHCR_READ_TOKEN | Optional read:packages token if the GHCR package is private |

The deploy workflow defaults the app service to sub2api. The expected database
service must provide pg_dump and the POSTGRES_USER / POSTGRES_DB
environment variables. Adjust the deployment script before use if the existing
Compose project uses different service names or database settings.

The deploy workflow is intentionally not configured with a host or credentials
and will not deploy until you add these secrets and manually dispatch it.
Use a dedicated SSH key; do not put VPS passwords in repository files or workflow
inputs.

## Workflows

| Workflow | Trigger | Effect |
|---|---|---|
| sync-upstream.yml | Daily at 03:17 UTC, or manual (optional `force` input) | Fast-forward syncs fork main and dispatches test-image build; no-op when already current unless forced |
| build-test-image.yml | Successful sync dispatch, or manual | Builds and smoke-tests a multi-platform test image |
| publish.yml | Manual only | Promotes a selected test image after explicit confirmation |
| deploy.yml | Manual only | Backs up PostgreSQL and deploys an immutable image after explicit confirmation |

## Normal operating procedure

1. Wait for the daily sync, or run Sync upstream main manually (tick `force` to rebuild even when already current).
2. Check Build test image completed successfully for the new commit.
3. Run Publish Sub2API image manually, enter the full 40-character source SHA,
   and tick confirm_publish.
4. After reviewing the published image, run Deploy Sub2API to VPS manually,
   enter sha-<full-commit-sha>, and tick confirm_deploy.
5. Inspect the workflow logs and the VPS service health. A failed health check
   attempts to restore the previous local app image and leaves the database and
   Redis services untouched.

## Image tags

- test-<sha>: automatically built and validated candidate
- sha-<sha>: immutable, manually approved release
- latest: most recently manually approved release
- Optional vX.Y.Z: only when explicitly supplied during manual publication

Never deploy test-* or latest; deploy using the immutable sha-* tag.

## Safety boundaries

- No custom application branch is maintained.
- No application source changes are committed by this automation.
- No formal image publication happens from the scheduled workflow.
- No VPS deployment happens automatically.
- Deployment never runs docker compose down and never recreates PostgreSQL or
  Redis. It only recreates the sub2api application service.
- A PostgreSQL backup is created before app replacement. The previous app image
  is tagged locally for rollback and is not deleted after a successful deploy.

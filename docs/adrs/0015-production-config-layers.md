# Production config ships in the image; clusters differ only by environment

- Status: accepted
- Date: 2026-12-13
- Deciders: Cervator, Claude (Fable 5.2)

## Context and Problem Statement

ADR 0014 settled who holds secrets and left the config shape as one sentence: "app-config arrives as a ConfigMap carrying a final `app-config.production.yaml` layer". Meanwhile the file of that name in this repo was still the create-app scaffold (localhost URLs, example catalog), and the image's `CMD` already loads it. Two things called the production layer, one of them untested and the other not yet written.

The gildi migrations had also only ever run on SQLite. Whatever the production layer is, something has to boot it against Postgres before a cluster does.

## Considered Options

- **ConfigMap layer** (ADR 0014's sentence) — each cluster's manifests carry the production config.
- **In-image layer, environment-only differences** — the repo's `app-config.production.yaml` is the production config; a cluster supplies values through environment variables.
- **Both** — an in-image layer plus a per-cluster ConfigMap layered last.

## Decision Outcome

Chosen: the **in-image layer**. This replaces the ConfigMap sentence in ADR 0014; the rest of that ADR stands.

Four layers, in load order:

1. `app-config.yaml` — the zero-secret stub (ADR 0002). Unchanged, and still what `make dev` runs.
2. `app-config.production.yaml` — the deployed shape: Postgres, real base URLs, the sign-in policy, the catalog a deployed instance shows. It names no cluster. Everything that varies is a `${ENV}` reference.
3. Non-secret environment, set in the workload manifest: `APP_BASE_URL`, `POSTGRES_HOST`, `POSTGRES_PORT`, `POSTGRES_DB`, `PGSSLMODE`.
4. Secret environment, projected by an ExternalSecret (ADR 0003, 0014): `POSTGRES_USER`, `POSTGRES_PASSWORD`, `GH_TOKEN`.

The deciding argument is that CI can only test a file it has. With the production layer in the image, `make smoke-postgres` boots the exact bytes a cluster will run, against a real Postgres, before the image is pushed. A ConfigMap in another repository would be first exercised by the deployment.

The third option stays available without being built: a cluster that needs a structural difference mounts one more file and appends a `--config` argument. Nothing needs that today.

Decisions the production layer encodes:

- **One database, a schema per plugin** (`pluginDivisionMode: schema`). Backstage's default is a database per plugin, which needs `CREATEDB`. Mimir vends one database and an owning role, so the default cannot work there. The smoke creates its role without `CREATEDB` to keep this honest.
- **Guest sign-in, explicitly allowed outside development.** There is one user and nothing is exposed yet (ADR 0005 still holds). Keycloak OIDC and the GitHub auth provider are the next change after the first deployment, not a distant one.
- **The same example catalog as development**, minus the create-app scaffold entities. It is the only content there is. Array config replaces rather than merges, so the list is restated; a test keeps the two lists from drifting.
- **The instance's own entities are read from GitHub**, not from the image, because the image carries `examples/` and nothing else from the source tree.

### Consequences

- Good: one image runs on any cluster, and what CI booted is what deploys.
- Good: adding a cluster is a manifest with five values and one ExternalSecret.
- Bad: a config change is an image build, not a ConfigMap edit. Acceptable while the image builds in minutes and there is one deployer.
- Bad: the catalog list exists twice. The parity test is the mitigation.
- Open: **schema mode behind a transaction-mode pooler.** Schema division relies on a per-connection `search_path`. Mimir's consumer endpoint is pgBouncer in transaction mode, where session settings do not reliably survive. The smoke runs against Postgres directly, so it does not answer this. The manifests must either prove it through the pooler or point at the primary.
- Deferred: TechDocs. The base config generates docs with Docker, which a container cannot do. The fix is `mkdocs-techdocs-core` in the image or an external builder; until then docs pages fail on a deployed instance.
- Deferred: TLS to Postgres is left to `PGSSLMODE` in the manifest. Mimir serves `hostssl` only, and node-postgres treats `require` as full verification, so the manifests must choose between mounting the CA and `no-verify`.

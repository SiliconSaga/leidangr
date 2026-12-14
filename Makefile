# Leiðangr Backstage — DevEx envelope.
# One command per workflow. `yarn` is invoked via `corepack` so it works
# without a global install (Node ships Corepack; the pinned Yarn is in
# package.json `packageManager`).

# Recipes use bash so dotenv sourcing (dev-gitea) is portable across platforms.
SHELL := bash

COREPACK_ENABLE_DOWNLOAD_PROMPT ?= 0
export COREPACK_ENABLE_DOWNLOAD_PROMPT

.PHONY: doctor deps dev dev-facts dev-gitea dev-history smoke-gitea smoke-catalog smoke-facts theme-swatches medal-swatches history-swatches test test-app tsc lint config-check secrets ci build-backend image smoke-postgres

## doctor — check Node, Corepack, bao, and required dev ports (no secret values printed)
doctor:
	node --disable-warning=MODULE_TYPELESS_PACKAGE_JSON scripts/lib/run-doctor.mjs

## deps — install dependencies (immutable)
deps:
	corepack yarn install --immutable

## dev — start Backstage in stub mode (zero secrets)
## Wrapped so TechDocs finds a real mkdocs rather than a pyenv shim — see
## scripts/with-mkdocs.sh. Keeping it here rather than in the ws adapter means
## `make dev` behaves identically however it is launched.
dev:
	bash scripts/with-mkdocs.sh corepack yarn start

## dev-facts — `make dev` with the trial store seeded, so the medal badges are
## already there on load instead of appearing two minutes in (the dev database is
## in-memory, so it starts empty on every boot). Needs network; GH_TOKEN for the
## Pages trial.
dev-facts:
	bash scripts/dev-facts.sh

## dev-gitea — start Backstage with the Gitea catalog source (after `make secrets`)
dev-gitea:
	node scripts/preflight-gitea.mjs
	test -f .env.local || { echo "dev-gitea: no .env.local — run 'make secrets' first." >&2; exit 1; }
	set -a; . ./.env.local; set +a; ROOT="$$(cygpath -m "$$PWD" 2>/dev/null || pwd)"; bash scripts/with-mkdocs.sh corepack yarn start --config "$$ROOT/app-config.yaml" --config "$$ROOT/app-config.gitea.yaml"

## smoke-gitea — headless @live check: assert the Gitea entities ingest, then tear down
smoke-gitea:
	node scripts/preflight-gitea.mjs
	bash scripts/smoke-gitea.sh

## smoke-catalog — headless real-ingestion check for the custom Cycle/Saga kinds
## (stub mode — no cluster, no secrets; safe anywhere incl. CI)
smoke-catalog:
	bash scripts/smoke-catalog.sh

## smoke-facts — end-to-end check that the fact source derives a real medal by
## evaluating a live repository (needs network; GH_TOKEN for the Pages trial)
smoke-facts:
	bash scripts/smoke-facts.sh

## theme-swatches — render every page-theme colour (stock + ours) with the
## spec.types using them, to .tmp/theme-swatches.html. Propose colours with
## ARGS='--candidate plum:#4A1942,#7A2E63:why this one'
##
## Both swatch targets import a .ts module through Node's type stripping, which
## is only unflagged from 22.18. package.json engines allows plain "22", so the
## flag is what keeps 22.6–22.17 working; it is accepted and harmless on 24.
theme-swatches:
	node --experimental-strip-types --disable-warning=MODULE_TYPELESS_PACKAGE_JSON scripts/lib/run-theme-swatches.mjs $(ARGS)

## medal-swatches — render every medal badge state to .tmp/medal-swatches.html
## so the states can be compared side by side without booting the app
medal-swatches:
	node --experimental-strip-types --disable-warning=MODULE_TYPELESS_PACKAGE_JSON scripts/lib/run-medal-swatches.mjs $(ARGS)

## history-swatches — render representative medal histories to
## .tmp/history-swatches.html, so the shapes can be compared side by side
## without booting anything. `make dev-history` puts the same cases in the app.
history-swatches:
	node --experimental-strip-types --disable-warning=MODULE_TYPELESS_PACKAGE_JSON scripts/lib/run-history-swatches.mjs $(ARGS)

## dev-history — seed a fabricated medal history into an ALREADY RUNNING dev
## stack, so the history chart can be seen in the app: it needs several runs
## spread over time, and the real sweep writes one an hour stamped now.
##
## Run `make dev-facts` in another terminal first — it boots the stack, writes
## the token this reuses, and sets the GILDI_DEV_SEED gate on the server. The
## runs this writes are FICTION; the dev database is in-memory, so restarting
## the app is the reset.
dev-history:
	node --experimental-strip-types --disable-warning=MODULE_TYPELESS_PACKAGE_JSON scripts/lib/run-dev-history.mjs $(ARGS)

## test — envelope tooling + BDD acceptance (jest-cucumber)
test:
	corepack yarn jest --config jest.envelope.config.cjs

## test-app — the generated app/backend unit tests (backstage-cli)
## CI=true forces a single run — without it backstage-cli watches in a TTY and never exits.
test-app:
	CI=true corepack yarn backstage-cli repo test $(ARGS)

## tsc — typecheck the whole repo (catches wiring/import errors the linter misses)
tsc:
	corepack yarn tsc

## lint — repo lint across all workspaces
lint:
	corepack yarn backstage-cli repo lint

## config-check — validate the app-config: the zero-secret base alone, then the
## base with the production layer the image runs. --lax on the second because
## its ${ENV} references are filled in by the deployment, not by this machine.
config-check:
	corepack yarn backstage-cli config:check --config app-config.yaml
	corepack yarn backstage-cli config:check --lax --config app-config.yaml --config app-config.production.yaml

## secrets — render .env.local from OpenBao (browser OIDC login)
secrets:
	bash scripts/dev-secrets

## ci — the full local gate: config-check, lint, typecheck, envelope tests, app/backend unit tests
ci: config-check lint tsc test test-app

## build-backend — compile the bundle the container image is built FROM.
## packages/backend/Dockerfile is the stock Backstage host-build shape: it does
## not compile anything, it unpacks dist/skeleton.tar.gz and dist/bundle.tar.gz,
## which only exist after this runs. Skip it and `docker build` fails on a
## missing COPY rather than producing a stale image — but run it on a dirty tree
## and the image carries whatever was compiled, with no record of from what.
## That is why CI builds from a clean checkout and tags by commit sha.
build-backend:
	corepack yarn tsc
	corepack yarn build:backend

## image — build the container image locally, from the same inputs CI uses.
## Tags `backstage:latest` locally; CI tags by sha and pushes to GHCR.
##
## ⚠ A LOCAL IMAGE IS NOT A CI IMAGE. `build-backend` compiles the frontend
## through backstage-cli, which loads app-config.local.yaml if it exists and
## BAKES IT INTO THE STATIC BUNDLE — before docker ever runs, so .dockerignore
## excluding *.local.yaml does not help. Your `app.baseUrl` ends up inside
## dist/static/*.js. No secret leaks (those live in .env.local, which nothing
## compiles), but do not ship a locally built image. CI builds from a clean
## checkout where that file does not exist, which is the one to deploy.
image: build-backend
	corepack yarn build-image

## smoke-postgres — boot the built image on the production config against a
## real Postgres and assert every plugin migrated (needs docker; run `make
## image` first, or pass IMAGE=)
smoke-postgres:
	bash scripts/smoke-postgres.sh $(IMAGE)

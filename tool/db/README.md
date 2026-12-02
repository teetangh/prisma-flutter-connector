# Test database tool

Applies a Prisma schema to a PostgreSQL test database with the Prisma CLI
(`prisma db push`), so the Dart runtime is tested against tables, enums,
constraints and implicit many-to-many join tables that Prisma itself created.
This is a development and CI tool only; nothing here ships in a package.

The Prisma CLI is pinned (`prisma` 7.10.1, with a lockfile).
`package.json` overrides the transitive dependency `effect` to 3.22.6: the
version `@prisma/config` pins (3.20.0) is reported by `npm audit` as
GHSA-7589-6fvf-x4pw (high). With the override `npm audit` reports nothing.

## Use

Only against a database on your own machine: `db push` changes the schema of
the database it is pointed at, and the integration tests empty every table.

```sh
cd tool/db
npm ci
DATABASE_URL=postgresql://postgres:postgres@localhost:5432/pfc_test \
  npx prisma db push --config prisma.config.ts

cd ../../packages/runtime
PFC_TEST_DATABASE_URL=postgresql://postgres:postgres@localhost:5432/pfc_test \
  dart test test/integration
```

`PFC_SCHEMA_PATH` selects another schema (a file or a directory of `.prisma`
files). Without it the synthetic fixture of `packages/schema` is used.

Prisma 7 reads the connection URL from `prisma.config.ts`, not from the
schema, which is why this directory has one.

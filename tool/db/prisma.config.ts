// Prisma CLI configuration for the test database.
//
// Prisma 7 no longer reads the connection URL from the schema; the CLI takes
// it from here. PFC_SCHEMA_PATH selects the schema (a file or a directory of
// .prisma files); it defaults to the synthetic fixture of packages/schema.
import path from 'node:path';
import { defineConfig } from 'prisma/config';

const url = process.env.DATABASE_URL;
if (!url) {
  throw new Error('DATABASE_URL is not set.');
}

export default defineConfig({
  schema:
    process.env.PFC_SCHEMA_PATH ??
    path.join('..', '..', 'packages', 'schema', 'test', 'fixtures', 'synthetic'),
  datasource: { url },
});

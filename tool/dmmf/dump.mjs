#!/usr/bin/env node
// Dumps Prisma's own view of a schema (its DMMF) in a small, stable JSON
// shape, so the Dart resolver in packages/schema can be compared with it.
//
//   node dump.mjs <schema.prisma | schema-directory> [output.json]
//
// A directory is read the way pfc_schema reads it: every .prisma file below
// it, sorted by path. Without an output path the JSON goes to stdout.
//
// The shape is produced by `normalize` below and must stay in step with
// packages/schema/lib/src/dump/normalized_dump.dart.

import { readdirSync, readFileSync, statSync, writeFileSync } from 'node:fs';
import { dirname, join, relative, sep } from 'node:path';
import { createRequire } from 'node:module';

import { getDMMF } from '@prisma/get-dmmf';

const require = createRequire(import.meta.url);

/** Version of the installed @prisma/get-dmmf (its package.json is not exported). */
function prismaVersion() {
  const entry = require.resolve('@prisma/get-dmmf');
  const manifest = join(dirname(dirname(entry)), 'package.json');
  return JSON.parse(readFileSync(manifest, 'utf8')).version;
}

function schemaFiles(path) {
  if (statSync(path).isFile()) return [path];
  const found = [];
  const walk = (dir) => {
    for (const entry of readdirSync(dir, { withFileTypes: true })) {
      const full = join(dir, entry.name);
      if (entry.isDirectory()) walk(full);
      else if (entry.isFile() && entry.name.endsWith('.prisma')) found.push(full);
    }
  };
  walk(path);
  // Plain code-unit order, the same order Dart's String.compareTo gives.
  found.sort((a, b) => (a < b ? -1 : a > b ? 1 : 0));
  if (found.length === 0) throw new Error(`No .prisma files found in ${path}`);
  return found;
}

/** Numbers are compared as text; 1.0 and 1 are the same default. */
function scalarText(value) {
  if (typeof value === 'number') return String(value);
  if (typeof value === 'bigint') return value.toString();
  if (typeof value === 'boolean') return value ? 'true' : 'false';
  return String(value);
}

/**
 * Literal defaults are compared as text. Prisma rewrites a DateTime literal
 * into its own RFC 3339 form, so timestamps are compared as UTC instants.
 */
function literalText(field, value) {
  if (field.type === 'DateTime' && typeof value === 'string') {
    const instant = new Date(value);
    if (!Number.isNaN(instant.getTime())) return instant.toISOString();
  }
  return scalarText(value);
}

function normalizeDefault(field) {
  if (!field.hasDefaultValue) return null;
  const value = field.default;
  if (Array.isArray(value)) return { list: value.map((v) => literalText(field, v)) };
  if (value !== null && typeof value === 'object') {
    return { function: value.name, args: (value.args ?? []).map(scalarText) };
  }
  return { value: literalText(field, value) };
}

function normalizeField(field) {
  return {
    name: field.name,
    dbName: field.dbName ?? null,
    kind: field.kind,
    type: field.type,
    isList: field.isList,
    isRequired: field.isRequired,
    isId: field.isId,
    isUnique: field.isUnique,
    isUpdatedAt: field.isUpdatedAt === true,
    nativeType: field.nativeType
      ? { name: field.nativeType[0], args: field.nativeType[1].map(String) }
      : null,
    default: normalizeDefault(field),
    relationName: field.relationName ?? null,
    relationFromFields: field.kind === 'object' ? [...(field.relationFromFields ?? [])] : null,
    relationToFields: field.kind === 'object' ? [...(field.relationToFields ?? [])] : null,
    relationOnDelete: field.relationOnDelete ?? null,
    relationOnUpdate: field.relationOnUpdate ?? null,
  };
}

function normalizeModel(model) {
  return {
    name: model.name,
    dbName: model.dbName ?? null,
    schema: model.schema ?? null,
    primaryKey: model.primaryKey ? [...model.primaryKey.fields] : null,
    uniqueFields: model.uniqueFields.map((fields) => [...fields]),
    fields: model.fields.map(normalizeField),
  };
}

function byName(a, b) {
  return a.name < b.name ? -1 : a.name > b.name ? 1 : 0;
}

function normalize(dmmf) {
  const datamodel = dmmf.datamodel;
  return {
    enums: datamodel.enums
      .map((e) => ({
        name: e.name,
        dbName: e.dbName ?? null,
        values: e.values.map((v) => ({ name: v.name, dbName: v.dbName ?? null })),
      }))
      .sort(byName),
    models: datamodel.models.map(normalizeModel).sort(byName),
    types: (datamodel.types ?? []).map(normalizeModel).sort(byName),
  };
}

function main() {
  const [input, output] = process.argv.slice(2);
  if (!input) {
    console.error('usage: node dump.mjs <schema.prisma | schema-directory> [output.json]');
    process.exit(64);
  }

  const files = schemaFiles(input);
  const datamodel = files.map((file) => [
    relative(process.cwd(), file).split(sep).join('/'),
    readFileSync(file, 'utf8'),
  ]);

  const dmmf = getDMMF({ datamodel });
  if (!dmmf || !dmmf.datamodel) {
    // Prisma rejected the schema. Its message has ANSI colours; strip them.
    const message = String(dmmf?.error?.message ?? dmmf?.reason ?? 'unknown error')
      .replace(/\\u001b\[[0-9;]*m/g, '')
      .replace(/\u001b\[[0-9;]*m/g, '');
    console.error(`Prisma could not read the schema:\n${message}`);
    process.exit(1);
  }

  const result = {
    prismaVersion: prismaVersion(),
    ...normalize(dmmf),
  };
  const json = `${JSON.stringify(result, null, 2)}\n`;
  if (output) {
    writeFileSync(output, json);
    console.error(
      `${files.length} file(s): ${result.models.length} models, ` +
        `${result.enums.length} enums, ${result.types.length} composite types -> ${output}`,
    );
  } else {
    process.stdout.write(json);
  }
}

main();

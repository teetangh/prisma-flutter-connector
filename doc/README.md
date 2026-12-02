# Prisma Flutter Connector

> **This page describes 1.x** (`prisma_flutter_connector` 1.0.0, the published package under `lib/`). Version 2 is a separate rebuild on open pull requests and is described in [./v2/README.md](./v2/README.md).

A type-safe Dart/Flutter ORM with direct database access, inspired by Prisma Client.

## Overview

The Prisma Flutter Connector parses Prisma schema files and generates type-safe Dart code for database operations. Unlike traditional approaches that require a separate backend, this connector talks directly to your database.

## Features

- **Type-Safe Code Generation** - Freezed models with JSON serialization
- **Direct Database Access** - No backend required
- **Multiple Databases** - PostgreSQL, Supabase, SQLite
- **Prisma Schema Compatibility** - Use your existing `.prisma` files

## Quick Start

### 1. Add dependency

```yaml
dependencies:
  prisma_flutter_connector:
    git:
      url: https://github.com/teetangh/prisma-flutter-connector.git
```

### 2. Create a Prisma schema

```prisma
// schema.prisma
datasource db {
  provider = "postgresql"
  url      = env("DATABASE_URL")
}

model User {
  id        String   @id @default(uuid())
  email     String   @unique
  name      String?
  posts     Post[]
  createdAt DateTime @default(now())
}

model Post {
  id        String   @id @default(uuid())
  title     String
  content   String?
  author    User     @relation(fields: [authorId], references: [id])
  authorId  String
}
```

### 3. Generate Dart code

```bash
dart run prisma_flutter_connector:generate \
  --schema path/to/schema.prisma \
  --output lib/generated/

# The generated models are Freezed classes: a second step is required
dart run build_runner build --delete-conflicting-outputs
```

### 4. Use the generated client

```dart
import 'package:your_app/generated/prisma_client.dart';

// `connection` is an open `package:postgres` connection;
// `PostgresAdapter.pooled(pool)` takes a pool instead.
final prisma = PrismaClient(adapter: PostgresAdapter(connection));

// Find all users
final users = await prisma.user.findMany();

// Create a user
final user = await prisma.user.create(
  data: CreateUserInput(
    email: 'test@example.com',
    name: 'Test User',
  ),
);

// Find with filters
final activeUsers = await prisma.user.findMany(
  where: UserWhereInput(
    email: StringFilter(contains: '@company.com'),
  ),
);
```

## Architecture

```
┌─────────────────────────────────────────────────────────────────────┐
│                      CODE GENERATION (Build Time)                    │
│                                                                      │
│   schema.prisma ──→ PrismaParser ──→ Generators ──→ Generated Code  │
└─────────────────────────────────────────────────────────────────────┘
                                    ↓
┌─────────────────────────────────────────────────────────────────────┐
│                     RUNTIME (Query Execution)                        │
│                                                                      │
│   PrismaClient ──→ JsonQuery ──→ SqlCompiler ──→ DatabaseAdapter    │
└─────────────────────────────────────────────────────────────────────┘
```

## Documentation

- [Code Generation](./code-generation/) - Schema parsing and code generation
- [Database Adapters](./database-adapters/) - PostgreSQL, Supabase, SQLite
- [Query System](./query-system/) - SQL compilation and filters
- [Roadmap](./roadmap.md) - Historical (written for 0.1.0)
- [Version 2](./v2/README.md) - The rebuild: what exists on which pull request, and what does not
- [Decisions](./decisions/README.md) - Decision records

## Supported Operations

| Operation | Status |
|-----------|--------|
| findMany | ✅ |
| findUnique | ✅ |
| findFirst | ✅ |
| create | ✅ |
| createMany | ✅ |
| update | ✅ |
| updateMany | ✅ |
| delete | ✅ |
| deleteMany | ✅ |
| count | ✅ |
| upsert | ✅ |
| include (relations) | ✅ |
| aggregate, groupBy | ✅ |

## License

MIT

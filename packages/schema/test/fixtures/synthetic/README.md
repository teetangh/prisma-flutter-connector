# Synthetic fixture

A made-up schema, split over several `.prisma` files, that exists to exercise
the schema front end. It is not any application's schema. Prisma 7 accepts it
(`../synthetic.dmmf.json` is Prisma's own description of it; see
`tool/dmmf/README.md` at the repository root for how to refresh it).

| Construct | Where |
|---|---|
| Schema spread over several files | this directory |
| `previewFeatures` | `config.prisma` |
| Two relations between the same pair of models | `Contract` / `RateCard` in `commerce.prisma` |
| Self-relation, one-to-many | `Class.sharedRecordingsTo`, `Payment.childPayments` |
| Self-relation, one-to-one | `Payment.refundOf` / `Payment.refund` |
| Self-relation, many-to-many | `User.following` / `User.followedBy` |
| Implicit many-to-many, unnamed | `ConsultantProfile` with `SubDomain` and `Tag` |
| Implicit many-to-many, named | `Topic` / `ClassPlan` (`"TopicToClassPlan"`) |
| Foreign key used as the primary key | `OrganizationTaxInfo.organizationId` |
| Primary key without a default | `EmailSuppression.email`, `SupportCaseCounter.year` |
| Compound primary key | `OrgInvoiceCounter` |
| Composite foreign key | `PlanMaterial.class` -> `Class(id, classPlanId)` |
| Enum `@@map` and enum value `@map` | `AppointmentStatus` in `enums.prisma` |
| `Decimal @db.Decimal(18, 6)` | `RateCard.fxRate`, `Payment.exchangeRateAtCheckout` |
| `@db.Timestamptz`, `@db.Timestamptz(3)`, `@db.Date` | `User` |
| `@db.VarChar(n)`, `@db.Text`, `@db.SmallInt` | `User` |
| A model named `Class`, a field named `class` | `expertise.prisma` |
| A relation field written in PascalCase | `User.Payment` |
| `String[]` and an enum list, with list defaults | `User.interests`, `User.roles` |
| `BigInt`, `Bytes`, `Json` | `Payment.amountPaise`, `PlanMaterial.content`, `PlanMaterial.metadata` |
| `cuid()`, `uuid()`, `autoincrement()`, `now()`, `dbgenerated(...)` | ids across the files |
| `@map` on a foreign-key column, `@@map` on models | `Session.userId`, `users`, `sessions` |
| Referential actions | `Cascade`, `Restrict`, `SetNull`, `onUpdate: Cascade` |
| Index with a descending field | `Session`, `Payment` |

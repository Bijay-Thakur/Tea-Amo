# Tea Amo SaaS architecture and delivery plan

## Product decision

Tea Amo becomes a hosted operating system for independent cafes. A customer account owns one cafe location at launch. The database still has an organization and location key so a later multi-location plan does not require another data rewrite. Each cafe configures its own name, currency (ISO 4217), IANA timezone, locale, business-day cutoff, tax rules, service charges, and receipt details. Money is stored as integer minor units with the currency on each financial record. Past sales retain their price and tax snapshots when the menu changes.

## Audit of the current repository (2026-12-10)

The existing product has useful operational features: floor POS, table orders with version checks, payments, menu, inventory and recipes, staff attendance, expenses, reporting, guest orders, and a public site. It is a single-cafe deployment:

* `business_documents` has a global `name = master` record. Many service-role reads and writes in `src/ops.js`, `src/storefront.js`, `src/reset.js`, and `src/index.js` address it without an account key.
* Tables, menu items, ingredients, orders, sales, idempotency keys, audit events, and login usernames have globally unique IDs. Existing SQL functions and reset operations address global rows.
* Public routes and assets are branded for Tea Amo. `PUBLIC_PAGES`, `SERVER_EMAIL_DOMAIN`, Kathmandu business-day logic, and setup scripts assume one cafe.
* The server uses the Supabase service role for numerous requests. Adding a cafe ID only to the browser would still allow cross-account reads or mutations.
* Owner data is largely an editable JSON document, which makes transaction boundaries, auditability, permission checks, and cross-device conflict handling difficult for a SaaS.
* There is no self-service account creation, organization membership, subscription lifecycle, tenant-aware onboarding, or tenant-safe export and deletion.

The legacy schema and endpoints must be treated as one tenant until migration. Do not expose them to newly registered accounts.

## Launch workflows

1. **Sign up and onboard:** email verification, create cafe, configure localization and tax, invite staff, set menu and tables, run a guided sample sale, then go live. The first user is owner. One location per organization is enforced at launch.
2. **Operate:** owner and manager maintain catalog, variants, modifiers, prices, availability, tables, recipes, suppliers, inventory, purchases, waste, shifts, and permissions. Cashier and server create orders; kitchen staff see a production queue. All mutations are location scoped and audited.
3. **Sell:** dine-in, takeaway, and pickup orders use a single state machine. Discounts, service charges, tax, tips, split tenders, refunds, voids, and cash drawer events have explicit permissions and immutable ledger entries. An order has stable line snapshots and an idempotent completion key.
4. **Review:** business-day close, tax totals, tender reconciliation, sales and item mix, labor, stock variance, food cost, and exports use the cafe timezone and retain historical currency and tax snapshots.
5. **Subscribe:** trial, active, past-due, and canceled states gate feature access without deleting operational data. Billing events are verified and idempotent. Payment processor choice is separate from the cafe's customer payment methods.

## Tenant boundary

* Auth identity is global; membership connects a user to an organization and role. A request must resolve exactly one active organization and location from the authenticated session. Client-supplied organization IDs are never authority.
* Every operational table has `organization_id` and `location_id` where appropriate. Foreign keys include those keys so a child row cannot reference another cafe. All authenticated direct database access is protected by RLS. Service-role code must still add an explicit tenant predicate and assert affected row counts.
* Public storefront reads resolve a cafe by a unique published slug. The slug is only a lookup key; private data and mutation functions still use authorization or an unguessable order token.
* Storefront cache keys, storage paths, realtime channels, rate-limit keys, background jobs, exports, backups, and audit logs include the organization ID. A cache or object path without it is a cross-tenant leak.
* Roles: owner, manager, cashier, server, kitchen. Permissions are checked in SQL and API, not hidden only in navigation. Staff may be members of one organization at launch.

## Migration sequence

1. Create the new tenant schema and RLS policies. Verify two independent accounts cannot read or mutate each other's catalog, orders, staff, and finance records.
2. Build onboarding and membership management against the new schema. Require verified email and an explicit cafe slug. Keep legacy login available only for the existing cafe.
3. Move catalog, floor, orders, payments, inventory, and reporting to tenant-aware endpoints and SQL transactions. Replace global `master` document writes with normalized records. Preserve existing version checks and idempotency behavior.
4. Import Tea Amo as the first organization with a dry-run report, ID map, row counts, and financial reconciliation. Switch its traffic only after parity checks; keep a read-only export and rollback path.
5. Turn on subscription enforcement, monitoring, backups, data retention, support tooling, and disaster recovery. Re-run isolation, accounting, and payment tests before production release.

## Acceptance gates

* Two cafe accounts can independently onboard, configure currency/timezone/tax, invite staff, create orders, complete and refund sales, manage stock, and export reports. Their users and public sites never see each other's private data.
* A complete sale cannot be duplicated by retries; a stale table update returns a conflict; financial and inventory postings commit or roll back together.
* Refunds and voids leave an audit trail. Closed business-day totals reconcile to tender and tax ledgers. Existing Tea Amo totals reconcile before its cutover.
* Owner, manager, cashier, server, and kitchen permissions are tested at the API and database layers. Disabling a member revokes subsequent access.
* Trials, billing webhooks, past-due handling, cancellations, exports, and account deletion are exercised in a staging environment.

## Current delivery state

The accompanying migration creates a tenant-safe foundation for new cafe accounts. Existing single-cafe APIs and SQL functions are **not yet migrated** to it. The application is not ready to accept a second cafe until the migration sequence and acceptance gates above are complete.

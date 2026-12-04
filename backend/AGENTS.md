# AGENTS.md — Banana POS Sync Backend

Laravel 13 + MySQL REST API that the Flutter app (`lib/data/services/laravel_api_client.dart`) talks to for offline-first cloud sync (spec.md §7.3). This backend is deploy-only infrastructure for the phone app: there is no web UI.

## 1. Wire Contract Is Sacred
- Route paths, HTTP methods, JSON keys and status semantics are consumed by the Flutter client. Never rename or reshape them without a coordinated client release.
  - `GET  /api/v1/health` → `{status, server_instance_id, api_version (string), has_users (bool)}`
  - `POST /api/v1/auth/register|login` → `{token, user:{uuid,email,name}, server_instance_id}`; failed login must be **422**, never 401 (401 means "server wiped, relink" on the client).
  - `POST /api/v1/auth/logout` (Bearer).
  - `POST /api/v1/sync/push` → `{server_instance_id, server_seq, results[]}`; every mutation gets exactly one ack (`applied | duplicate_ignored | conflict_stale | validation_error`).
  - `GET  /api/v1/sync/pull?since_seq=&limit=` → `{server_instance_id, next_seq, has_more, changes[]}`.
  - `POST|GET /api/v1/products/{uuid}/image` (multipart upload / raw bytes download, 404 when absent).
- Entity payload keys mirror `lib/data/database/outbox_writer.dart` exactly and are locked by `tests/Unit/EntitySchemaTest.php`.

## 2. Architecture
- `app/Sync/EntitySchema.php` — the only place that defines payload fields, strict types (JSON int for centavos/grams), ISO-8601 UTC canonicalisation, and business rules (paid >= charged, spoilage shape, salary modes).
- `app/Sync/SyncPushService.php` — per-mutation processing inside ONE DB transaction per batch:
  - idempotency: `(user_id, client_mutation_id)` replays the stored, byte-identical ack;
  - append-only union merge for `sale_edits` + `capital_history` (never overwrite, never delete);
  - LWW on the mutation's UTC `updated_at` with `device_id` tie-breaker; older payloads return `conflict_stale` with a full `server_record`;
  - locked-day guard via `LockedDayGuard` (only blocks modifications NEWER than the lock so pre-lock offline work is never stranded).
- `app/Sync/SyncPullService.php` — change feed over `sync_changes.seq` (global auto-increment, gaps are fine); `next_seq` = seq of last returned row.
- `app/Support/DateTimes.php` — all datetimes bind as `Y-m-d H:i:s.u` strings so MySQL DATETIME(6) microsecond precision survives; ISO-8601 at the JSON boundary. Never pass Carbon objects to the query builder.
- `app/Support/ServerMeta.php` — `server_instance_id` lives in the DB, generated once per install; a wiped database intentionally produces a new ID (that is the client's relink signal).
- Domain tables have **no foreign keys on purpose** (offline pushes may split parent/child rows across batches). Referential sanity belongs in sync validation only.

## 3. Hard Invariants
- `user_id` always comes from `$request->user()` (Sanctum). Never trust a client-supplied owner.
- Money/weight are integers only: strict `is_int` checks in `EntitySchema` (floats and numeric strings are rejected).
- All deletions are `deleted_at` tombstones; `sale_edits`/`capital_history`/`settings` have no tombstone column.
- No secrets in code or env samples: DB password, `APP_KEY`, invite codes stay server-side only. The client ever holds just the runtime base URL + its Sanctum token.
- Product images live on the private `local` disk (`storage/app/private/product-images/{user_uuid}/{product_id}.jpg`), streamed only through the authenticated download endpoint. The skeleton's `serve => true` is safe (signed URLs only) — do not switch the disk to public.

## 4. Commands
- Test: `php artisan test`
- Single suite: `php artisan test tests/Feature/SyncPushTest.php`
- Style: `vendor/bin/pint --dirty`
- Migrations (dev): `php artisan migrate:fresh`
- Production MySQL is configured via `DB_*` env vars; never expose MySQL publicly (bind 127.0.0.1, SSH tunnel for admin).

## 5. Testing Rules
- Tests run on SQLite `:memory:` via `phpunit.xml`; `RefreshDatabase` on every feature test.
- Multi-request tests MUST re-resolve auth per request: `SyncTestCase::call()` calls `auth()->forgetGuards()` because Sanctum's RequestGuard caches its user for the container's lifetime. Do not remove this.
- New endpoints need feature tests in `tests/Feature/` before merge; payload contract changes need a matching update to `tests/Unit/EntitySchemaTest.php`.

## 6. Deployment Pointers
- Caddy configs and the runbook live in `../deploy/` (public-domain and Tailscale variants). PHP needs: `pdo_mysql`, `mbstring`, `openssl`, `gd`, `fileinfo`.
- Required env on the server: `APP_ENV=production`, `APP_URL`, `DB_*`, optional `REGISTRATION_INVITE_CODE` (when unset, registration closes after the first account), `SYNC_TIMEZONE` (must match the stall's timezone for locked-day math), `SYNC_PRODUCT_IMAGE_MAX_KB`.

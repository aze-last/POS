# CLAUDE.md — Banana POS Sync Backend

See `AGENTS.md` in this directory for the authoritative guide (wire contract, sync architecture, invariants, commands, testing rules). Summary:

- This is the Laravel 13 + MySQL sync API consumed by the Flutter app (`laravel_api_client.dart`). All routes under `/api/v1` are part of a fixed wire contract.
- Core sync logic lives in `app/Sync/` (`EntitySchema`, `SyncPushService`, `SyncPullService`, `LockedDayGuard`, `SyncChangeLog`, `EntityRegistry`).
- Never install Laravel Boost here; guidance is already project-specific.
- Test with `php artisan test` (SQLite in-memory). Format with `vendor/bin/pint --dirty`.
- Deployment runbook and Caddy configs: `../deploy/`.

import 'package:drift/drift.dart';

import '../database/app_database.dart';
import '../database/outbox_writer.dart';

/// Repository responsible for daily settlement payouts and settings management.
class PayoutRepository {
  final AppDatabase _db;

  PayoutRepository(this._db);

  DateTime _startOfDay(DateTime d) => DateTime(d.year, d.month, d.day);
  DateTime _endOfDay(DateTime d) =>
      DateTime(d.year, d.month, d.day, 23, 59, 59, 999);

  /// Checks if a day's payout is locked.
  Future<bool> isDayLocked(DateTime date) async {
    final start = _startOfDay(date);
    final end = _endOfDay(date);

    final payout =
        await (_db.select(_db.payouts)..where(
              (p) =>
                  p.date.isBiggerOrEqualValue(start) &
                  p.date.isSmallerOrEqualValue(end) &
                  p.locked.equals(true) &
                  p.deletedAt.isNull(),
            ))
            .get();

    return payout.isNotEmpty;
  }

  /// Retrieves the payout record for a specific day.
  Future<Payout?> getPayoutForDay(DateTime date) {
    final start = _startOfDay(date);
    final end = _endOfDay(date);

    return (_db.select(_db.payouts)..where(
          (p) =>
              p.date.isBiggerOrEqualValue(start) &
              p.date.isSmallerOrEqualValue(end) &
              p.deletedAt.isNull(),
        ))
        .getSingleOrNull();
  }

  /// Streams the payout record for a specific day.
  Stream<Payout?> watchPayoutForDay(DateTime date) {
    final start = _startOfDay(date);
    final end = _endOfDay(date);

    return (_db.select(_db.payouts)..where(
          (p) =>
              p.date.isBiggerOrEqualValue(start) &
              p.date.isSmallerOrEqualValue(end) &
              p.deletedAt.isNull(),
        ))
        .watchSingleOrNull();
  }

  /// Streams payout records for an arbitrary date range.
  Stream<List<Payout>> watchPayoutsForRange(DateTime start, DateTime end) {
    final s = _startOfDay(start);
    final e = _endOfDay(end);

    return (_db.select(_db.payouts)..where(
          (p) =>
              p.date.isBiggerOrEqualValue(s) &
              p.date.isSmallerOrEqualValue(e) &
              p.deletedAt.isNull(),
        ))
        .watch();
  }

  /// Retrieves payout records for an arbitrary date range.
  Future<List<Payout>> getPayoutsForRange(DateTime start, DateTime end) {
    final s = _startOfDay(start);
    final e = _endOfDay(end);

    return (_db.select(_db.payouts)..where(
          (p) =>
              p.date.isBiggerOrEqualValue(s) &
              p.date.isSmallerOrEqualValue(e) &
              p.deletedAt.isNull(),
        ))
        .get();
  }

  /// Saves the settlement amounts for the day and marks the day as locked.
  Future<void> saveAndLockPayout({
    required DateTime date,
    required int toParentsCentavos,
    required int salaryCentavos,
    required int reserveCentavos,
  }) async {
    final start = _startOfDay(date);
    final end = _endOfDay(date);
    final nowUtc = DateTime.now().toUtc();

    await _db.transaction(() async {
      final existing =
          await (_db.select(_db.payouts)..where(
                (p) =>
                    p.date.isBiggerOrEqualValue(start) &
                    p.date.isSmallerOrEqualValue(end) &
                    p.deletedAt.isNull(),
              ))
              .getSingleOrNull();

      final Payout saved;
      if (existing != null) {
        if (existing.locked) {
          throw StateError(
            'Cannot modify locked payout for this date without unlocking it first.',
          );
        }
        await (_db.update(
          _db.payouts,
        )..where((p) => p.id.equals(existing.id))).write(
          PayoutsCompanion(
            toParentsCentavos: Value(toParentsCentavos),
            salaryCentavos: Value(salaryCentavos),
            reserveCentavos: Value(reserveCentavos),
            locked: const Value(true),
            updatedAt: Value(nowUtc),
          ),
        );
        saved = await (_db.select(
          _db.payouts,
        )..where((p) => p.id.equals(existing.id))).getSingle();
      } else {
        saved = await _db
            .into(_db.payouts)
            .insertReturning(
              PayoutsCompanion.insert(
                date: date,
                toParentsCentavos: toParentsCentavos,
                salaryCentavos: salaryCentavos,
                reserveCentavos: reserveCentavos,
                locked: const Value(true),
                updatedAt: Value(nowUtc),
              ),
            );
      }

      await OutboxWriter(_db).enqueueUpsert(
        entityType: 'payouts',
        entityId: saved.id,
        payload: OutboxWriter.payoutPayload(saved),
        baseUpdatedAt: nowUtc,
      );
    });
  }

  /// Unlocks a day payout so sales or expenses can be modified or recalculated.
  Future<void> unlockDay(DateTime date) async {
    final start = _startOfDay(date);
    final end = _endOfDay(date);
    final nowUtc = DateTime.now().toUtc();

    await _db.transaction(() async {
      final targets =
          await (_db.select(_db.payouts)..where(
                (p) =>
                    p.date.isBiggerOrEqualValue(start) &
                    p.date.isSmallerOrEqualValue(end) &
                    p.deletedAt.isNull(),
              ))
              .get();
      if (targets.isEmpty) return;

      await (_db.update(_db.payouts)..where(
            (p) =>
                p.date.isBiggerOrEqualValue(start) &
                p.date.isSmallerOrEqualValue(end) &
                p.deletedAt.isNull(),
          ))
          .write(
            PayoutsCompanion(
              locked: const Value(false),
              updatedAt: Value(nowUtc),
            ),
          );

      final outbox = OutboxWriter(_db);
      for (final target in targets) {
        final updated = await (_db.select(
          _db.payouts,
        )..where((p) => p.id.equals(target.id))).getSingle();
        await outbox.enqueueUpsert(
          entityType: 'payouts',
          entityId: updated.id,
          payload: OutboxWriter.payoutPayload(updated),
          baseUpdatedAt: nowUtc,
        );
      }
    });
  }

  /// Gets current system settings or seeds default if absent.
  Future<Setting> getSettings() async {
    final existing = await _db.select(_db.settings).getSingleOrNull();
    if (existing != null) return existing;

    final nowUtc = DateTime.now().toUtc();
    return _db.transaction(() async {
      final created = await _db
          .into(_db.settings)
          .insertReturning(
            SettingsCompanion.insert(
              salaryMode: const Value('percent'),
              salaryPercentBasisPoints: const Value(3000),
              fixedDailySalaryCentavos: const Value(0),
              updatedAt: Value(nowUtc),
            ),
          );
      await OutboxWriter(_db).enqueueUpsert(
        entityType: 'settings',
        entityId: created.id,
        payload: OutboxWriter.settingsPayload(created),
        baseUpdatedAt: nowUtc,
      );
      return created;
    });
  }

  /// Streams current system settings.
  Stream<Setting> watchSettings() {
    return _db
        .select(_db.settings)
        .watchSingle()
        .asyncMap((setting) async {
          return setting;
        })
        .handleError((_) async* {
          yield await getSettings();
        });
  }

  /// Updates system salary settings.
  Future<void> updateSettings({
    required String salaryMode,
    required int salaryPercentBasisPoints,
    required int fixedDailySalaryCentavos,
  }) async {
    final current = await getSettings();
    final nowUtc = DateTime.now().toUtc();
    await _db.transaction(() async {
      await (_db.update(
        _db.settings,
      )..where((s) => s.id.equals(current.id))).write(
        SettingsCompanion(
          salaryMode: Value(salaryMode),
          salaryPercentBasisPoints: Value(salaryPercentBasisPoints),
          fixedDailySalaryCentavos: Value(fixedDailySalaryCentavos),
          updatedAt: Value(nowUtc),
        ),
      );
      final updated = await (_db.select(
        _db.settings,
      )..where((s) => s.id.equals(current.id))).getSingle();
      await OutboxWriter(_db).enqueueUpsert(
        entityType: 'settings',
        entityId: updated.id,
        payload: OutboxWriter.settingsPayload(updated),
        baseUpdatedAt: nowUtc,
      );
    });
  }
}

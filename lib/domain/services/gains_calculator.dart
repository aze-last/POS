// Pure-Dart domain models and calculations for Gains vs Capital
// and Restock Capital Recovery tracking.
//
// Strictly integer arithmetic (centavos & basis points). Zero Flutter imports.

/// Summary of gains relative to snapshotted capital of sold produce.
class CapitalVsGainSummary {
  final int salesCentavos;
  final int capitalSoldCentavos;
  final int grossGainCentavos;
  final int spoilageCentavos;
  final int otherExpensesCentavos;
  final int netGainCentavos;
  final int grossGainBasisPoints;
  final int netGainBasisPoints;

  const CapitalVsGainSummary({
    required this.salesCentavos,
    required this.capitalSoldCentavos,
    required this.grossGainCentavos,
    required this.spoilageCentavos,
    required this.otherExpensesCentavos,
    required this.netGainCentavos,
    required this.grossGainBasisPoints,
    required this.netGainBasisPoints,
  });

  int get totalLossesAndExpensesCentavos =>
      spoilageCentavos + otherExpensesCentavos;

  bool get isNetLoss => netGainCentavos < 0;
}

/// Summary of restock capital recovery against sales, expenses, and net gain.
class RestockRecoverySummary {
  final int restockCapitalCentavos;
  final int salesCentavos;
  final int capitalSoldCentavos;
  final int spoilageCentavos;
  final int otherExpensesCentavos;
  final int cashAfterExpensesCentavos;
  final int recoveryDeltaCentavos;
  final int recoveryBasisPoints;
  final int netGainCentavos;

  const RestockRecoverySummary({
    required this.restockCapitalCentavos,
    required this.salesCentavos,
    required this.capitalSoldCentavos,
    required this.spoilageCentavos,
    required this.otherExpensesCentavos,
    required this.cashAfterExpensesCentavos,
    required this.recoveryDeltaCentavos,
    required this.recoveryBasisPoints,
    required this.netGainCentavos,
  });

  bool get isRecovered => cashAfterExpensesCentavos >= restockCapitalCentavos;
}

/// Pure integer calculator for Gains vs Capital and Restock Capital Recovery.
class GainsCalculator {
  /// Computes signed basis points (`100% = 10,000 bps`) using integer
  /// round-half-up arithmetic (away from zero on ties).
  ///
  /// Returns `0` when [capitalCentavos] <= 0.
  static int computeGainBasisPoints({
    required int gainCentavos,
    required int capitalCentavos,
  }) {
    if (capitalCentavos <= 0) return 0;
    final absGain = gainCentavos.abs();
    final absBps =
        ((absGain * 10000) + (capitalCentavos ~/ 2)) ~/ capitalCentavos;
    return gainCentavos < 0 ? -absBps : absBps;
  }

  /// Calculates Sold Capital vs Gross/Net Gain and percentages.
  static CapitalVsGainSummary calculateSoldCapitalVsGain({
    required int salesCentavos,
    required int capitalSoldCentavos,
    required int spoilageCentavos,
    required int otherExpensesCentavos,
  }) {
    final grossGain = salesCentavos - capitalSoldCentavos;
    final netGain = grossGain - spoilageCentavos - otherExpensesCentavos;

    return CapitalVsGainSummary(
      salesCentavos: salesCentavos,
      capitalSoldCentavos: capitalSoldCentavos,
      grossGainCentavos: grossGain,
      spoilageCentavos: spoilageCentavos,
      otherExpensesCentavos: otherExpensesCentavos,
      netGainCentavos: netGain,
      grossGainBasisPoints: computeGainBasisPoints(
        gainCentavos: grossGain,
        capitalCentavos: capitalSoldCentavos,
      ),
      netGainBasisPoints: computeGainBasisPoints(
        gainCentavos: netGain,
        capitalCentavos: capitalSoldCentavos,
      ),
    );
  }

  /// Calculates Restock Capital Recovery vs Cash After Expenses and Net Gain.
  static RestockRecoverySummary calculateRestockRecovery({
    required int restockCapitalCentavos,
    required int salesCentavos,
    required int capitalSoldCentavos,
    required int spoilageCentavos,
    required int otherExpensesCentavos,
  }) {
    final cashAfterExpenses = salesCentavos - otherExpensesCentavos;
    final recoveryDelta = cashAfterExpenses - restockCapitalCentavos;
    final netGain =
        salesCentavos -
        capitalSoldCentavos -
        spoilageCentavos -
        otherExpensesCentavos;

    return RestockRecoverySummary(
      restockCapitalCentavos: restockCapitalCentavos,
      salesCentavos: salesCentavos,
      capitalSoldCentavos: capitalSoldCentavos,
      spoilageCentavos: spoilageCentavos,
      otherExpensesCentavos: otherExpensesCentavos,
      cashAfterExpensesCentavos: cashAfterExpenses,
      recoveryDeltaCentavos: recoveryDelta,
      recoveryBasisPoints: computeGainBasisPoints(
        gainCentavos: cashAfterExpenses,
        capitalCentavos: restockCapitalCentavos,
      ),
      netGainCentavos: netGain,
    );
  }
}

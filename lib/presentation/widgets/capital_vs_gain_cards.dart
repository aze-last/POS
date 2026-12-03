import 'package:flutter/material.dart';

import '../../domain/services/gains_calculator.dart';
import '../../domain/utils/formatters.dart';
import '../theme/app_theme.dart';

/// Shared hero card comparing Sold Capital against Gross & Net Gain.
class CapitalVsGainCard extends StatelessWidget {
  final CapitalVsGainSummary gains;
  final int salesCount;
  final int discountsCentavos;
  final String title;

  const CapitalVsGainCard({
    super.key,
    required this.gains,
    required this.salesCount,
    this.discountsCentavos = 0,
    this.title = 'GAINS VS CAPITAL',
  });

  @override
  Widget build(BuildContext context) {
    final netColor = gains.isNetLoss
        ? AppTheme.accentRed
        : AppTheme.accentGreen;
    final netPctText = formatBasisPointsPercent(
      gains.netGainBasisPoints,
      includePlus: true,
    );
    final grossPctText = formatBasisPointsPercent(
      gains.grossGainBasisPoints,
      includePlus: true,
    );

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: gains.isNetLoss
              ? AppTheme.accentRed.withValues(alpha: 0.4)
              : AppTheme.accentGreen.withValues(alpha: 0.45),
          width: 1.5,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Row(
                children: [
                  Icon(Icons.trending_up_rounded, size: 18, color: netColor),
                  const SizedBox(width: 6),
                  Text(
                    title,
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w800,
                      color: AppTheme.textSecondary,
                      letterSpacing: 0.5,
                    ),
                  ),
                ],
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: netColor.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  '$netPctText vs cap',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w900,
                    color: netColor,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'CAPITAL SOLD',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        color: AppTheme.textSecondary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerLeft,
                      child: Text(
                        formatMoney(gains.capitalSoldCentavos),
                        style: const TextStyle(
                          fontSize: 21,
                          fontWeight: FontWeight.w900,
                          color: AppTheme.primaryDark,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    const Text(
                      'NET GAIN',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        color: AppTheme.textSecondary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerRight,
                      child: Text(
                        formatMoney(gains.netGainCentavos),
                        style: TextStyle(
                          fontSize: 22,
                          fontWeight: FontWeight.w900,
                          color: netColor,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          _IntegerRatioBar(
            primaryCentavos: gains.capitalSoldCentavos,
            secondaryCentavos: gains.netGainCentavos,
            primaryColor: AppTheme.primaryDark,
            secondaryColor: netColor,
          ),
          const SizedBox(height: 12),
          const Divider(height: 1),
          const SizedBox(height: 10),
          _DetailLine(
            label:
                'Sales ($salesCount ${salesCount == 1 ? 'sale' : 'sales'}${discountsCentavos > 0 ? ', ${formatMoney(discountsCentavos)} disc.' : ''})',
            value: formatMoney(gains.salesCentavos),
            isBold: true,
          ),
          _DetailLine(
            label: 'Gross Gain ($grossPctText)',
            value: formatMoney(gains.grossGainCentavos),
            valueColor: gains.grossGainCentavos >= 0
                ? AppTheme.accentGreen
                : AppTheme.accentRed,
          ),
          if (gains.totalLossesAndExpensesCentavos > 0)
            _DetailLine(
              label: 'Losses & Expenses',
              value: '-${formatMoney(gains.totalLossesAndExpensesCentavos)}',
              valueColor: AppTheme.accentRed,
            ),
        ],
      ),
    );
  }
}

/// Shared card showing Restock Capital Recovery vs Cash Collected and Net Gain.
class RestockRecoveryCard extends StatelessWidget {
  final RestockRecoverySummary recovery;
  final String title;
  final String? periodSubtitle;
  final VoidCallback? onManageTap;

  const RestockRecoveryCard({
    super.key,
    required this.recovery,
    this.title = 'RESTOCK CAPITAL RECOVERY',
    this.periodSubtitle,
    this.onManageTap,
  });

  @override
  Widget build(BuildContext context) {
    final hasRestock = recovery.restockCapitalCentavos > 0;
    final pctText = hasRestock
        ? '${formatBasisPointsPercent(recovery.recoveryBasisPoints)} recovered'
        : 'No restock logged';
    final statusColor = !hasRestock
        ? AppTheme.textSecondary
        : recovery.isRecovered
        ? AppTheme.accentGreen
        : AppTheme.primaryDark;

    final int barFilled = !hasRestock
        ? 0
        : recovery.cashAfterExpensesCentavos <= 0
        ? 0
        : recovery.cashAfterExpensesCentavos >= recovery.restockCapitalCentavos
        ? 100
        : (recovery.cashAfterExpensesCentavos * 100) ~/
              recovery.restockCapitalCentavos;

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Colors.grey.shade300),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w800,
                        color: AppTheme.textSecondary,
                        letterSpacing: 0.5,
                      ),
                    ),
                    if (periodSubtitle != null)
                      Text(
                        periodSubtitle!,
                        style: const TextStyle(
                          fontSize: 11,
                          color: AppTheme.textSecondary,
                        ),
                      ),
                  ],
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: statusColor.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  pctText,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w800,
                    color: statusColor,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'RESTOCK CAPITAL',
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w700,
                        color: AppTheme.textSecondary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      formatMoney(recovery.restockCapitalCentavos),
                      style: const TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w900,
                        color: AppTheme.primaryDark,
                      ),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    const Text(
                      'CASH IN (SALES − EXP.)',
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w700,
                        color: AppTheme.textSecondary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      formatMoney(recovery.cashAfterExpensesCentavos),
                      style: TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w900,
                        color: recovery.cashAfterExpensesCentavos >= 0
                            ? AppTheme.textPrimary
                            : AppTheme.accentRed,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (hasRestock) ...[
            const SizedBox(height: 10),
            ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: SizedBox(
                height: 8,
                child: Row(
                  children: [
                    if (barFilled > 0)
                      Expanded(
                        flex: barFilled,
                        child: Container(
                          color: recovery.isRecovered
                              ? AppTheme.accentGreen
                              : AppTheme.primaryDark,
                        ),
                      ),
                    if (barFilled < 100)
                      Expanded(
                        flex: 100 - barFilled,
                        child: Container(color: Colors.grey.shade200),
                      ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 8),
            Text(
              recovery.isRecovered
                  ? 'Recovered! +${formatMoney(recovery.recoveryDeltaCentavos)} surplus above restock capital'
                  : '${formatMoney(recovery.recoveryDeltaCentavos.abs())} left to recover restock capital',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: recovery.isRecovered
                    ? AppTheme.accentGreen
                    : AppTheme.textSecondary,
              ),
            ),
          ] else ...[
            const SizedBox(height: 8),
            const Text(
              'Log restock capital purchases to track capital break-even.',
              style: TextStyle(
                fontSize: 12,
                color: AppTheme.textSecondary,
                fontStyle: FontStyle.italic,
              ),
            ),
          ],
          const SizedBox(height: 8),
          const Divider(height: 1),
          const SizedBox(height: 8),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Cumulative Net Gain',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: AppTheme.textSecondary,
                    ),
                  ),
                  Text(
                    formatMoney(recovery.netGainCentavos),
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w900,
                      color: recovery.netGainCentavos >= 0
                          ? AppTheme.accentGreen
                          : AppTheme.accentRed,
                    ),
                  ),
                ],
              ),
              if (onManageTap != null)
                TextButton.icon(
                  onPressed: onManageTap,
                  icon: const Icon(
                    Icons.account_balance_wallet_outlined,
                    size: 16,
                  ),
                  label: const Text('Capital Ledger'),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _IntegerRatioBar extends StatelessWidget {
  final int primaryCentavos;
  final int secondaryCentavos;
  final Color primaryColor;
  final Color secondaryColor;

  const _IntegerRatioBar({
    required this.primaryCentavos,
    required this.secondaryCentavos,
    required this.primaryColor,
    required this.secondaryColor,
  });

  @override
  Widget build(BuildContext context) {
    if (primaryCentavos <= 0 && secondaryCentavos <= 0) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(6),
        child: Container(height: 10, color: Colors.grey.shade200),
      );
    }

    if (secondaryCentavos <= 0) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(6),
        child: Container(
          height: 10,
          color: secondaryCentavos < 0 ? AppTheme.accentRed : primaryColor,
        ),
      );
    }

    final pFlex = primaryCentavos > 0 ? primaryCentavos : 1;
    final sFlex = secondaryCentavos > 0 ? secondaryCentavos : 1;

    return ClipRRect(
      borderRadius: BorderRadius.circular(6),
      child: SizedBox(
        height: 10,
        child: Row(
          children: [
            if (primaryCentavos > 0)
              Expanded(
                flex: pFlex,
                child: Container(color: primaryColor),
              ),
            Expanded(
              flex: sFlex,
              child: Container(color: secondaryColor),
            ),
          ],
        ),
      ),
    );
  }
}

class _DetailLine extends StatelessWidget {
  final String label;
  final String value;
  final bool isBold;
  final Color? valueColor;

  const _DetailLine({
    required this.label,
    required this.value,
    this.isBold = false,
    this.valueColor,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Flexible(
            child: Text(
              label,
              style: TextStyle(
                fontSize: 13,
                fontWeight: isBold ? FontWeight.w700 : FontWeight.w500,
                color: isBold ? AppTheme.textPrimary : AppTheme.textSecondary,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Text(
            value,
            style: TextStyle(
              fontSize: 13,
              fontWeight: isBold ? FontWeight.w900 : FontWeight.bold,
              color: valueColor ?? AppTheme.textPrimary,
            ),
          ),
        ],
      ),
    );
  }
}

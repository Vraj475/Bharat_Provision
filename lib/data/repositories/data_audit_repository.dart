import '../../core/database/database_helper.dart';
import 'khata_repository.dart';

/// Repository for comprehensive data integrity audits
class DataAuditRepository {
  DataAuditRepository([DatabaseHelper? dbHelper])
      : _dbHelper = dbHelper ?? DatabaseHelper.instance;

  final DatabaseHelper _dbHelper;

  /// Audit 1: Stock Quantity Validation
  /// Compares current stock with calculated stock from transaction history
  Future<List<StockDiscrepancy>> auditStockQuantities() async {
    final db = await _dbHelper.database;
    final discrepancies = <StockDiscrepancy>[];

    // Get all active products
    final products = await db.query(
      'products',
      columns: ['id', 'name_gujarati', 'name_english', 'stock_qty'],
      where: 'is_active = 1',
    );

    for (final product in products) {
      final productId = (product['id'] as num?)?.toInt() ?? 0;
      final productName = (product['name_gujarati'] as String?) ??
          (product['name_english'] as String?) ??
          'Product #$productId';
      final currentStock = (product['stock_qty'] as num?)?.toDouble() ?? 0.0;

      // Calculate stock from stock_log entries
      final stockLogResult = await db.rawQuery(
        '''
        SELECT COALESCE(SUM(qty_change), 0) as total_change
        FROM stock_log
        WHERE product_id = ?
        ''',
        [productId],
      );

      final calculatedStock = (stockLogResult.first['total_change'] as num?)?.toDouble() ?? 0.0;
      final difference = (currentStock - calculatedStock).abs();

      // Flag issues
      String? issue;
      if (currentStock < 0) {
        issue = 'negative_stock';
      } else if (difference > 0.01) {
        // Allow 0.01 tolerance for floating point
        issue = 'mismatch';
      }

      if (issue != null) {
        discrepancies.add(StockDiscrepancy(
          productId: productId,
          productName: productName,
          currentStock: currentStock,
          calculatedStock: calculatedStock,
          difference: currentStock - calculatedStock,
          issue: issue,
        ));
      }
    }

    return discrepancies;
  }

  /// Audit 2: Bill Payment Status Validation
  /// Verifies payment_status matches actual paid vs total amounts
  Future<List<PaymentStatusIssue>> auditBillPaymentStatus() async {
    final db = await _dbHelper.database;
    final issues = <PaymentStatusIssue>[];

    final bills = await db.rawQuery('''
      SELECT
        b.id,
        b.bill_number,
        b.total_amount,
        b.paid_amount,
        b.payment_status,
        c.name_gujarati,
        c.name_english
      FROM bills b
      LEFT JOIN customers c ON b.customer_id = c.id
      WHERE b.total_amount > 0
    ''');

    for (final bill in bills) {
      final billId = (bill['id'] as num?)?.toInt() ?? 0;
      final billNumber = (bill['bill_number'] as num?)?.toInt() ?? 0;
      final totalAmount = (bill['total_amount'] as num?)?.toDouble() ?? 0.0;
      final paidAmount = (bill['paid_amount'] as num?)?.toDouble() ?? 0.0;
      final currentStatus = (bill['payment_status'] as String?) ?? 'unpaid';
      final customerName = (bill['name_gujarati'] as String?) ??
          (bill['name_english'] as String?);

      // Calculate expected status
      String expectedStatus;
      String? issue;

      if (paidAmount >= totalAmount - 0.01) {
        expectedStatus = 'paid';
        if (currentStatus != 'paid') {
          issue = 'should_be_paid';
        }
      } else if (paidAmount > 0.01) {
        expectedStatus = 'partial';
        if (currentStatus == 'paid') {
          issue = 'marked_paid_but_unpaid';
        } else if (currentStatus != 'partial') {
          issue = 'should_be_partial';
        }
      } else {
        expectedStatus = 'unpaid';
        if (currentStatus == 'paid') {
          issue = 'marked_paid_but_zero_payment';
        }
      }

      // Check for overpayment
      if (paidAmount > totalAmount + 0.01) {
        issue = 'overpaid';
        expectedStatus = 'overpaid';
      }

      if (issue != null) {
        issues.add(PaymentStatusIssue(
          billId: billId,
          billNumber: billNumber,
          customerName: customerName,
          totalAmount: totalAmount,
          paidAmount: paidAmount,
          currentStatus: currentStatus,
          expectedStatus: expectedStatus,
          issue: issue,
        ));
      }
    }

    return issues;
  }

  /// Audit 3: Khata Entries Continuity Check
  /// Validates transaction chain integrity for each customer
  Future<List<KhataChainBreak>> auditKhataContinuity() async {
    final db = await _dbHelper.database;
    final breaks = <KhataChainBreak>[];

    // Get all customers with khata entries
    final customers = await db.rawQuery('''
      SELECT DISTINCT
        k.customer_id,
        c.name_gujarati,
        c.name_english
      FROM khata_entries k
      LEFT JOIN customers c ON k.customer_id = c.id
      ORDER BY k.customer_id
    ''');

    for (final customer in customers) {
      final customerId = (customer['customer_id'] as num?)?.toInt() ?? 0;
      final customerName = (customer['name_gujarati'] as String?) ??
          (customer['name_english'] as String?) ??
          'Customer #$customerId';

      // Get all entries for this customer in chronological order
      final entries = await db.rawQuery(
        '''
        SELECT
          id,
          date_time,
          type,
          amount,
          balance_after
        FROM khata_entries
        WHERE customer_id = ?
        ORDER BY date_time ASC, id ASC
        ''',
        [customerId],
      );

      double? previousBalance;
      for (int i = 0; i < entries.length; i++) {
        final entry = entries[i];
        final entryId = (entry['id'] as num?)?.toInt() ?? 0;
        final dateTime = DateTime.fromMillisecondsSinceEpoch(
          (entry['date_time'] as num?)?.toInt() ?? 0,
        );
        final type = entry['type'] as String;
        final amount = (entry['amount'] as num?)?.toDouble() ?? 0.0;
        final balanceAfter = (entry['balance_after'] as num?)?.toDouble() ?? 0.0;

        if (previousBalance != null) {
          // Calculate expected balance
          final expectedBalance = type == 'debit'
              ? previousBalance + amount
              : previousBalance - amount;

          // Check for balance jump (tolerance of 0.01 for floating point)
          final difference = (balanceAfter - expectedBalance).abs();
          if (difference > 0.01) {
            breaks.add(KhataChainBreak(
              customerId: customerId,
              customerName: customerName,
              entryId: entryId,
              previousBalance: previousBalance,
              expectedBalance: expectedBalance,
              actualBalance: balanceAfter,
              dateTime: dateTime,
              issue: 'balance_jump',
            ));
          }
        }

        // Check for negative balance (shouldn't happen with proper credit limits)
        if (balanceAfter < -0.01) {
          breaks.add(KhataChainBreak(
            customerId: customerId,
            customerName: customerName,
            entryId: entryId,
            previousBalance: previousBalance,
            expectedBalance: 0.0,
            actualBalance: balanceAfter,
            dateTime: dateTime,
            issue: 'negative_balance',
          ));
        }

        previousBalance = balanceAfter;
      }
    }

    return breaks;
  }

  /// Fix stock discrepancies by updating product stock to match calculated value
  Future<int> fixStockDiscrepancies(List<StockDiscrepancy> discrepancies) async {
    final db = await _dbHelper.database;
    int fixed = 0;

    await db.transaction((txn) async {
      for (final disc in discrepancies) {
        if (disc.issue == 'mismatch' || disc.issue == 'negative_stock') {
          await txn.update(
            'products',
            {'stock_qty': disc.calculatedStock},
            where: 'id = ?',
            whereArgs: [disc.productId],
          );
          fixed++;
        }
      }
    });

    return fixed;
  }

  /// Fix payment status issues by updating bill payment_status
  Future<int> fixPaymentStatusIssues(List<PaymentStatusIssue> issues) async {
    final db = await _dbHelper.database;
    int fixed = 0;

    await db.transaction((txn) async {
      for (final issue in issues) {
        if (issue.issue != 'overpaid') {
          // Don't auto-fix overpayment - requires manual review
          await txn.update(
            'bills',
            {'payment_status': issue.expectedStatus},
            where: 'id = ?',
            whereArgs: [issue.billId],
          );
          fixed++;
        }
      }
    });

    return fixed;
  }

  /// Fix khata chain breaks by recalculating balances
  Future<int> fixKhataChainBreaks(List<KhataChainBreak> breaks) async {
    final db = await _dbHelper.database;
    int fixed = 0;

    // Group breaks by customer
    final Map<int, List<KhataChainBreak>> breaksByCustomer = {};
    for (final brk in breaks) {
      breaksByCustomer.putIfAbsent(brk.customerId, () => []).add(brk);
    }

    await db.transaction((txn) async {
      for (final customerId in breaksByCustomer.keys) {
        // Recalculate entire chain for this customer
        final entries = await txn.rawQuery(
          '''
          SELECT id, type, amount
          FROM khata_entries
          WHERE customer_id = ?
          ORDER BY date_time ASC, id ASC
          ''',
          [customerId],
        );

        double runningBalance = 0.0;
        for (final entry in entries) {
          final entryId = (entry['id'] as num?)?.toInt() ?? 0;
          final type = entry['type'] as String;
          final amount = (entry['amount'] as num?)?.toDouble() ?? 0.0;

          runningBalance = type == 'debit'
              ? runningBalance + amount
              : runningBalance - amount;

          // Ensure non-negative
          runningBalance = runningBalance.clamp(0.0, double.infinity);

          await txn.update(
            'khata_entries',
            {'balance_after': runningBalance},
            where: 'id = ?',
            whereArgs: [entryId],
          );
          fixed++;
        }

        // Update customer table
        await txn.update(
          'customers',
          {'total_outstanding': runningBalance},
          where: 'id = ?',
          whereArgs: [customerId],
        );
      }
    });

    return fixed;
  }

  /// Query the stock calculation view (uses database view from architectural fix #50)
  Future<List<StockDiscrepancy>> getStockDiscrepanciesFromView() async {
    final db = await _dbHelper.database;
    final discrepancies = <StockDiscrepancy>[];

    try {
      final results = await db.rawQuery('''
        SELECT
          product_id,
          name_gujarati,
          current_stock,
          calculated_stock,
          discrepancy
        FROM v_product_stock_calculated
        WHERE ABS(discrepancy) > 0.01
        ORDER BY ABS(discrepancy) DESC
      ''');

      for (final row in results) {
        final productId = (row['product_id'] as num?)?.toInt() ?? 0;
        final productName = (row['name_gujarati'] as String?) ?? 'Unknown';
        final currentStock = (row['current_stock'] as num?)?.toDouble() ?? 0.0;
        final calculatedStock = (row['calculated_stock'] as num?)?.toDouble() ?? 0.0;
        final difference = (row['discrepancy'] as num?)?.toDouble() ?? 0.0;

        discrepancies.add(StockDiscrepancy(
          productId: productId,
          productName: productName,
          currentStock: currentStock,
          calculatedStock: calculatedStock,
          difference: difference,
          issue: currentStock < 0 ? 'negative_stock' : 'mismatch',
        ));
      }
    } catch (e) {
      // View might not exist in older schema versions
      // Fall back to manual calculation
      return await auditStockQuantities();
    }

    return discrepancies;
  }

  /// Reconcile all stock quantities using the database view
  Future<int> reconcileAllStockQuantities({bool fixDiscrepancies = true}) async {
    final discrepancies = await getStockDiscrepanciesFromView();

    if (!fixDiscrepancies) {
      return discrepancies.length;
    }

    return await fixStockDiscrepancies(discrepancies);
  }

  /// Run all audits and return comprehensive report
  Future<DataAuditReport> runFullAudit() async {
    final stockIssues = await auditStockQuantities();
    final paymentIssues = await auditBillPaymentStatus();
    final khataIssues = await auditKhataContinuity();

    return DataAuditReport(
      stockDiscrepancies: stockIssues,
      paymentStatusIssues: paymentIssues,
      khataChainBreaks: khataIssues,
      auditDateTime: DateTime.now(),
    );
  }
}

/// Comprehensive audit report
class DataAuditReport {
  final List<StockDiscrepancy> stockDiscrepancies;
  final List<PaymentStatusIssue> paymentStatusIssues;
  final List<KhataChainBreak> khataChainBreaks;
  final DateTime auditDateTime;

  DataAuditReport({
    required this.stockDiscrepancies,
    required this.paymentStatusIssues,
    required this.khataChainBreaks,
    required this.auditDateTime,
  });

  int get totalIssues =>
      stockDiscrepancies.length +
      paymentStatusIssues.length +
      khataChainBreaks.length;

  bool get hasIssues => totalIssues > 0;

  String getSummary() {
    if (!hasIssues) {
      return '✓ All checks passed - no issues found';
    }

    final parts = <String>[];
    if (stockDiscrepancies.isNotEmpty) {
      parts.add('${stockDiscrepancies.length} stock issues');
    }
    if (paymentStatusIssues.isNotEmpty) {
      parts.add('${paymentStatusIssues.length} payment issues');
    }
    if (khataChainBreaks.isNotEmpty) {
      parts.add('${khataChainBreaks.length} khata chain issues');
    }

    return '⚠ Found ${parts.join(", ")}';
  }

  Map<String, dynamic> toMap() {
    return {
      'audit_date_time': auditDateTime.toIso8601String(),
      'total_issues': totalIssues,
      'stock_discrepancies': stockDiscrepancies.map((d) => d.toMap()).toList(),
      'payment_status_issues': paymentStatusIssues.map((p) => p.toMap()).toList(),
      'khata_chain_breaks': khataChainBreaks.map((k) => k.toMap()).toList(),
    };
  }
}

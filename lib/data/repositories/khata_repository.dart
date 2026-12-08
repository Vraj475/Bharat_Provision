import 'package:sqflite_common/sqflite.dart';

import '../../core/database/database_helper.dart';
import '../../domain/models/khata_entry.dart';

class KhataRepository {
  KhataRepository([DatabaseHelper? dbHelper])
      : _dbHelper = dbHelper ?? DatabaseHelper.instance;

  final DatabaseHelper _dbHelper;

  Future<double> getBalance(int customerId) async {
    final db = await _dbHelper.database;
    final result = await db.rawQuery(
      '''
      SELECT balance_after FROM khata_entries
      WHERE customer_id = ?
      ORDER BY date_time DESC, id DESC
      LIMIT 1
      ''',
      [customerId],
    );
    if (result.isNotEmpty) {
      return (result.first['balance_after'] as num?)?.toDouble() ?? 0.0;
    }

    final cRows = await db.query(
      'customers',
      columns: ['total_outstanding'],
      where: 'id = ?',
      whereArgs: [customerId],
      limit: 1,
    );
    if (cRows.isNotEmpty) {
      return (cRows.first['total_outstanding'] as num?)?.toDouble() ?? 0.0;
    }
    return 0.0;
  }

  Future<Map<int, double>> getBulkBalances() async {
    final db = await _dbHelper.database;
    final result = await db.rawQuery('''
      SELECT k1.customer_id, k1.balance_after
      FROM khata_entries k1
      INNER JOIN (
        SELECT customer_id, MAX(id) as max_id
        FROM khata_entries
        GROUP BY customer_id
      ) k2 ON k1.customer_id = k2.customer_id AND k1.id = k2.max_id
    ''');
    
    final map = <int, double>{};
    for (final row in result) {
      final cid = row['customer_id'] as int?;
      final bal = (row['balance_after'] as num?)?.toDouble() ?? 0.0;
      if (cid != null) {
        map[cid] = bal;
      }
    }

    final cRows = await db.query(
      'customers',
      columns: ['id', 'total_outstanding'],
      where: 'is_active = 1',
    );
    for (final row in cRows) {
      final cid = row['id'] as int?;
      final out = (row['total_outstanding'] as num?)?.toDouble() ?? 0.0;
      if (cid != null && !map.containsKey(cid)) {
        map[cid] = out;
      }
    }
    return map;
  }

  Future<List<KhataEntry>> getEntries(int customerId, {int? limit}) async {
    var sql = '''
      SELECT * FROM khata_entries
      WHERE customer_id = ?
      ORDER BY date_time DESC, id DESC
    ''';
    if (limit != null) sql += ' LIMIT $limit';

    final db = await _dbHelper.database;
    final maps = await db.rawQuery(sql, [customerId]);
    return maps.map((m) => KhataEntry.fromMap(m)).toList();
  }

  Future<bool> hasEntries(int customerId) async {
    final db = await _dbHelper.database;
    final result = await db.rawQuery(
      'SELECT 1 FROM khata_entries WHERE customer_id = ? LIMIT 1',
      [customerId],
    );
    return result.isNotEmpty;
  }

  Future<List<Map<String, dynamic>>> getCustomerBills(int customerId) async {
    final db = await _dbHelper.database;
    return await db.rawQuery('''
      SELECT id, bill_number, total_amount, paid_amount, payment_mode, payment_status, bill_date, created_at
      FROM bills
      WHERE customer_id = ?
        AND payment_status != 'paid'
        AND (total_amount - paid_amount) > 0.01
      ORDER BY bill_date ASC, id ASC
    ''', [customerId]);
  }

  Future<void> addEntry({
    required int customerId,
    required String type,
    required double amount,
    int? relatedBillId,
    String? note,
  }) async {
    final db = await _dbHelper.database;
    await db.transaction((txn) async {
      final now = DateTime.now().millisecondsSinceEpoch;
      final currentBalance = await _getBalance(txn, customerId);
      final isDebit = type == 'debit';
      final newBalance = isDebit
          ? currentBalance + amount
          : currentBalance - amount;

      final finalBalance = newBalance;

      await txn.insert('khata_entries', {
        'customer_id': customerId,
        'related_bill_id': relatedBillId,
        'date_time': now,
        'type': isDebit ? 'debit' : 'credit',
        'amount': amount,
        'note': note,
        'balance_after': finalBalance,
      });

      await txn.rawUpdate(
        'UPDATE customers SET total_outstanding = ? WHERE id = ?',
        [finalBalance, customerId],
      );

      final nowIso = DateTime.now().toIso8601String();
      final todayStr = nowIso.substring(0, 10);
      final cRows = await txn.query('customers', columns: ['name_gujarati', 'name_english'], where: 'id = ?', whereArgs: [customerId]);
      final cName = (cRows.firstOrNull?['name_gujarati'] as String?) ?? 'ગ્રાહક';

      await txn.insert('khata_ledger', {
        'entry_type': isDebit ? 'debit' : 'credit',
        'account_name': cName,
        'customer_id': customerId,
        'amount': amount,
        'payment_mode': isDebit ? null : 'cash',
        'reference_type': isDebit ? 'udhar' : 'payment',
        'reference_id': relatedBillId,
        'note': note ?? (isDebit ? 'ખાતા ઉધાર' : 'ચુકવણી જમા'),
        'entry_date': todayStr,
        'created_at': nowIso,
      });

      // When payment is recorded, update bills so paid bills are cleared
      if (!isDebit) {
        final today = DateTime.now().toIso8601String().substring(0, 10);
        if (relatedBillId != null) {
          final billRows = await txn.rawQuery(
            'SELECT total_amount, paid_amount FROM bills WHERE id = ?',
            [relatedBillId],
          );
          if (billRows.isNotEmpty) {
            final bRow = billRows.first;
            final total = (bRow['total_amount'] as num?)?.toDouble() ?? 0.0;
            final currentPaid = (bRow['paid_amount'] as num?)?.toDouble() ?? 0.0;
            final newPaid = currentPaid + amount;
            final newStatus = newPaid >= (total - 0.01) ? 'paid' : 'partial';

            await txn.rawUpdate(
              'UPDATE bills SET paid_amount = ?, payment_status = ? WHERE id = ?',
              [newPaid, newStatus, relatedBillId],
            );

            await txn.insert('bill_payments', {
              'bill_id': relatedBillId,
              'customer_id': customerId,
              'amount_paid': amount,
              'payment_mode': 'cash',
              'payment_date': today,
              'note': note ?? 'બિલ ચૂકવણી',
            });
          }
        } else {
          // FIFO: allocate payment across oldest unpaid bills for this customer
          // Use id for ordering since bill_date can be manually edited
          final unpaidBillRows = await txn.rawQuery('''
            SELECT id, total_amount, paid_amount FROM bills
            WHERE customer_id = ? AND payment_status != 'paid' AND (total_amount - paid_amount) > 0.01
            ORDER BY id ASC
          ''', [customerId]);

          double remainingPayment = amount;
          for (final bRow in unpaidBillRows) {
            if (remainingPayment <= 0.01) break;
            final bId = bRow['id'] as int;
            final total = (bRow['total_amount'] as num?)?.toDouble() ?? 0.0;
            final currentPaid = (bRow['paid_amount'] as num?)?.toDouble() ?? 0.0;
            final billRemaining = (total - currentPaid).clamp(0.0, total);
            if (billRemaining <= 0.01) continue;

            final payThis = remainingPayment < billRemaining ? remainingPayment : billRemaining;
            remainingPayment -= payThis;
            final newPaid = currentPaid + payThis;
            final newStatus = newPaid >= (total - 0.01) ? 'paid' : 'partial';

            await txn.rawUpdate(
              'UPDATE bills SET paid_amount = ?, payment_status = ? WHERE id = ?',
              [newPaid, newStatus, bId],
            );

            await txn.insert('bill_payments', {
              'bill_id': bId,
              'customer_id': customerId,
              'amount_paid': payThis,
              'payment_mode': 'cash',
              'payment_date': today,
              'note': note ?? 'ચુકવણી જમા',
            });
          }
        }
      }
    });
  }

  Future<double> _getBalance(Transaction txn, int customerId) async {
    final result = await txn.rawQuery(
      '''
      SELECT balance_after FROM khata_entries
      WHERE customer_id = ?
      ORDER BY date_time DESC, id DESC
      LIMIT 1
      ''',
      [customerId],
    );
    if (result.isNotEmpty) {
      return (result.first['balance_after'] as num?)?.toDouble() ?? 0.0;
    }
    final cRows = await txn.query(
      'customers',
      columns: ['total_outstanding'],
      where: 'id = ?',
      whereArgs: [customerId],
      limit: 1,
    );
    if (cRows.isNotEmpty) {
      return (cRows.first['total_outstanding'] as num?)?.toDouble() ?? 0.0;
    }
    return 0.0;
  }

  Future<void> addUdharFromBill(
    int customerId,
    int billId,
    double amount,
  ) async {
    await addEntry(
      customerId: customerId,
      type: 'debit',
      amount: amount,
      relatedBillId: billId,
      note: 'બીલથી ઉધાર',
    );
  }

  /// Reconciles customer balances between customers.total_outstanding and khata_entries.balance_after
  /// Returns a list of discrepancies found and fixed
  Future<List<BalanceDiscrepancy>> reconcileCustomerBalances({bool fixDiscrepancies = true}) async {
    final db = await _dbHelper.database;
    final discrepancies = <BalanceDiscrepancy>[];

    return await db.transaction((txn) async {
      // Get all active customers
      final customers = await txn.query(
        'customers',
        columns: ['id', 'name_gujarati', 'name_english', 'total_outstanding'],
        where: 'is_active = 1',
      );

      for (final customer in customers) {
        final customerId = customer['id'] as int;
        final customerName = (customer['name_gujarati'] as String?) ??
                            (customer['name_english'] as String?) ??
                            'Customer #$customerId';
        final customerTableBalance = (customer['total_outstanding'] as num?)?.toDouble() ?? 0.0;

        // Get balance from khata_entries (source of truth)
        final khataEntries = await txn.rawQuery(
          '''
          SELECT balance_after FROM khata_entries
          WHERE customer_id = ?
          ORDER BY date_time DESC, id DESC
          LIMIT 1
          ''',
          [customerId],
        );

        double khataEntriesBalance = 0.0;
        if (khataEntries.isNotEmpty) {
          khataEntriesBalance = (khataEntries.first['balance_after'] as num?)?.toDouble() ?? 0.0;
        }

        // Check for discrepancy (allow 0.01 tolerance for floating point precision)
        final difference = (customerTableBalance - khataEntriesBalance).abs();
        if (difference > 0.01) {
          final discrepancy = BalanceDiscrepancy(
            customerId: customerId,
            customerName: customerName,
            customerTableBalance: customerTableBalance,
            khataEntriesBalance: khataEntriesBalance,
            difference: customerTableBalance - khataEntriesBalance,
            fixedAt: fixDiscrepancies ? DateTime.now() : null,
          );
          discrepancies.add(discrepancy);

          // Fix the discrepancy if requested
          if (fixDiscrepancies) {
            await txn.rawUpdate(
              'UPDATE customers SET total_outstanding = ? WHERE id = ?',
              [khataEntriesBalance, customerId],
            );
          }
        }
      }

      return discrepancies;
    });
  }

  /// Validates that all customer balances are consistent
  /// Returns true if all balances match, false if discrepancies exist
  Future<bool> validateBalancesConsistency() async {
    final discrepancies = await reconcileCustomerBalances(fixDiscrepancies: false);
    return discrepancies.isEmpty;
  }

  /// Gets a detailed balance report for a customer showing both sources
  Future<CustomerBalanceReport> getCustomerBalanceReport(int customerId) async {
    final db = await _dbHelper.database;

    final customer = await db.query(
      'customers',
      columns: ['id', 'name_gujarati', 'name_english', 'total_outstanding'],
      where: 'id = ?',
      whereArgs: [customerId],
      limit: 1,
    );

    if (customer.isEmpty) {
      throw ArgumentError('Customer not found: $customerId');
    }

    final customerName = (customer.first['name_gujarati'] as String?) ??
                        (customer.first['name_english'] as String?) ??
                        'Customer #$customerId';
    final customerTableBalance = (customer.first['total_outstanding'] as num?)?.toDouble() ?? 0.0;

    final khataEntries = await db.rawQuery(
      '''
      SELECT balance_after FROM khata_entries
      WHERE customer_id = ?
      ORDER BY date_time DESC, id DESC
      LIMIT 1
      ''',
      [customerId],
    );

    double khataEntriesBalance = 0.0;
    if (khataEntries.isNotEmpty) {
      khataEntriesBalance = (khataEntries.first['balance_after'] as num?)?.toDouble() ?? 0.0;
    }

    final difference = (customerTableBalance - khataEntriesBalance).abs();
    final isConsistent = difference <= 0.01;

    return CustomerBalanceReport(
      customerId: customerId,
      customerName: customerName,
      customerTableBalance: customerTableBalance,
      khataEntriesBalance: khataEntriesBalance,
      isConsistent: isConsistent,
      difference: customerTableBalance - khataEntriesBalance,
    );
  }
}

/// Represents a stock quantity discrepancy
class StockDiscrepancy {
  final int productId;
  final String productName;
  final double currentStock;
  final double calculatedStock;
  final double difference;
  final String issue;

  StockDiscrepancy({
    required this.productId,
    required this.productName,
    required this.currentStock,
    required this.calculatedStock,
    required this.difference,
    required this.issue,
  });

  @override
  String toString() {
    return '$productName (ID: $productId) - Current: $currentStock, Expected: $calculatedStock, Diff: $difference ($issue)';
  }

  Map<String, dynamic> toMap() {
    return {
      'product_id': productId,
      'product_name': productName,
      'current_stock': currentStock,
      'calculated_stock': calculatedStock,
      'difference': difference,
      'issue': issue,
    };
  }
}

/// Represents a bill payment status issue
class PaymentStatusIssue {
  final int billId;
  final int billNumber;
  final String? customerName;
  final double totalAmount;
  final double paidAmount;
  final String currentStatus;
  final String expectedStatus;
  final String issue;

  PaymentStatusIssue({
    required this.billId,
    required this.billNumber,
    this.customerName,
    required this.totalAmount,
    required this.paidAmount,
    required this.currentStatus,
    required this.expectedStatus,
    required this.issue,
  });

  @override
  String toString() {
    return 'Bill #$billNumber${customerName != null ? " ($customerName)" : ""} - '
           'Total: ₹${totalAmount.toStringAsFixed(2)}, '
           'Paid: ₹${paidAmount.toStringAsFixed(2)}, '
           'Status: $currentStatus (Expected: $expectedStatus) - $issue';
  }

  Map<String, dynamic> toMap() {
    return {
      'bill_id': billId,
      'bill_number': billNumber,
      'customer_name': customerName,
      'total_amount': totalAmount,
      'paid_amount': paidAmount,
      'current_status': currentStatus,
      'expected_status': expectedStatus,
      'issue': issue,
    };
  }
}

/// Represents a khata transaction chain break
class KhataChainBreak {
  final int customerId;
  final String customerName;
  final int entryId;
  final double? previousBalance;
  final double expectedBalance;
  final double actualBalance;
  final DateTime dateTime;
  final String issue;

  KhataChainBreak({
    required this.customerId,
    required this.customerName,
    required this.entryId,
    this.previousBalance,
    required this.expectedBalance,
    required this.actualBalance,
    required this.dateTime,
    required this.issue,
  });

  @override
  String toString() {
    return '$customerName (ID: $customerId) - Entry #$entryId at $dateTime - '
           'Expected: ₹${expectedBalance.toStringAsFixed(2)}, '
           'Actual: ₹${actualBalance.toStringAsFixed(2)} - $issue';
  }

  Map<String, dynamic> toMap() {
    return {
      'customer_id': customerId,
      'customer_name': customerName,
      'entry_id': entryId,
      'previous_balance': previousBalance,
      'expected_balance': expectedBalance,
      'actual_balance': actualBalance,
      'date_time': dateTime.toIso8601String(),
      'issue': issue,
    };
  }
}

/// Represents a balance discrepancy between two data sources
class BalanceDiscrepancy {
  final int customerId;
  final String customerName;
  final double customerTableBalance;
  final double khataEntriesBalance;
  final double difference;
  final DateTime? fixedAt;

  BalanceDiscrepancy({
    required this.customerId,
    required this.customerName,
    required this.customerTableBalance,
    required this.khataEntriesBalance,
    required this.difference,
    this.fixedAt,
  });

  @override
  String toString() {
    final status = fixedAt != null ? '✓ Fixed' : '⚠ Not Fixed';
    return '$status: $customerName (ID: $customerId) - '
           'Customer Table: ₹${customerTableBalance.toStringAsFixed(2)}, '
           'Khata Entries: ₹${khataEntriesBalance.toStringAsFixed(2)}, '
           'Difference: ₹${difference.toStringAsFixed(2)}';
  }

  Map<String, dynamic> toMap() {
    return {
      'customer_id': customerId,
      'customer_name': customerName,
      'customer_table_balance': customerTableBalance,
      'khata_entries_balance': khataEntriesBalance,
      'difference': difference,
      'fixed_at': fixedAt?.toIso8601String(),
    };
  }
}

/// Detailed balance report for a customer
class CustomerBalanceReport {
  final int customerId;
  final String customerName;
  final double customerTableBalance;
  final double khataEntriesBalance;
  final bool isConsistent;
  final double difference;

  CustomerBalanceReport({
    required this.customerId,
    required this.customerName,
    required this.customerTableBalance,
    required this.khataEntriesBalance,
    required this.isConsistent,
    required this.difference,
  });

  @override
  String toString() {
    final status = isConsistent ? '✓ Consistent' : '⚠ Inconsistent';
    return '$status: $customerName (ID: $customerId)\n'
           '  Customer Table Balance: ₹${customerTableBalance.toStringAsFixed(2)}\n'
           '  Khata Entries Balance: ₹${khataEntriesBalance.toStringAsFixed(2)}\n'
           '  Difference: ₹${difference.toStringAsFixed(2)}';
  }

  Map<String, dynamic> toMap() {
    return {
      'customer_id': customerId,
      'customer_name': customerName,
      'customer_table_balance': customerTableBalance,
      'khata_entries_balance': khataEntriesBalance,
      'is_consistent': isConsistent,
      'difference': difference,
    };
  }
}

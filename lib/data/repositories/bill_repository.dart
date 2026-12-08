import 'package:sqflite_common/sqflite.dart';

import '../../core/database/database_helper.dart';
import '../../shared/models/bill_model.dart';
import '../../shared/models/bill_item_model.dart';

class BillRepository {
  BillRepository([dynamic dbOrHelper])
      : _dbHelper = dbOrHelper is DatabaseHelper ? dbOrHelper : null,
        _rawDb = dbOrHelper is Database ? dbOrHelper : null;

  final DatabaseHelper? _dbHelper;
  final Database? _rawDb;

  Future<Database> get _db async =>
      _rawDb ?? await (_dbHelper ?? DatabaseHelper.instance).database;

  Future<int> getNextBillNumber() async {
    final db = await _db;
    return db.transaction((txn) async {
      final current = await _nextBillNumberInTransaction(txn);
      await _setBillCounter(txn, current + 1);
      return current;
    });
  }

  Future<int> createBill({
    required int? customerId,
    String? customerNameSnapshot,
    required List<BillItem> items,
    required double discountAmount,
    double otherCharges = 0.0,
    required double paidAmount,
    required String paymentMode,
    int? userId,
  }) async {
    final now = DateTime.now();
    final nowEpoch = now.millisecondsSinceEpoch;
    final nowIso = now.toIso8601String();
    final billDate = nowIso.substring(0, 10);

    double subtotal = 0;
    for (final i in items) {
      subtotal += i.qty * i.sellPriceSnapshot!;
    }
    final totalAmount = subtotal - discountAmount + otherCharges;
    final effectivePaidAmount = paymentMode == 'khata' ? 0.0 : paidAmount;
    final dueAmount = (totalAmount - effectivePaidAmount).clamp(0.0, totalAmount);

    final db = await _db;
    return db.transaction((txn) async {
      int? effectiveCustomerId =
          (customerId != null && customerId > 0) ? customerId : null;
      if (effectiveCustomerId == null &&
          customerNameSnapshot != null &&
          customerNameSnapshot.trim().isNotEmpty) {
        final trimmedName = customerNameSnapshot.trim();
        final existingCustomers = await txn.query(
          'customers',
          columns: ['id'],
          where: 'name_gujarati = ? OR name_english = ?',
          whereArgs: [trimmedName, trimmedName],
          limit: 1,
        );
        if (existingCustomers.isNotEmpty) {
          effectiveCustomerId = existingCustomers.first['id'] as int?;
        } else if (paymentMode == 'khata' || dueAmount > 0) {
          effectiveCustomerId = await txn.insert('customers', {
            'name_gujarati': trimmedName,
            'total_outstanding': 0.0,
            'credit_limit': 2000.0,
            'is_active': 1,
            'created_at': nowIso,
          });
        }
      }

      // Generate bill number atomically within the same transaction
      final billNumber = await _nextBillNumberInTransaction(txn);
      await _setBillCounter(txn, billNumber + 1);
      final itemTable = await _resolveItemTable(txn);
      final itemStockColumn = await _firstExistingColumn(txn, itemTable, [
        'current_stock',
        'stock_qty',
      ]);

      final hasCustomerNameSnapshot = await _columnExists(
        txn,
        'bills',
        'customer_name_snapshot',
      );
      final hasBillDate = await _columnExists(txn, 'bills', 'bill_date');
      final hasDiscount = await _columnExists(txn, 'bills', 'discount');
      final hasDiscountAmount = await _columnExists(
        txn,
        'bills',
        'discount_amount',
      );
      final hasOtherCharges = await _columnExists(
        txn,
        'bills',
        'other_charges',
      );
      final hasTaxAmount = await _columnExists(txn, 'bills', 'tax_amount');
      final hasGstAmount = await _columnExists(txn, 'bills', 'gst_amount');
      final hasCreatedAt = await _columnExists(txn, 'bills', 'created_at');
      final hasPaymentStatus = await _columnExists(
        txn,
        'bills',
        'payment_status',
      );

      final billValues = <String, Object?>{
        'bill_number': billNumber.toString(),
        'customer_id': effectiveCustomerId,
        'subtotal': subtotal,
        'total_amount': totalAmount,
        'paid_amount': effectivePaidAmount,
        'payment_mode': paymentMode,
      };

      if (await _columnExists(txn, 'bills', 'date_time')) {
        billValues['date_time'] = nowEpoch;
      }
      if (hasBillDate) {
        billValues['bill_date'] = billDate;
      }
      if (hasDiscountAmount) {
        billValues['discount_amount'] = discountAmount;
      }
      if (hasDiscount) {
        billValues['discount'] = discountAmount;
      }
      if (hasOtherCharges) {
        billValues['other_charges'] = otherCharges;
      }
      if (hasTaxAmount) {
        billValues['tax_amount'] = 0.0;
      }
      if (hasGstAmount) {
        billValues['gst_amount'] = 0.0;
      }
      if (await _columnExists(txn, 'bills', 'created_by_user_id')) {
        billValues['created_by_user_id'] = userId;
      }
      if (hasCreatedAt) {
        billValues['created_at'] = nowIso;
      }
      if (hasPaymentStatus) {
        billValues['payment_status'] = dueAmount <= 0.0
            ? 'paid'
            : (effectivePaidAmount <= 0.0 ? 'unpaid' : 'partial');
      }
      if (hasCustomerNameSnapshot) {
        billValues['customer_name_snapshot'] =
            (customerNameSnapshot != null &&
                customerNameSnapshot.trim().isNotEmpty)
            ? customerNameSnapshot.trim()
            : null;
      }
      if (otherCharges > 0 && await _columnExists(txn, 'bills', 'notes')) {
        billValues['notes'] = 'અન્ય ચાર્જ: $otherCharges';
      }

      final billId = await txn.insert('bills', billValues);

      final hasStockLog = await _tableExists(txn, 'stock_log');
      final hasStockQty = itemStockColumn != null;
      final hasBillItemProductId = await _columnExists(
        txn,
        'bill_items',
        'product_id',
      );
      final hasBillItemItemId = await _columnExists(
        txn,
        'bill_items',
        'item_id',
      );
      final hasBillItemQty = await _columnExists(txn, 'bill_items', 'qty');
      final hasBillItemQuantity = await _columnExists(
        txn,
        'bill_items',
        'quantity',
      );
      final hasBillItemAmount = await _columnExists(
        txn,
        'bill_items',
        'amount',
      );
      final hasBillItemLineTotal = await _columnExists(
        txn,
        'bill_items',
        'line_total',
      );
      final hasBillItemUnitPrice = await _columnExists(
        txn,
        'bill_items',
        'unit_price',
      );
      final hasBillItemSellPriceSnapshot = await _columnExists(
        txn,
        'bill_items',
        'sell_price_snapshot',
      );
      final hasBillItemProductNameSnapshot = await _columnExists(
        txn,
        'bill_items',
        'product_name_snapshot',
      );
      final hasBillItemUnitTypeSnapshot = await _columnExists(
        txn,
        'bill_items',
        'unit_type_snapshot',
      );

      for (final i in items) {
        final lineTotal = i.qty * i.sellPriceSnapshot!;
        final billItemValues = <String, Object?>{'bill_id': billId};
        if (hasBillItemItemId) billItemValues['item_id'] = i.productId;
        if (hasBillItemProductId) billItemValues['product_id'] = i.productId;
        if (hasBillItemQuantity) billItemValues['quantity'] = i.qty;
        if (hasBillItemQty) billItemValues['qty'] = i.qty;
        if (hasBillItemUnitPrice) billItemValues['unit_price'] = i.sellPriceSnapshot;
        if (hasBillItemSellPriceSnapshot) {
          billItemValues['sell_price_snapshot'] = i.sellPriceSnapshot;
        }
        if (hasBillItemLineTotal) billItemValues['line_total'] = lineTotal;
        if (hasBillItemAmount) billItemValues['amount'] = lineTotal;
        if (hasBillItemProductNameSnapshot) {
          billItemValues['product_name_snapshot'] = i.productNameSnapshot;
        }
        if (hasBillItemUnitTypeSnapshot) {
          billItemValues['unit_type_snapshot'] = i.unitTypeSnapshot;
        }
        await txn.insert('bill_items', billItemValues);

        final hasUnitType = await _columnExists(txn, itemTable, 'unit_type');
        String unitTypeStr = '';
        double qtyBefore = 0;

        if (hasStockQty) {
          final columns = [itemStockColumn];
          if (hasUnitType) columns.add('unit_type');
          final stockRow = await txn.query(
            itemTable,
            columns: columns,
            where: 'id = ?',
            whereArgs: [i.productId],
          );
          final first = stockRow.firstOrNull;
          qtyBefore = (first?[itemStockColumn] as num?)?.toDouble() ?? 0;
          if (hasUnitType) {
            unitTypeStr = (first?['unit_type'] as String?)?.trim().toLowerCase() ?? '';
          }
        }

        final isWeightProduct = unitTypeStr == 'weight_kg' ||
            unitTypeStr == 'weight_gram' ||
            unitTypeStr.contains('કિલો') ||
            unitTypeStr == 'kg' ||
            unitTypeStr.contains('kilo') ||
            unitTypeStr.contains('ગ્રામ') ||
            unitTypeStr == 'g' ||
            unitTypeStr.contains('gram');

        final deductQty = isWeightProduct ? i.qty : i.qty.roundToDouble();

        if (hasStockQty && qtyBefore < deductQty) {
          throw ArgumentError(
            'સ્ટોક અપર્યાપ્ત છે (ઉપલબ્ધ: $qtyBefore, માંગેલ: $deductQty)',
          );
        }

        if (itemStockColumn != null) {
          final rowsAffected = await txn.rawUpdate(
            'UPDATE $itemTable SET $itemStockColumn = COALESCE($itemStockColumn, 0) - ? WHERE id = ? AND COALESCE($itemStockColumn, 0) >= ?',
            [deductQty, i.productId, deductQty],
          );

          // If no rows were updated, stock was insufficient
          if (rowsAffected == 0) {
            // Re-check to give accurate error message
            final recheck = await txn.query(
              itemTable,
              columns: [itemStockColumn],
              where: 'id = ?',
              whereArgs: [i.productId],
              limit: 1,
            );
            final actualStock = recheck.isNotEmpty
                ? ((recheck.first[itemStockColumn] as num?)?.toDouble() ?? 0.0)
                : 0.0;
            throw ArgumentError(
              'સ્ટોક અપર્યાપ્ત છે (ઉપલબ્ધ: $actualStock, માંગેલ: $deductQty)',
            );
          }
        }

        if (hasStockLog) {
          final hasProductId = await _columnExists(
            txn,
            'stock_log',
            'product_id',
          );
          final hasItemId = await _columnExists(txn, 'stock_log', 'item_id');
          final hasTransactionType = await _columnExists(
            txn,
            'stock_log',
            'transaction_type',
          );
          final hasQtyChange = await _columnExists(
            txn,
            'stock_log',
            'qty_change',
          );
          final hasQtyBefore = await _columnExists(
            txn,
            'stock_log',
            'qty_before',
          );
          final hasQtyAfter = await _columnExists(
            txn,
            'stock_log',
            'qty_after',
          );
          final hasReferenceId = await _columnExists(
            txn,
            'stock_log',
            'reference_id',
          );
          final hasReferenceType = await _columnExists(
            txn,
            'stock_log',
            'reference_type',
          );
          final hasNote = await _columnExists(txn, 'stock_log', 'note');
          final hasCreatedAtStockLog = await _columnExists(
            txn,
            'stock_log',
            'created_at',
          );

          final stockValues = <String, Object?>{};
          if (hasProductId) stockValues['product_id'] = i.productId;
          if (hasItemId) stockValues['item_id'] = i.productId;
          if (hasTransactionType) stockValues['transaction_type'] = 'sale';
          if (hasQtyChange) stockValues['qty_change'] = -deductQty;
          if (hasQtyBefore) stockValues['qty_before'] = qtyBefore;
          if (hasQtyAfter) stockValues['qty_after'] = qtyBefore - deductQty;
          if (hasReferenceId) stockValues['reference_id'] = billId;
          if (hasReferenceType) stockValues['reference_type'] = 'bill';
          if (hasNote) stockValues['note'] = 'Bill #$billNumber';
          if (hasCreatedAtStockLog) stockValues['created_at'] = nowIso;

          if (stockValues.isNotEmpty) {
            await txn.insert('stock_log', stockValues);
          }
        }
      }

      if (effectiveCustomerId != null && dueAmount > 0) {
        final hasKhataLedger = await _tableExists(txn, 'khata_ledger');
        final hasKhataEntries = await _tableExists(txn, 'khata_entries');
        final hasCustomerOutstanding = await _columnExists(
          txn,
          'customers',
          'total_outstanding',
        );

        double currentBalance = 0.0;
        if (hasKhataEntries) {
          final lastEntry = await txn.rawQuery(
            '''
            SELECT balance_after FROM khata_entries
            WHERE customer_id = ?
            ORDER BY date_time DESC, id DESC
            LIMIT 1
            ''',
            [effectiveCustomerId],
          );
          if (lastEntry.isNotEmpty) {
            currentBalance =
                (lastEntry.first['balance_after'] as num?)?.toDouble() ?? 0.0;
          } else if (hasCustomerOutstanding) {
            final customerRows = await txn.query(
              'customers',
              columns: ['total_outstanding'],
              where: 'id = ?',
              whereArgs: [effectiveCustomerId],
            );
            currentBalance =
                (customerRows.firstOrNull?['total_outstanding'] as num?)
                    ?.toDouble() ??
                0.0;
          }
        } else if (hasCustomerOutstanding) {
          final customerRows = await txn.query(
            'customers',
            columns: ['total_outstanding'],
            where: 'id = ?',
            whereArgs: [effectiveCustomerId],
          );
          currentBalance =
              (customerRows.firstOrNull?['total_outstanding'] as num?)
                  ?.toDouble() ??
              0.0;
        }

        final updatedOutstanding = currentBalance + dueAmount;
        if (hasCustomerOutstanding) {
          await txn.update(
            'customers',
            {'total_outstanding': updatedOutstanding},
            where: 'id = ?',
            whereArgs: [effectiveCustomerId],
          );
        }

        if (hasKhataLedger) {
          await txn.insert('khata_ledger', {
            'entry_type': 'debit',
            'account_name': 'બિલ',
            'customer_id': effectiveCustomerId,
            'amount': dueAmount,
            'payment_mode': paymentMode,
            'reference_type': 'bill',
            'reference_id': billId,
            'note': 'Bill #$billNumber',
            'entry_date': billDate,
            'created_at': nowIso,
          });
        }
        if (hasKhataEntries) {
          await txn.insert('khata_entries', {
            'customer_id': effectiveCustomerId,
            'related_bill_id': billId,
            'date_time': nowEpoch,
            'type': 'debit',
            'amount': dueAmount,
            'note': 'Bill #$billNumber',
            'balance_after': updatedOutstanding,
          });
        }
      }

      await _setBillCounter(txn, billNumber + 1);

      return billId;
    });
  }

  bool _schemaIntrospected = false;
  final Set<String> _existingTables = {};
  final Map<String, Set<String>> _tableColumns = {};

  Future<void> _ensureSchemaIntrospected(DatabaseExecutor db) async {
    if (_schemaIntrospected) return;

    final tables = await db.rawQuery("SELECT name FROM sqlite_master WHERE type = 'table'");
    for (final row in tables) {
      final tableName = row['name']?.toString() ?? '';
      _existingTables.add(tableName);

      final columns = await db.rawQuery('PRAGMA table_info($tableName)');
      _tableColumns[tableName] = columns.map((c) => c['name']?.toString() ?? '').toSet();
    }
    _schemaIntrospected = true;
  }

  /// Resets the schema introspection cache.
  /// Call this after running database migrations or schema changes at runtime.
  void resetSchemaCache() {
    _schemaIntrospected = false;
    _existingTables.clear();
    _tableColumns.clear();
  }

  Future<bool> _tableExists(DatabaseExecutor db, String tableName) async {
    await _ensureSchemaIntrospected(db);
    return _existingTables.contains(tableName);
  }

  Future<bool> _columnExists(
    DatabaseExecutor db,
    String tableName,
    String columnName,
  ) async {
    await _ensureSchemaIntrospected(db);
    return _tableColumns[tableName]?.contains(columnName) ?? false;
  }

  Future<int> _nextBillNumberInTransaction(Transaction txn) async {
    final counterRows = await txn.rawQuery(
      "SELECT value FROM settings WHERE key = 'bill_counter' LIMIT 1",
    );
    final counterValue = counterRows.isNotEmpty
        ? int.tryParse(counterRows.first['value']?.toString() ?? '') ?? 1
        : 1;

    final maxBillRows = await txn.rawQuery(
      'SELECT COALESCE(MAX(CAST(bill_number AS INTEGER)), 0) AS max_bill FROM bills',
    );
    final maxBill = (maxBillRows.first['max_bill'] as num?)?.toInt() ?? 0;

    return counterValue > maxBill ? counterValue : (maxBill + 1);
  }

  Future<void> _setBillCounter(Transaction txn, int nextValue) async {
    final updated = await txn.update('settings', {
      'value': nextValue.toString(),
    }, where: "key = 'bill_counter'");
    if (updated == 0) {
      await txn.insert('settings', {
        'key': 'bill_counter',
        'value': nextValue.toString(),
      });
    }
  }

  Future<String> _resolveItemTable(DatabaseExecutor txn) async {
    if (await _tableExists(txn, 'items')) return 'items';
    return 'products';
  }

  Future<String?> _firstExistingColumn(
    DatabaseExecutor txn,
    String table,
    List<String> candidates,
  ) async {
    for (final name in candidates) {
      if (await _columnExists(txn, table, name)) return name;
    }
    return null;
  }

  int _resolveBillEpoch(Map<String, dynamic> map) {
    final rawDateTime = map['date_time'];
    if (rawDateTime is int) return rawDateTime;
    if (rawDateTime is num) return rawDateTime.toInt();

    final dateStr =
        (map['bill_date'] ??
                map['created_at'] ??
                DateTime.now().toIso8601String())
            .toString();
    final parsed = DateTime.tryParse(dateStr);
    return (parsed ?? DateTime.now()).millisecondsSinceEpoch;
  }

  Future<Bill?> getById(int id) async {
    final db = await _db;
    final maps = await db.query('bills', where: 'id = ?', whereArgs: [id]);
    if (maps.isEmpty) return null;
    final normalized = Map<String, dynamic>.from(maps.first);
    // Convert old 'date_time' integer column into a usable ISO string 'created_at' and 'bill_date'
    if (normalized['created_at'] == null) {
      normalized['created_at'] = DateTime.fromMillisecondsSinceEpoch(
              _resolveBillEpoch(normalized))
          .toIso8601String();
    }
    if (normalized['bill_date'] == null) {
      normalized['bill_date'] =
          DateTime.tryParse(normalized['created_at'])?.toIso8601String() ??
              normalized['created_at'];
    }
    // Rename old numeric fields to map cleanly to the shared model
    normalized['discount'] ??= normalized['discount_amount'];
    normalized['gst_amount'] ??= normalized['tax_amount'];
    return Bill.fromMap(normalized);
  }

  Future<List<BillItem>> getBillItems(int billId) async {
    final db = await _db;
    final hasItemId = await _columnExists(db, 'bill_items', 'item_id');
    final hasProductId = await _columnExists(db, 'bill_items', 'product_id');

    final joinClause = hasItemId && hasProductId
        ? '(p.id = bi.product_id OR p.id = bi.item_id)'
        : (hasProductId
            ? 'p.id = bi.product_id'
            : (hasItemId ? 'p.id = bi.item_id' : '1=0'));

    final maps = await db.rawQuery('''
      SELECT
        bi.*,
        p.name_gujarati AS prod_name_gu,
        p.name_english AS prod_name_en,
        p.unit_type AS prod_unit_type
      FROM bill_items bi
      LEFT JOIN products p ON $joinClause
      WHERE bi.bill_id = ?
      ORDER BY bi.id ASC
    ''', [billId]);
    return maps.map((m) {
      final normalized = Map<String, dynamic>.from(m);
      normalized['product_id'] ??= normalized['item_id'];
      normalized['qty'] ??= normalized['quantity'];
      normalized['sell_price_snapshot'] ??= normalized['unit_price'];
      normalized['amount'] ??= normalized['line_total'];

      final existingName = (normalized['product_name_snapshot'] as String?)?.trim();
      final pGu = (normalized['prod_name_gu'] as String?)?.trim();
      final pEn = (normalized['prod_name_en'] as String?)?.trim();
      if (pGu != null && pGu.isNotEmpty) {
        normalized['product_name_snapshot'] = pGu;
      } else if (pEn != null && pEn.isNotEmpty) {
        normalized['product_name_snapshot'] = pEn;
      } else if (existingName != null && existingName.isNotEmpty && existingName != '—' && existingName != '-') {
        normalized['product_name_snapshot'] = existingName;
      } else {
        normalized['product_name_snapshot'] = 'ઉત્પાદન #${normalized['product_id']}';
      }

      final existingUnit = (normalized['unit_type_snapshot'] as String?)?.trim();
      final pUnit = (normalized['prod_unit_type'] as String?)?.trim();
      if (pUnit != null && pUnit.isNotEmpty) {
        normalized['unit_type_snapshot'] = pUnit;
      } else if (existingUnit != null && existingUnit.isNotEmpty) {
        normalized['unit_type_snapshot'] = existingUnit;
      } else {
        normalized['unit_type_snapshot'] = 'નંગ';
      }

      return BillItem.fromMap(normalized);
    }).toList();
  }

  Future<double> getSalesTotal(int startEpoch, int endEpoch) async {
    final db = await _db;
    final startIso = DateTime.fromMillisecondsSinceEpoch(startEpoch).toIso8601String();
    final endIso = DateTime.fromMillisecondsSinceEpoch(endEpoch).toIso8601String();
    final result = await db.rawQuery(
      '''
      SELECT COALESCE(SUM(total_amount), 0) as total
      FROM bills
      WHERE created_at >= ? AND created_at <= ?
      ''',
      [startIso, endIso],
    );
    return (result.first['total'] as num?)?.toDouble() ?? 0;
  }

  Future<int> getBillCount(int startEpoch, int endEpoch) async {
    final db = await _db;
    final startIso = DateTime.fromMillisecondsSinceEpoch(startEpoch).toIso8601String();
    final endIso = DateTime.fromMillisecondsSinceEpoch(endEpoch).toIso8601String();
    final result = await db.rawQuery(
      '''
      SELECT COUNT(*) as cnt FROM bills
      WHERE created_at >= ? AND created_at <= ?
      ''',
      [startIso, endIso],
    );
    return result.first['cnt'] as int? ?? 0;
  }

  /// Get all bills that have been modified after creation
  /// Part of architectural fix #52 (immutable bills pattern)
  Future<List<Map<String, dynamic>>> getModifiedBills() async {
    final db = await _db;

    try {
      return await db.rawQuery('''
        SELECT
          id,
          bill_number,
          customer_name_snapshot,
          bill_date,
          total_amount,
          payment_status,
          modified_at,
          created_at
        FROM bills
        WHERE is_modified = 1
        ORDER BY modified_at DESC
      ''');
    } catch (e) {
      // Column might not exist in older schema versions
      return [];
    }
  }

  /// Get count of modified bills
  Future<int> getModifiedBillsCount() async {
    final db = await _db;

    try {
      final result = await db.rawQuery('''
        SELECT COUNT(*) as count
        FROM bills
        WHERE is_modified = 1
      ''');
      return (result.first['count'] as int?) ?? 0;
    } catch (e) {
      return 0;
    }
  }

  /// Check if a specific bill has been modified
  Future<bool> isBillModified(int billId) async {
    final db = await _db;

    try {
      final result = await db.query(
        'bills',
        columns: ['is_modified', 'modified_at'],
        where: 'id = ?',
        whereArgs: [billId],
      );

      if (result.isEmpty) return false;
      return ((result.first['is_modified'] as int?) ?? 0) == 1;
    } catch (e) {
      return false;
    }
  }

  /// Get modification audit trail for a specific bill
  Future<Map<String, dynamic>?> getBillModificationInfo(int billId) async {
    final db = await _db;

    try {
      final result = await db.query(
        'bills',
        columns: ['id', 'bill_number', 'is_modified', 'modified_at', 'created_at'],
        where: 'id = ?',
        whereArgs: [billId],
      );

      if (result.isEmpty) return null;
      return result.first;
    } catch (e) {
      return null;
    }
  }
}

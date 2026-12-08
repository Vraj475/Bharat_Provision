import 'package:sqflite/sqflite.dart';

import '../../core/database/database_helper.dart';
import '../../shared/models/bill_item_model.dart';
import '../../shared/models/bill_model.dart';
import '../../shared/models/return_model.dart';
import '../../shared/models/product_model.dart';

/// Input model for return line items.
class ReturnLine {
  final int billItemId;
  final int productId;
  final String? productName;
  final String? unitType;
  final double qtyReturned;
  final double sellPriceSnapshot;

  ReturnLine({
    required this.billItemId,
    required this.productId,
    this.productName,
    this.unitType,
    required this.qtyReturned,
    required this.sellPriceSnapshot,
  });
}

/// Input model for replacement.
class ReplacementInput {
  final int returnedProductId;
  final double returnedQty;
  final double returnedPricePerKg;
  final int replacementProductId;
  final double replacementPricePerKg;
  final double replacementQtyCalculated;
  final double replacementQtyGiven;
  final double priceDifference;
  final String? differenceMode;

  ReplacementInput({
    required this.returnedProductId,
    required this.returnedQty,
    required this.returnedPricePerKg,
    required this.replacementProductId,
    required this.replacementPricePerKg,
    required this.replacementQtyCalculated,
    required this.replacementQtyGiven,
    required this.priceDifference,
    this.differenceMode,
  });
}

class ReturnRepository {
  ReturnRepository(this._helper);
  final DatabaseHelper _helper;

  Future<List<Bill>> getBillHistory({
    String? query,
    String? paymentStatus,
    DateTime? from,
    DateTime? to,
    int? limit,
  }) async {
    final db = await _helper.database;
    final dateColumn = await _billDateColumn(db);
    final conditions = <String>[];
    final args = <dynamic>[];

    final trimmedQuery = query?.trim() ?? '';
    if (trimmedQuery.isNotEmpty) {
      final like = '%$trimmedQuery%';
      conditions.add(
        '(bill_number LIKE ? OR customer_name_snapshot LIKE ? OR CAST(total_amount AS TEXT) LIKE ?)',
      );
      args.addAll([like, like, like]);
    }

    if (paymentStatus != null && paymentStatus.isNotEmpty) {
      conditions.add('payment_status = ?');
      args.add(paymentStatus);
    }

    if (from != null && to != null) {
      if (dateColumn == 'date_time') {
        final fromEpoch = DateTime(
          from.year,
          from.month,
          from.day,
        ).millisecondsSinceEpoch;
        final toEpoch = DateTime(
          to.year,
          to.month,
          to.day,
          23,
          59,
          59,
          999,
        ).millisecondsSinceEpoch;
        conditions.add('date_time >= ? AND date_time <= ?');
        args.addAll([fromEpoch, toEpoch]);
      } else {
        final fromDate = DateTime(
          from.year,
          from.month,
          from.day,
        ).toIso8601String().substring(0, 10);
        final toDate = DateTime(
          to.year,
          to.month,
          to.day,
        ).toIso8601String().substring(0, 10);
        conditions.add('$dateColumn >= ? AND $dateColumn <= ?');
        args.addAll([fromDate, toDate]);
      }
    }

    final whereClause = conditions.isEmpty
        ? ''
        : 'WHERE ${conditions.join(' AND ')}';
    final limitClause = limit != null ? 'LIMIT $limit' : '';

    final rows = await db.rawQuery('''
      SELECT * FROM bills
      $whereClause
      ORDER BY $dateColumn DESC, id DESC
      $limitClause
    ''', args);

    return rows.map((r) => Bill.fromMap(r)).toList();
  }

  Future<List<Bill>> searchBills(String query) async {
    return getBillHistory(query: query, limit: 30);
  }

  Future<String> _billDateColumn(Database db) async {
    final columns = await db.rawQuery('PRAGMA table_info(bills)');
    final names = columns
        .map((row) => row['name']?.toString())
        .whereType<String>()
        .toList();

    if (names.contains('date_time')) return 'date_time';
    if (names.contains('bill_date')) return 'bill_date';
    if (names.contains('created_at')) return 'created_at';
    return 'id';
  }

  Future<List<BillItem>> getBillItems(int billId) async {
    final db = await _helper.database;
    final rows = await db.rawQuery('''
      SELECT
        bi.*,
        p.name_gujarati AS prod_name_gu,
        p.name_english AS prod_name_en,
        p.unit_type AS prod_unit_type
      FROM bill_items bi
      LEFT JOIN products p ON p.id = bi.product_id
      WHERE bi.bill_id = ?
      ORDER BY bi.id ASC
    ''', [billId]);

    return rows.map((r) {
      final map = Map<String, dynamic>.from(r);
      final rawName = (map['product_name_snapshot'] as String?)?.trim();
      final pGu = (map['prod_name_gu'] as String?)?.trim();
      final pEn = (map['prod_name_en'] as String?)?.trim();
      if (pGu != null && pGu.isNotEmpty) {
        map['product_name_snapshot'] = pGu;
      } else if (pEn != null && pEn.isNotEmpty) {
        map['product_name_snapshot'] = pEn;
      } else if (rawName != null && rawName.isNotEmpty && rawName != '—' && rawName != '-') {
        map['product_name_snapshot'] = rawName;
      } else {
        map['product_name_snapshot'] = 'ઉત્પાદન #${map['product_id']}';
      }

      final rawUnit = (map['unit_type_snapshot'] as String?)?.trim();
      final pUnit = (map['prod_unit_type'] as String?)?.trim();
      if (pUnit != null && pUnit.isNotEmpty) {
        map['unit_type_snapshot'] = pUnit;
      } else if (rawUnit != null && rawUnit.isNotEmpty) {
        map['unit_type_snapshot'] = rawUnit;
      } else {
        map['unit_type_snapshot'] = 'નંગ';
      }
      return BillItem.fromMap(map);
    }).toList();
  }

  Future<List<Product>> getProducts({String? query}) async {
    final db = await _helper.database;
    if (query == null || query.trim().isEmpty) {
      final rows = await db.query(
        'products',
        where: 'is_active = 1',
        orderBy: 'name_gujarati',
      );
      return rows.map((r) => Product.fromMap(r)).toList();
    }
    final like = '%${query.trim()}%';
    final rows = await db.rawQuery(
      '''
      SELECT * FROM products
      WHERE is_active = 1
        AND (name_gujarati LIKE ? OR name_english LIKE ? OR barcode LIKE ?)
      ORDER BY name_gujarati
      LIMIT 50
    ''',
      [like, like, like],
    );
    return rows.map((r) => Product.fromMap(r)).toList();
  }

  Future<int> createReturn({
    required int billId,
    required int? customerId,
    required List<ReturnLine> lines,
    required String returnMode,
    String? notes,
  }) async {
    if (lines.isEmpty) {
      throw ArgumentError('At least one return line is required');
    }

    return await _helper.runInTransaction((txn) async {
      return await _createReturnInternal(
        txn: txn,
        billId: billId,
        customerId: customerId,
        lines: lines,
        returnMode: returnMode,
        notes: notes,
      );
    });
  }

  static String formatUnitName(String? unitTypeStr) {
    if (unitTypeStr == null || unitTypeStr.trim().isEmpty) return 'નંગ';
    final u = unitTypeStr.trim().toLowerCase();
    if (u == 'કિલો' || u == 'kg' || u == 'weight_kg' || u.contains('kilo')) return 'કિલો';
    if (u == 'ગ્રામ' || u == 'gram' || u == 'g' || u == 'weight_gram') return 'ગ્રામ';
    if (u == 'નંગ' || u == 'unit' || u == 'units' || u == 'piece' || u == 'pieces' || u == 'pcs' || u == 'pc') return 'નંગ';
    if (u == 'લીટર' || u == 'liter' || u == 'litre' || u == 'l') return 'લીટર';
    if (u == 'પેકેટ' || u == 'packet' || u == 'pkt') return 'પેકેટ';
    if (u == 'બોક્સ' || u == 'box') return 'બોક્સ';
    return unitTypeStr.trim();
  }

  static bool isWeightUnit(String? unitTypeStr) {
    if (unitTypeStr == null) return false;
    final u = unitTypeStr.trim().toLowerCase();
    return u == 'weight_kg' ||
        u == 'weight_gram' ||
        u.contains('કિલો') ||
        u == 'kg' ||
        u.contains('kilo') ||
        u.contains('ગ્રામ') ||
        u == 'g' ||
        u.contains('gram');
  }

  static bool isKiloUnit(String? unitTypeStr) {
    if (unitTypeStr == null) return false;
    final u = unitTypeStr.trim().toLowerCase();
    return u == 'weight_kg' || u == 'kg' || u.contains('kilo') || u == 'કિલો';
  }

  static bool isGramUnit(String? unitTypeStr) {
    if (unitTypeStr == null) return false;
    final u = unitTypeStr.trim().toLowerCase();
    return u == 'weight_gram' || u == 'g' || u == 'gram' || u == 'ગ્રામ';
  }

  static bool isLiterUnit(String? unitTypeStr) {
    if (unitTypeStr == null) return false;
    final u = unitTypeStr.trim().toLowerCase();
    return u == 'liter' || u == 'litre' || u == 'l' || u == 'લીટર';
  }

  static bool isDecimalUnit(String? unitTypeStr) {
    return isWeightUnit(unitTypeStr) || isLiterUnit(unitTypeStr);
  }

  Future<int> _createReturnInternal({
    required Transaction txn,
    required int billId,
    required int? customerId,
    required List<ReturnLine> lines,
    required String returnMode,
    String? notes,
  }) async {
    final now = DateTime.now().toIso8601String();
    final today = now.substring(0, 10);

    if ((returnMode == 'customer_credit' || returnMode == 'khata_credit') && customerId == null) {
      throw ArgumentError('ગ્રાહક ક્રેડિટ માટે ગ્રાહક પસંદ કરેલ હોવો જરૂરી છે (Customer required for Customer Credit)');
    }

    // Build product summary string for clear identification
    final itemSummaries = <String>[];
    for (final l in lines) {
      final pName = l.productName ?? 'ઉત્પાદન #${l.productId}';
      final uName = formatUnitName(l.unitType);
      final qtyStr = isKiloUnit(l.unitType)
          ? '${(l.qtyReturned * 1000).toStringAsFixed(0)} ગ્રામ (${l.qtyReturned.toStringAsFixed(3)} કિલો)'
          : (l.qtyReturned % 1 == 0
              ? '${l.qtyReturned.toInt()} $uName'
              : '${l.qtyReturned.toStringAsFixed(2)} $uName');
      itemSummaries.add('$pName ($qtyStr)');
    }
    final defaultNote = 'પરત: ${itemSummaries.join(', ')}';
    final computedNotes = (notes != null && notes.trim().isNotEmpty)
        ? '${notes.trim()} - $defaultNote'
        : defaultNote;

    // Calculate total return value
    double totalReturnValue = 0;
    for (final l in lines) {
      totalReturnValue += l.qtyReturned * l.sellPriceSnapshot;
    }

    final returnId = await txn.insert('returns', {
      'original_bill_id': billId,
      'customer_id': customerId,
      'return_date': now,
      'total_return_value': totalReturnValue,
      'return_mode': returnMode,
      'notes': computedNotes,
    });

    for (final line in lines) {
      await txn.insert('return_items', {
        'return_id': returnId,
        'product_id': line.productId,
        'qty_returned': line.qtyReturned,
        'value_at_return': line.qtyReturned * line.sellPriceSnapshot,
      });

      // Update bill item remaining quantity and amount
      final itemRows = await txn.query(
        'bill_items',
        where: 'id = ?',
        whereArgs: [line.billItemId],
      );
      if (itemRows.isNotEmpty) {
        final currentQty = (itemRows.first['qty'] as num?)?.toDouble() ?? line.qtyReturned;
        final remainingQty = (currentQty - line.qtyReturned).clamp(0.0, double.maxFinite);
        final newAmount = remainingQty * line.sellPriceSnapshot;
        await txn.update(
          'bill_items',
          {
            'qty': remainingQty,
            'amount': newAmount,
            'is_returned': remainingQty <= 0.001 ? 1 : 0,
          },
          where: 'id = ?',
          whereArgs: [line.billItemId],
        );
      }

      // stock update + log with validation to prevent double restoration
      final prodRows = await txn.query(
        'products',
        columns: ['stock_qty', 'name_gujarati', 'unit_type'],
        where: 'id = ?',
        whereArgs: [line.productId],
      );
      if (prodRows.isEmpty) continue;
      final unitTypeStr = (prodRows.first['unit_type'] as String?)?.trim().toLowerCase() ?? '';
      final prodName = (prodRows.first['name_gujarati'] as String?) ?? line.productName ?? 'ઉત્પાદન';
      final isDecimal = isDecimalUnit(unitTypeStr);
      final returnQtySanitized = isDecimal ? line.qtyReturned : line.qtyReturned.roundToDouble();
      final qtyBefore = (prodRows.first['stock_qty'] as num?)?.toDouble() ?? 0;
      final qtyAfter = qtyBefore + returnQtySanitized;

      // Check if this specific line was already returned
      final returnItemCheck = await txn.rawQuery(
        'SELECT qty_returned FROM return_items WHERE return_id IN (SELECT id FROM returns WHERE original_bill_id = ?) AND product_id = ?',
        [billId, line.productId],
      );
      final alreadyReturned = returnItemCheck.fold<double>(0.0, (sum, r) => sum + ((r['qty_returned'] as num?)?.toDouble() ?? 0.0));

      // Only restore if not already returned (idempotent check)
      if (alreadyReturned < line.qtyReturned - 0.001) {
        await txn.update(
          'products',
          {'stock_qty': qtyAfter, 'updated_at': now},
          where: 'id = ?',
          whereArgs: [line.productId],
        );
        await txn.insert('stock_log', {
          'product_id': line.productId,
          'transaction_type': 'return',
          'qty_change': returnQtySanitized,
          'qty_before': qtyBefore,
          'qty_after': qtyAfter,
          'reference_id': returnId,
          'reference_type': 'return',
          'note': 'Return for bill #$billId: $prodName ($returnQtySanitized)',
          'created_at': now,
        });
      }
    }

    // Fetch original bill to keep discount, other charges, and GST
    final originalBillRows = await txn.query('bills', where: 'id = ?', whereArgs: [billId]);
    final originalDiscount = (originalBillRows.firstOrNull?['discount'] as num?)?.toDouble() ?? 0.0;
    final originalOtherCharges = (originalBillRows.firstOrNull?['other_charges'] as num?)?.toDouble() ?? 0.0;
    final originalGstAmount = (originalBillRows.firstOrNull?['gst_amount'] as num?)?.toDouble() ?? 0.0;
    final originalGstEnabled = (originalBillRows.firstOrNull?['gst_enabled'] as int?) ?? 0;

    // Update bill total amount and status
    final remaining = await txn.rawQuery(
      'SELECT COUNT(*) as cnt, COALESCE(SUM(amount), 0) as total FROM bill_items WHERE bill_id = ? AND is_returned = 0',
      [billId],
    );
    final remainingCount = (remaining.first['cnt'] as int?) ?? 0;
    final remainingItemsSubtotal = (remaining.first['total'] as num?)?.toDouble() ?? 0.0;

    // Calculate GST proportionally for remaining items if GST was enabled
    double remainingGst = 0.0;
    if (originalGstEnabled == 1 && remainingCount > 0) {
      // Recalculate GST based on remaining subtotal proportion
      final originalSubtotal = (originalBillRows.firstOrNull?['subtotal'] as num?)?.toDouble() ?? 0.0;
      if (originalSubtotal > 0) {
        remainingGst = (remainingItemsSubtotal / originalSubtotal) * originalGstAmount;
      }
    }

    final remainingTotal = remainingCount == 0
        ? 0.0
        : (remainingItemsSubtotal - originalDiscount + originalOtherCharges + remainingGst).clamp(0.0, double.infinity);
    final status = remainingCount == 0 ? 'fully_returned' : 'partial_return';
    await txn.update(
      'bills',
      {
        'subtotal': remainingItemsSubtotal,
        'total_amount': remainingTotal,
        'payment_status': status,
        'is_returned': remainingCount == 0 ? 1 : 0,
        'gst_amount': remainingGst,
      },
      where: 'id = ?',
      whereArgs: [billId],
    );

    // Handle refund modes
    if (returnMode == 'cash_refund') {
      await txn.insert('khata_ledger', {
        'entry_type': 'debit',
        'account_name': 'Cash refund',
        'customer_id': customerId,
        'amount': totalReturnValue,
        'payment_mode': 'cash',
        'reference_type': 'return',
        'reference_id': returnId,
        'note': 'Cash refund for return: $computedNotes',
        'entry_date': today,
        'created_at': now,
      });
    } else if ((returnMode == 'customer_credit' || returnMode == 'khata_credit') && customerId != null) {
      final hasKhataLedger = await _tableExists(txn, 'khata_ledger');
      if (hasKhataLedger) {
        await txn.insert('khata_ledger', {
          'entry_type': 'credit',
          'account_name': 'રીટર્ન જમા',
          'customer_id': customerId,
          'amount': totalReturnValue,
          'payment_mode': null,
          'reference_type': 'return',
          'reference_id': returnId,
          'note': 'Return credit: $computedNotes',
          'entry_date': today,
          'created_at': now,
        });
      }

      // Check current customer balance from khata_entries first, fallback to customers table
      final lastEntry = await txn.rawQuery(
        '''
        SELECT balance_after FROM khata_entries
        WHERE customer_id = ?
        ORDER BY date_time DESC, id DESC
        LIMIT 1
        ''',
        [customerId],
      );
      double currentBalance = 0.0;
      if (lastEntry.isNotEmpty) {
        currentBalance = (lastEntry.first['balance_after'] as num?)?.toDouble() ?? 0.0;
      } else {
        final cRow = await txn.query('customers', columns: ['total_outstanding'], where: 'id = ?', whereArgs: [customerId]);
        currentBalance = (cRow.firstOrNull?['total_outstanding'] as num?)?.toDouble() ?? 0.0;
      }
      final newBalance = (currentBalance - totalReturnValue).clamp(0.0, double.infinity);

      // Insert into khata_entries so customer passbook/statement reflects the return credit
      final hasKhataEntries = await _tableExists(txn, 'khata_entries');
      if (hasKhataEntries) {
        await txn.insert('khata_entries', {
          'customer_id': customerId,
          'related_bill_id': billId,
          'date_time': DateTime.now().millisecondsSinceEpoch,
          'type': 'credit',
          'amount': totalReturnValue,
          'note': 'રીટર્ન જમા: બિલ #$billId',
          'balance_after': newBalance,
        });
      }

      await txn.rawUpdate(
        'UPDATE customers SET total_outstanding = ? WHERE id = ?',
        [newBalance, customerId],
      );
    }

    return returnId;
  }

  /// Process a replace operation (return + replacement) as a single transaction.
  Future<int> createReplace({
    required int billId,
    required int? customerId,
    required ReturnLine returnLine,
    required ReplacementInput replacement,
    required String returnMode,
    String? notes,
  }) async {
    final now = DateTime.now().toIso8601String();
    final today = now.substring(0, 10);

    return await _helper.runInTransaction((txn) async {
      // First, create return part (in same transaction)
      final returnId = await _createReturnInternal(
        txn: txn,
        billId: billId,
        customerId: customerId,
        lines: [returnLine],
        returnMode: returnMode,
        notes: notes,
      );

      // Then apply replacement stock movement and log
      // Decrease replacement product stock
      final replacementProdRows = await txn.query(
        'products',
        columns: ['stock_qty', 'name_gujarati', 'unit_type'],
        where: 'id = ?',
        whereArgs: [replacement.replacementProductId],
      );
      if (replacementProdRows.isEmpty) {
        throw StateError('Replacement product not found');
      }
      final replaceUnitTypeStr = (replacementProdRows.first['unit_type'] as String?)?.trim().toLowerCase() ?? '';
      final isReplaceDecimalProduct = isDecimalUnit(replaceUnitTypeStr);

      final replaceQtyGivenSanitized = isReplaceDecimalProduct
          ? replacement.replacementQtyGiven
          : replacement.replacementQtyGiven.roundToDouble();

      final replaceQtyBefore =
          (replacementProdRows.first['stock_qty'] as num?)?.toDouble() ?? 0;
      final replaceQtyAfter =
          replaceQtyBefore - replaceQtyGivenSanitized;
      await txn.update(
        'products',
        {'stock_qty': replaceQtyAfter, 'updated_at': now},
        where: 'id = ?',
        whereArgs: [replacement.replacementProductId],
      );
      await txn.insert('stock_log', {
        'product_id': replacement.replacementProductId,
        'transaction_type': 'replace_out',
        'qty_change': -replaceQtyGivenSanitized,
        'qty_before': replaceQtyBefore,
        'qty_after': replaceQtyAfter,
        'reference_id': returnId,
        'reference_type': 'replace',
        'note': 'Replacement for return #$returnId',
        'created_at': now,
      });

      // persist replace transaction
      await txn.insert('replace_transactions', {
        'return_id': returnId,
        'returned_product_id': returnLine.productId,
        'returned_qty': returnLine.qtyReturned,
        'returned_value': returnLine.qtyReturned * returnLine.sellPriceSnapshot,
        'replacement_product_id': replacement.replacementProductId,
        'replacement_qty_calculated': replacement.replacementQtyCalculated,
        'replacement_qty_given': replacement.replacementQtyGiven,
        'price_difference': replacement.priceDifference,
        'difference_mode': replacement.differenceMode,
        'created_at': now,
      });

      // Handle price difference
      if (replacement.priceDifference.abs() > 0.01) {
        if (replacement.priceDifference > 0) {
          // customer pays extra
          if (replacement.differenceMode == 'cash') {
            await txn.insert('khata_ledger', {
              'entry_type': 'credit',
              'account_name': 'Replacement extra',
              'customer_id': customerId,
              'amount': replacement.priceDifference,
              'payment_mode': 'cash',
              'reference_type': 'replace',
              'reference_id': returnId,
              'note': 'Customer paid extra for replacement',
              'entry_date': today,
              'created_at': now,
            });
          } else if (replacement.differenceMode == 'khata' || replacement.differenceMode == 'customer_credit') {
            final hasKhataLedger = await _tableExists(txn, 'khata_ledger');
            if (hasKhataLedger) {
              await txn.insert('khata_ledger', {
                'entry_type': 'debit',
                'account_name': 'Replacement extra',
                'customer_id': customerId,
                'amount': replacement.priceDifference,
                'payment_mode': null,
                'reference_type': 'replace',
                'reference_id': returnId,
                'note': 'Replacement extra charge',
                'entry_date': today,
                'created_at': now,
              });
            }
            await txn.rawUpdate(
              'UPDATE customers SET total_outstanding = total_outstanding + ? WHERE id = ?',
              [replacement.priceDifference, customerId],
            );
          }
        } else {
          // shopkeeper refunds difference
          final refundAmount = -replacement.priceDifference;
          if (replacement.differenceMode == 'cash') {
            await txn.insert('khata_ledger', {
              'entry_type': 'debit',
              'account_name': 'Replacement refund',
              'customer_id': customerId,
              'amount': refundAmount,
              'payment_mode': 'cash',
              'reference_type': 'replace',
              'reference_id': returnId,
              'note': 'Cash refund for replacement',
              'entry_date': today,
              'created_at': now,
            });
          } else if (replacement.differenceMode == 'khata' || replacement.differenceMode == 'customer_credit') {
            final hasKhataLedger = await _tableExists(txn, 'khata_ledger');
            if (hasKhataLedger) {
              await txn.insert('khata_ledger', {
                'entry_type': 'credit',
                'account_name': 'Replacement refund',
                'customer_id': customerId,
                'amount': refundAmount,
                'payment_mode': null,
                'reference_type': 'replace',
                'reference_id': returnId,
                'note': 'Replacement refund credit',
                'entry_date': today,
                'created_at': now,
              });
            }
            await txn.rawUpdate(
              'UPDATE customers SET total_outstanding = MAX(0, total_outstanding - ?) WHERE id = ?',
              [refundAmount, customerId],
            );
          }
        }
      }

      return returnId;
    });
  }

  Future<List<ReturnEntry>> getReturnHistory({
    DateTime? from,
    DateTime? to,
    String? returnMode,
  }) async {
    final db = await _helper.database;
    final conditions = <String>[];
    final args = <dynamic>[];

    if (from != null) {
      conditions.add('return_date >= ?');
      args.add(from.toIso8601String());
    }
    if (to != null) {
      conditions.add('return_date <= ?');
      args.add(to.toIso8601String());
    }
    if (returnMode != null && returnMode.isNotEmpty) {
      conditions.add('return_mode = ?');
      args.add(returnMode);
    }

    var where = '';
    if (conditions.isNotEmpty) {
      where = 'WHERE ${conditions.join(' AND ')}';
    }

    final rows = await db.rawQuery('''
      SELECT r.*, b.bill_number, c.name_gujarati as customer_name
      FROM returns r
      LEFT JOIN bills b ON b.id = r.original_bill_id
      LEFT JOIN customers c ON c.id = r.customer_id
      $where
      ORDER BY r.return_date DESC
    ''', args);

    return rows.map((r) => ReturnEntry.fromMap(r)).toList();
  }

  /// Update bill_date for an existing bill (for editing bill dates)
  Future<void> updateBillDate(int billId, String newBillDate) async {
    final db = await _helper.database;
    await db.update(
      'bills',
      {'bill_date': newBillDate},
      where: 'id = ?',
      whereArgs: [billId],
    );
  }

  /// Process full bill replace: updates bill items, calculates inventory delta for each product,
  /// logs stock changes, updates bill total, and handles price difference in Cash / Khata.
  /// Properly creates khata entries for both return and new sale portions.
  Future<void> replaceBill({
    required int billId,
    required int? customerId,
    required List<BillItem> newItems,
    required String paymentMode,
  }) async {
    final now = DateTime.now().toIso8601String();
    final today = now.substring(0, 10);

    await _helper.runInTransaction((txn) async {
      final billRows = await txn.query('bills', where: 'id = ?', whereArgs: [billId]);
      if (billRows.isEmpty) throw StateError('Bill not found');
      final originalTotal = (billRows.first['total_amount'] as num?)?.toDouble() ?? 0.0;
      final originalPaymentStatus = (billRows.first['payment_status'] as String?) ?? 'paid';

      // 1. Calculate return value of non-returned existing items and restore their stock
      final originalItems = await txn.query('bill_items', where: 'bill_id = ? AND is_returned = 0', whereArgs: [billId]);
      double totalOriginalReturnedValue = 0.0;
      for (final r in originalItems) {
        final pid = r['product_id'] as int;
        final q = (r['qty'] as num?)?.toDouble() ?? 0.0;
        final sellPrice = (r['sell_price_snapshot'] as num?)?.toDouble() ?? 0.0;
        totalOriginalReturnedValue += q * sellPrice;

        if (q > 0) {
          final prodRows = await txn.query(
            'products',
            columns: ['stock_qty'],
            where: 'id = ?',
            whereArgs: [pid],
          );
          if (prodRows.isNotEmpty) {
            final qtyBefore = (prodRows.first['stock_qty'] as num?)?.toDouble() ?? 0.0;
            final qtyAfter = qtyBefore + q;
            await txn.update(
              'products',
              {'stock_qty': qtyAfter, 'updated_at': now},
              where: 'id = ?',
              whereArgs: [pid],
            );
            await txn.insert('stock_log', {
              'product_id': pid,
              'transaction_type': 'replace_return',
              'qty_change': q,
              'qty_before': qtyBefore,
              'qty_after': qtyAfter,
              'reference_id': billId,
              'reference_type': 'replace',
              'note': 'Bill replace return for bill #$billId',
              'created_at': now,
            });
          }
        }
      }

      // 2. Create khata entry for the RETURN portion (credit to customer)
      if (customerId != null && totalOriginalReturnedValue > 0.01) {
        final hasKhataEntries = await _tableExists(txn, 'khata_entries');
        final hasKhataLedger = await _tableExists(txn, 'khata_ledger');

        double currentBalance = 0.0;
        if (hasKhataEntries) {
          final lastEntry = await txn.rawQuery(
            'SELECT balance_after FROM khata_entries WHERE customer_id = ? ORDER BY date_time DESC, id DESC LIMIT 1',
            [customerId],
          );
          if (lastEntry.isNotEmpty) {
            currentBalance = (lastEntry.first['balance_after'] as num?)?.toDouble() ?? 0.0;
          }
        } else {
          final cRow = await txn.query('customers', columns: ['total_outstanding'], where: 'id = ?', whereArgs: [customerId]);
          currentBalance = (cRow.firstOrNull?['total_outstanding'] as num?)?.toDouble() ?? 0.0;
        }
        final newBalance = (currentBalance - totalOriginalReturnedValue).clamp(0.0, double.infinity);

        if (hasKhataLedger) {
          await txn.insert('khata_ledger', {
            'entry_type': 'credit',
            'account_name': 'રીટર્ન જમા (બદલી)',
            'customer_id': customerId,
            'amount': totalOriginalReturnedValue,
            'payment_mode': null,
            'reference_type': 'replace_return',
            'reference_id': billId,
            'note': 'Return credit for bill replace: #$billId',
            'entry_date': today,
            'created_at': now,
          });
        }
        if (hasKhataEntries) {
          await txn.insert('khata_entries', {
            'customer_id': customerId,
            'related_bill_id': billId,
            'date_time': DateTime.now().millisecondsSinceEpoch,
            'type': 'credit',
            'amount': totalOriginalReturnedValue,
            'note': 'બદલી વાપસી: બિલ #$billId',
            'balance_after': newBalance,
          });
        }
        await txn.rawUpdate(
          'UPDATE customers SET total_outstanding = ? WHERE id = ?',
          [newBalance, customerId],
        );
      }

      // 3. Insert record into returns table so replace operations appear in Return History
      final returnId = await txn.insert('returns', {
        'original_bill_id': billId,
        'customer_id': customerId,
        'return_date': now,
        'total_return_value': totalOriginalReturnedValue,
        'return_mode': 'replace',
        'notes': 'બીલ બદલો (Full Bill Replace)',
      });

      // 3. Deduct stock for new replacement items
      double newTotal = 0.0;
      for (final item in newItems) {
        newTotal += item.amount;
        if (item.qty > 0) {
          final prodRows = await txn.query(
            'products',
            columns: ['stock_qty'],
            where: 'id = ?',
            whereArgs: [item.productId],
          );
          if (prodRows.isNotEmpty) {
            final qtyBefore = (prodRows.first['stock_qty'] as num?)?.toDouble() ?? 0.0;
            final qtyAfter = qtyBefore - item.qty;
            await txn.update(
              'products',
              {'stock_qty': qtyAfter, 'updated_at': now},
              where: 'id = ?',
              whereArgs: [item.productId],
            );
            await txn.insert('stock_log', {
              'product_id': item.productId,
              'transaction_type': 'replace_out',
              'qty_change': -item.qty,
              'qty_before': qtyBefore,
              'qty_after': qtyAfter,
              'reference_id': returnId,
              'reference_type': 'replace',
              'note': 'Replacement item out for bill #$billId',
              'created_at': now,
            });
          }
        }
      }

      // 4. Update bill_items table (only remove active non-returned items to preserve returned items history)
      await txn.delete('bill_items', where: 'bill_id = ? AND is_returned = 0', whereArgs: [billId]);
      for (final item in newItems) {
        await txn.insert('bill_items', {
          'bill_id': billId,
          'product_id': item.productId,
          'product_name_snapshot': item.productNameSnapshot,
          'unit_type_snapshot': item.unitTypeSnapshot,
          'sell_price_snapshot': item.sellPriceSnapshot,
          'qty': item.qty,
          'amount': item.amount,
          'is_returned': 0,
        });
      }

      final priceDiff = newTotal - originalTotal;
      String newPaymentStatus = originalPaymentStatus;
      double newPaidAmount = (billRows.first['paid_amount'] as num?)?.toDouble() ?? originalTotal;

      if (priceDiff > 0.01) {
        if (paymentMode == 'cash_refund' || paymentMode == 'cash') {
          newPaidAmount += priceDiff;
          newPaymentStatus = 'paid';
        } else {
          // Extra charged to customer's udhaar / khata
          newPaymentStatus = 'partial';
        }
      } else if (priceDiff < -0.01) {
        newPaidAmount = newTotal;
        newPaymentStatus = 'paid';
      }

      // 5. Update bills table with accurate total, paid_amount and payment_status
      await txn.update(
        'bills',
        {
          'total_amount': newTotal,
          'paid_amount': newPaidAmount,
          'is_returned': 0,
          'payment_status': newPaymentStatus,
        },
        where: 'id = ?',
        whereArgs: [billId],
      );

      if (priceDiff.abs() > 0.01) {
        if (priceDiff > 0) {
          if (paymentMode == 'cash_refund' || paymentMode == 'cash') {
            await txn.insert('khata_ledger', {
              'entry_type': 'credit',
              'account_name': 'Replacement extra',
              'customer_id': customerId,
              'amount': priceDiff,
              'payment_mode': 'cash',
              'reference_type': 'replace',
              'reference_id': returnId,
              'note': 'Extra charge for bill replace #$billId',
              'entry_date': today,
              'created_at': now,
            });
          } else if (customerId != null) {
            final hasKhataLedger = await _tableExists(txn, 'khata_ledger');
            if (hasKhataLedger) {
              await txn.insert('khata_ledger', {
                'entry_type': 'debit',
                'account_name': 'Bill replace extra',
                'customer_id': customerId,
                'amount': priceDiff,
                'payment_mode': null,
                'reference_type': 'replace',
                'reference_id': returnId,
                'note': 'Bill replace extra charge',
                'entry_date': today,
                'created_at': now,
              });
            }

            // Sync with customer passbook (khata_entries)
            final lastEntry = await txn.rawQuery(
              '''
              SELECT balance_after FROM khata_entries
              WHERE customer_id = ?
              ORDER BY date_time DESC, id DESC
              LIMIT 1
              ''',
              [customerId],
            );
            double currentBalance = 0.0;
            if (lastEntry.isNotEmpty) {
              currentBalance = (lastEntry.first['balance_after'] as num?)?.toDouble() ?? 0.0;
            } else {
              final cRow = await txn.query('customers', columns: ['total_outstanding'], where: 'id = ?', whereArgs: [customerId]);
              currentBalance = (cRow.firstOrNull?['total_outstanding'] as num?)?.toDouble() ?? 0.0;
            }
            final newBalance = currentBalance + priceDiff;

            final hasKhataEntries = await _tableExists(txn, 'khata_entries');
            if (hasKhataEntries) {
              await txn.insert('khata_entries', {
                'customer_id': customerId,
                'related_bill_id': billId,
                'date_time': DateTime.now().millisecondsSinceEpoch,
                'type': 'debit',
                'amount': priceDiff,
                'note': 'બદલી વધારાની રકમ: બિલ #$billId',
                'balance_after': newBalance,
              });
            }

            await txn.rawUpdate(
              'UPDATE customers SET total_outstanding = ? WHERE id = ?',
              [newBalance, customerId],
            );
          }
        } else {
          final refundAmount = -priceDiff;
          if (paymentMode == 'cash_refund' || paymentMode == 'cash') {
            await txn.insert('expenses', {
              'expense_account_id': null,
              'account_name_snapshot': 'Replacement refund',
              'amount': refundAmount,
              'description': 'Replace refund for bill #$billId',
              'expense_date': today,
              'created_by': 'replace',
              'created_at': now,
            });
            await txn.insert('khata_ledger', {
              'entry_type': 'debit',
              'account_name': 'Replacement refund',
              'customer_id': customerId,
              'amount': refundAmount,
              'payment_mode': 'cash',
              'reference_type': 'replace',
              'reference_id': returnId,
              'note': 'Cash refund for bill replace #$billId',
              'entry_date': today,
              'created_at': now,
            });
          } else if (customerId != null) {
            final hasKhataLedger = await _tableExists(txn, 'khata_ledger');
            if (hasKhataLedger) {
              await txn.insert('khata_ledger', {
                'entry_type': 'credit',
                'account_name': 'Bill replace refund',
                'customer_id': customerId,
                'amount': refundAmount,
                'payment_mode': null,
                'reference_type': 'replace',
                'reference_id': returnId,
                'note': 'Bill replace refund credit',
                'entry_date': today,
                'created_at': now,
              });
            }

            // Sync with customer passbook (khata_entries)
            final lastEntry = await txn.rawQuery(
              '''
              SELECT balance_after FROM khata_entries
              WHERE customer_id = ?
              ORDER BY date_time DESC, id DESC
              LIMIT 1
              ''',
              [customerId],
            );
            double currentBalance = 0.0;
            if (lastEntry.isNotEmpty) {
              currentBalance = (lastEntry.first['balance_after'] as num?)?.toDouble() ?? 0.0;
            } else {
              final cRow = await txn.query('customers', columns: ['total_outstanding'], where: 'id = ?', whereArgs: [customerId]);
              currentBalance = (cRow.firstOrNull?['total_outstanding'] as num?)?.toDouble() ?? 0.0;
            }
            final newBalance = (currentBalance - refundAmount).clamp(0.0, double.infinity);

            final hasKhataEntries = await _tableExists(txn, 'khata_entries');
            if (hasKhataEntries) {
              await txn.insert('khata_entries', {
                'customer_id': customerId,
                'related_bill_id': billId,
                'date_time': DateTime.now().millisecondsSinceEpoch,
                'type': 'credit',
                'amount': refundAmount,
                'note': 'બદલી જમા: બિલ #$billId',
                'balance_after': newBalance,
              });
            }

            await txn.rawUpdate(
              'UPDATE customers SET total_outstanding = ? WHERE id = ?',
              [newBalance, customerId],
            );
          }
        }
      }
    });
  }

  Future<bool> _tableExists(DatabaseExecutor db, String tableName) async {
    final res = await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type='table' AND name=?",
      [tableName],
    );
    return res.isNotEmpty;
  }
}

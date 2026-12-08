import '../../core/database/database_helper.dart';
import '../../shared/models/customer_model.dart';

class CustomerRepository {
  CustomerRepository([DatabaseHelper? dbHelper])
      : _dbHelper = dbHelper ?? DatabaseHelper.instance;

  final DatabaseHelper _dbHelper;

  Future<List<Customer>> getAll() async {
    final db = await _dbHelper.database;
    final maps = await db.query(
      'customers',
      where: 'is_active = 1',
      orderBy: 'name_gujarati ASC',
    );
    return maps.map((m) => Customer.fromMap(m)).toList();
  }

  Future<List<Customer>> search(String query) async {
    if (query.trim().isEmpty) return getAll();
    final db = await _dbHelper.database;
    final q = '%${query.trim()}%';
    final maps = await db.query(
      'customers',
      where:
          'is_active = 1 AND (name_gujarati LIKE ? OR name_english LIKE ? OR phone LIKE ?)',
      whereArgs: [q, q, q],
      orderBy: 'name_gujarati ASC',
    );
    return maps.map((m) => Customer.fromMap(m)).toList();
  }

  Future<Customer?> getById(int id) async {
    final db = await _dbHelper.database;
    final maps = await db.query('customers', where: 'id = ?', whereArgs: [id]);
    if (maps.isEmpty) return null;
    return Customer.fromMap(maps.first);
  }

  Future<int> insert(Customer c) async {
    final db = await _dbHelper.database;
    return db.insert('customers', {
      'name_gujarati': c.nameGujarati,
      'name_english': c.nameEnglish,
      'phone': c.phone,
      'address': c.address,
      'account_type': c.accountType,
      'credit_limit': c.creditLimit,
      'total_outstanding': c.totalOutstanding,
      'is_active': c.isActive ? 1 : 0,
      'created_at': c.createdAt,
    });
  }

  Future<int> update(Customer c) async {
    if (c.id == null) return 0;
    final db = await _dbHelper.database;
    return db.update(
      'customers',
      {
        'name_gujarati': c.nameGujarati,
        'name_english': c.nameEnglish,
        'phone': c.phone,
        'address': c.address,
        'account_type': c.accountType,
        'credit_limit': c.creditLimit,
        'total_outstanding': c.totalOutstanding,
        'is_active': c.isActive ? 1 : 0,
      },
      where: 'id = ?',
      whereArgs: [c.id],
    );
  }

  Future<int> delete(int id) async {
    final db = await _dbHelper.database;
    return db.update(
      'customers',
      {'is_active': 0},
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  /// Deletes a customer and optionally anonymizes their data in related tables
  /// to maintain referential integrity while respecting privacy.
  Future<int> deleteWithCleanup(int id, {bool anonymizeRelated = true}) async {
    final db = await _dbHelper.database;
    return db.transaction((txn) async {
      // Get customer info before deletion
      final customerRows = await txn.query(
        'customers',
        columns: ['name_gujarati', 'name_english', 'phone'],
        where: 'id = ?',
        whereArgs: [id],
      );

      if (customerRows.isEmpty) return 0;

      final customerName = (customerRows.first['name_gujarati'] as String?) ??
          (customerRows.first['name_english'] as String?) ??
          'Deleted Customer';

      // Soft delete the customer
      await txn.update(
        'customers',
        {'is_active': 0},
        where: 'id = ?',
        whereArgs: [id],
      );

      if (anonymizeRelated) {
        // Anonymize customer name in bills
        await txn.rawUpdate(
          'UPDATE bills SET customer_name_snapshot = ? WHERE customer_id = ?',
          ['[Deleted] $customerName', id],
        );

        // Anonymize in khata_entries
        await txn.rawUpdate(
          'UPDATE khata_entries SET note = REPLACE(note, ?, ?) WHERE customer_id = ?',
          [customerName, '[Deleted Customer]', id],
        );

        // Anonymize in khata_ledger
        await txn.rawUpdate(
          'UPDATE khata_ledger SET account_name = ? WHERE customer_id = ?',
          ['[Deleted] $customerName', id],
        );

        // Anonymize in returns
        await txn.rawUpdate(
          'UPDATE returns SET notes = REPLACE(notes, ?, ?) WHERE customer_id = ?',
          [customerName, '[Deleted Customer]', id],
        );

        // Anonymize in bill_payments
        await txn.rawUpdate(
          'UPDATE bill_payments SET note = REPLACE(note, ?, ?) WHERE customer_id = ?',
          [customerName, '[Deleted Customer]', id],
        );
      }

      return 1;
    });
  }

  /// Gets all customers including deleted ones
  Future<List<Customer>> getAllIncludingDeleted() async {
    final db = await _dbHelper.database;
    final maps = await db.query(
      'customers',
      orderBy: 'name_gujarati ASC',
    );
    return maps.map((m) => Customer.fromMap(m)).toList();
  }

  /// Gets only deleted customers
  Future<List<Customer>> getDeletedCustomers() async {
    final db = await _dbHelper.database;
    final maps = await db.query(
      'customers',
      where: 'is_active = 0',
      orderBy: 'name_gujarati ASC',
    );
    return maps.map((m) => Customer.fromMap(m)).toList();
  }
}

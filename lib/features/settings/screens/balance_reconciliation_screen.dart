import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../data/repositories/khata_repository.dart';
import '../../../data/repositories/data_audit_repository.dart';

class BalanceReconciliationScreen extends ConsumerStatefulWidget {
  const BalanceReconciliationScreen({super.key});

  @override
  ConsumerState<BalanceReconciliationScreen> createState() =>
      _BalanceReconciliationScreenState();
}

class _BalanceReconciliationScreenState
    extends ConsumerState<BalanceReconciliationScreen>
    with SingleTickerProviderStateMixin {
  bool _isLoading = false;
  bool _hasRun = false;
  List<BalanceDiscrepancy> _balanceDiscrepancies = [];
  DataAuditReport? _fullAuditReport;
  String? _errorMessage;
  int _selectedTabIndex = 0;
  late TabController _tabController;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 2, vsync: this);
    _tabController.addListener(() {
      if (_tabController.indexIsChanging) {
        setState(() {
          _selectedTabIndex = _tabController.index;
        });
      }
    });
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  Future<void> _runBalanceReconciliation({bool fixIssues = false}) async {
    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    try {
      final khataRepo = KhataRepository();
      final discrepancies = await khataRepo.reconcileCustomerBalances(
        fixDiscrepancies: fixIssues,
      );

      setState(() {
        _balanceDiscrepancies = discrepancies;
        _hasRun = true;
        _isLoading = false;
        _selectedTabIndex = 0;
        _tabController.animateTo(0);
      });

      if (discrepancies.isEmpty) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                fixIssues
                    ? '✓ બધા બેલેન્સ સાચા છે (All balances are correct)'
                    : '✓ કોઈ સમસ્યા નથી (No issues found)',
              ),
              backgroundColor: Colors.green,
            ),
          );
        }
      } else {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                fixIssues
                    ? '✓ ${discrepancies.length} સમસ્યાઓ સુધારી (Fixed ${discrepancies.length} issues)'
                    : '⚠ ${discrepancies.length} સમસ્યાઓ મળી (Found ${discrepancies.length} issues)',
              ),
              backgroundColor: fixIssues ? Colors.green : Colors.orange,
            ),
          );
        }
      }
    } catch (e) {
      setState(() {
        _errorMessage = e.toString();
        _isLoading = false;
      });
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Error: $e'),
            backgroundColor: Colors.red,
          ),
        );
      }
    }
  }

  Future<void> _runFullAudit({bool fixIssues = false}) async {
    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    try {
      final auditRepo = DataAuditRepository();
      final report = await auditRepo.runFullAudit();

      if (fixIssues) {
        // Fix all issues
        await auditRepo.fixStockDiscrepancies(report.stockDiscrepancies);
        await auditRepo.fixPaymentStatusIssues(report.paymentStatusIssues);
        await auditRepo.fixKhataChainBreaks(report.khataChainBreaks);

        // Run audit again to verify fixes
        final verifyReport = await auditRepo.runFullAudit();
        setState(() {
          _fullAuditReport = verifyReport;
          _hasRun = true;
          _isLoading = false;
          _selectedTabIndex = 1;
          _tabController.animateTo(1);
        });

        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                '✓ ${report.totalIssues} સમસ્યાઓ સુધારી (Fixed ${report.totalIssues} issues)',
              ),
              backgroundColor: Colors.green,
            ),
          );
        }
      } else {
        setState(() {
          _fullAuditReport = report;
          _hasRun = true;
          _isLoading = false;
          _selectedTabIndex = 1;
          _tabController.animateTo(1);
        });

        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(report.getSummary()),
              backgroundColor: report.hasIssues ? Colors.orange : Colors.green,
            ),
          );
        }
      }
    } catch (e) {
      setState(() {
        _errorMessage = e.toString();
        _isLoading = false;
      });
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Error: $e'),
            backgroundColor: Colors.red,
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('Data Integrity Audit'),
            Text('ડેટા શુદ્ધતા તપાસ', style: TextStyle(fontSize: 12)),
          ],
        ),
        bottom: TabBar(
          controller: _tabController,
          tabs: const [
            Tab(text: 'Balance Check\nબેલેન્સ'),
            Tab(text: 'Full Audit\nપૂર્ણ તપાસ'),
          ],
        ),
      ),
      body: TabBarView(
        controller: _tabController,
        children: [
          _buildBalanceCheckTab(),
          _buildFullAuditTab(),
        ],
      ),
    );
  }

  Widget _buildBalanceCheckTab() {
    return Padding(
      padding: const EdgeInsets.all(16.0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16.0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Customer Balance Check',
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    'Checks if customer balances are consistent between:\n'
                    '• customers.total_outstanding\n'
                    '• khata_entries.balance_after',
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                child: ElevatedButton.icon(
                  onPressed: _isLoading
                      ? null
                      : () => _runBalanceReconciliation(fixIssues: false),
                  icon: const Icon(Icons.search),
                  label: const Text('Check\nચકાસો'),
                  style: ElevatedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 16),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: ElevatedButton.icon(
                  onPressed: _isLoading
                      ? null
                      : () => _runBalanceReconciliation(fixIssues: true),
                  icon: const Icon(Icons.build),
                  label: const Text('Fix\nસુધારો'),
                  style: ElevatedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 16),
                    backgroundColor: Colors.orange,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 24),
          if (_isLoading && _selectedTabIndex == 0)
            const Center(
              child: Column(
                children: [
                  CircularProgressIndicator(),
                  SizedBox(height: 16),
                  Text('Checking balances...'),
                ],
              ),
            ),
          if (_errorMessage != null)
            Card(
              color: Colors.red.shade50,
              child: Padding(
                padding: const EdgeInsets.all(16.0),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(Icons.error, color: Colors.red.shade700),
                        const SizedBox(width: 8),
                        Text(
                          'Error',
                          style: TextStyle(
                            color: Colors.red.shade700,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Text(_errorMessage!),
                  ],
                ),
              ),
            ),
          if (_hasRun && _selectedTabIndex == 0 && !_isLoading) ...[
            Text(
              _balanceDiscrepancies.isEmpty
                  ? '✓ All Balances OK'
                  : '⚠ ${_balanceDiscrepancies.length} Issues',
              style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    color: _balanceDiscrepancies.isEmpty
                        ? Colors.green.shade700
                        : Colors.orange.shade700,
                    fontWeight: FontWeight.bold,
                  ),
            ),
            const SizedBox(height: 8),
            if (_balanceDiscrepancies.isNotEmpty)
              Expanded(
                child: Card(
                  child: ListView.separated(
                    itemCount: _balanceDiscrepancies.length,
                    separatorBuilder: (context, index) => const Divider(),
                    itemBuilder: (context, index) {
                      final d = _balanceDiscrepancies[index];
                      return ListTile(
                        leading: const CircleAvatar(
                          backgroundColor: Colors.orange,
                          child: Icon(Icons.warning, color: Colors.white),
                        ),
                        title: Text(d.customerName),
                        subtitle: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('Table: ₹${d.customerTableBalance.toStringAsFixed(2)}'),
                            Text('Entries: ₹${d.khataEntriesBalance.toStringAsFixed(2)}'),
                            Text(
                              'Diff: ₹${d.difference.toStringAsFixed(2)}',
                              style: const TextStyle(
                                color: Colors.red,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
                ),
              ),
          ],
        ],
      ),
    );
  }

  Widget _buildFullAuditTab() {
    return Padding(
      padding: const EdgeInsets.all(16.0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16.0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Comprehensive Data Audit',
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    '1. Stock Quantity Validation\n'
                    '2. Bill Payment Status Check\n'
                    '3. Khata Transaction Chain Integrity',
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                child: ElevatedButton.icon(
                  onPressed: _isLoading
                      ? null
                      : () => _runFullAudit(fixIssues: false),
                  icon: const Icon(Icons.search),
                  label: const Text('Audit\nતપાસ'),
                  style: ElevatedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 16),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: ElevatedButton.icon(
                  onPressed: _isLoading
                      ? null
                      : () => _runFullAudit(fixIssues: true),
                  icon: const Icon(Icons.build),
                  label: const Text('Fix All\nબધું સુધારો'),
                  style: ElevatedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 16),
                    backgroundColor: Colors.red.shade700,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 24),
          if (_isLoading && _selectedTabIndex == 1)
            const Center(
              child: Column(
                children: [
                  CircularProgressIndicator(),
                  SizedBox(height: 16),
                  Text('Running full audit...'),
                ],
              ),
            ),
          if (_hasRun && _selectedTabIndex == 1 && _fullAuditReport != null && !_isLoading) ...[
            Text(
              _fullAuditReport!.getSummary(),
              style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    color: _fullAuditReport!.hasIssues
                        ? Colors.orange.shade700
                        : Colors.green.shade700,
                    fontWeight: FontWeight.bold,
                  ),
            ),
            const SizedBox(height: 16),
            if (_fullAuditReport!.hasIssues)
              Expanded(
                child: DefaultTabController(
                  length: 3,
                  child: Column(
                    children: [
                      const TabBar(
                        labelColor: Colors.black,
                        tabs: [
                          Tab(text: 'Stock'),
                          Tab(text: 'Payment'),
                          Tab(text: 'Khata'),
                        ],
                      ),
                      Expanded(
                        child: TabBarView(
                          children: [
                            _buildStockIssuesList(_fullAuditReport!.stockDiscrepancies),
                            _buildPaymentIssuesList(_fullAuditReport!.paymentStatusIssues),
                            _buildKhataIssuesList(_fullAuditReport!.khataChainBreaks),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ],
      ),
    );
  }

  Widget _buildStockIssuesList(List<StockDiscrepancy> issues) {
    if (issues.isEmpty) {
      return const Center(child: Text('✓ No stock issues'));
    }
    return ListView.builder(
      itemCount: issues.length,
      itemBuilder: (context, index) {
        final issue = issues[index];
        return Card(
          margin: const EdgeInsets.symmetric(vertical: 4, horizontal: 8),
          child: ListTile(
            leading: Icon(
              issue.issue == 'negative_stock' ? Icons.error : Icons.warning,
              color: issue.issue == 'negative_stock' ? Colors.red : Colors.orange,
            ),
            title: Text(issue.productName),
            subtitle: Text(
              'Current: ${issue.currentStock}, Expected: ${issue.calculatedStock}\n'
              'Diff: ${issue.difference.toStringAsFixed(2)} (${issue.issue})',
            ),
          ),
        );
      },
    );
  }

  Widget _buildPaymentIssuesList(List<PaymentStatusIssue> issues) {
    if (issues.isEmpty) {
      return const Center(child: Text('✓ No payment issues'));
    }
    return ListView.builder(
      itemCount: issues.length,
      itemBuilder: (context, index) {
        final issue = issues[index];
        return Card(
          margin: const EdgeInsets.symmetric(vertical: 4, horizontal: 8),
          child: ListTile(
            leading: const Icon(Icons.payment, color: Colors.orange),
            title: Text('Bill #${issue.billNumber}${issue.customerName != null ? " - ${issue.customerName}" : ""}'),
            subtitle: Text(
              'Total: ₹${issue.totalAmount.toStringAsFixed(2)}, '
              'Paid: ₹${issue.paidAmount.toStringAsFixed(2)}\n'
              'Status: ${issue.currentStatus} → ${issue.expectedStatus}',
            ),
          ),
        );
      },
    );
  }

  Widget _buildKhataIssuesList(List<KhataChainBreak> issues) {
    if (issues.isEmpty) {
      return const Center(child: Text('✓ No khata chain issues'));
    }
    return ListView.builder(
      itemCount: issues.length,
      itemBuilder: (context, index) {
        final issue = issues[index];
        return Card(
          margin: const EdgeInsets.symmetric(vertical: 4, horizontal: 8),
          child: ListTile(
            leading: const Icon(Icons.broken_image, color: Colors.red),
            title: Text(issue.customerName),
            subtitle: Text(
              'Entry #${issue.entryId} at ${issue.dateTime.toString().substring(0, 16)}\n'
              'Expected: ₹${issue.expectedBalance.toStringAsFixed(2)}, '
              'Actual: ₹${issue.actualBalance.toStringAsFixed(2)} (${issue.issue})',
            ),
          ),
        );
      },
    );
  }
}

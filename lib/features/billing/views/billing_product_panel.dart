import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/constants/app_strings.dart' as strings;
import '../../../core/errors/error_handler.dart';
import '../../../core/errors/error_logger.dart';
import '../../../core/errors/error_types.dart';
import '../../../core/theme/app_colors.dart';
import '../../../shared/models/product_model.dart';
import '../../../shared/widgets/errors/error_dialogue.dart';
import '../billing_providers.dart';
import '../controllers/billing_controller.dart';
import '../models/bill_line_item.dart';
import '../../../data/providers.dart';
import '../../../core/services/notification_service.dart';

import '../../inventory/inventory_providers.dart';
import '../../inventory/category_dialogs.dart';
import '../../../core/utils/product_visual_helper.dart';

enum BillingDropdownType { none, product }

class BillingProductPanel extends ConsumerStatefulWidget {
  final Future<bool> Function({required int itemId, required double newQtyGrams, int? excludeLineIndex}) checkStock;
  final FocusNode productSearchFocusNode;
  final TextEditingController searchController;
  final void Function(Product item, int lineIndex, bool isWeight)? onProductAdded;

  const BillingProductPanel({
    super.key,
    required this.checkStock,
    required this.productSearchFocusNode,
    required this.searchController,
    this.onProductAdded,
  });

  @override
  ConsumerState<BillingProductPanel> createState() => _BillingProductPanelState();
}

class _BillingProductPanelState extends ConsumerState<BillingProductPanel> {
  final _productPanelStackKey = GlobalKey();
  final _productFieldKey = GlobalKey();
  BillingDropdownType _activeDropdown = BillingDropdownType.none;
  int _draftLineCounter = 0;
  int? _selectedCategoryId;

  // Performance: Use ValueNotifier for localized rebuilds of autocomplete dropdown
  final ValueNotifier<int> _highlightedIndexNotifier = ValueNotifier<int>(-1);

  // Performance: Cache for product badge themes to avoid repeated string matching
  final Map<int, ProductVisualTheme> _badgeThemeCache = {};

  int get _highlightedIndex => _highlightedIndexNotifier.value;
  set _highlightedIndex(int value) => _highlightedIndexNotifier.value = value;

  @override
  void initState() {
    super.initState();
    widget.productSearchFocusNode.onKeyEvent = _handleSearchKeyEvent;
  }

  @override
  void didUpdateWidget(covariant BillingProductPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.productSearchFocusNode != widget.productSearchFocusNode) {
      oldWidget.productSearchFocusNode.onKeyEvent = null;
      widget.productSearchFocusNode.onKeyEvent = _handleSearchKeyEvent;
    }
  }

  @override
  void dispose() {
    widget.productSearchFocusNode.onKeyEvent = null;
    _highlightedIndexNotifier.dispose();
    super.dispose();
  }

  int _calculateExactOrBestMatchIndex(List<Product> products, String query) {
    final q = query.trim();
    if (q.isEmpty || products.isEmpty) return -1;
    final lower = q.toLowerCase();

    // 1. Exact barcode match
    for (int i = 0; i < products.length; i++) {
      final barcode = products[i].barcode;
      if (barcode != null && barcode.trim().toLowerCase() == lower) {
        return i;
      }
    }

    // 2. Exact name match (Gujarati or English)
    for (int i = 0; i < products.length; i++) {
      final nameEnglish = products[i].nameEnglish;
      if (products[i].nameGujarati.trim().toLowerCase() == lower ||
          (nameEnglish != null && nameEnglish.trim().toLowerCase() == lower)) {
        return i;
      }
    }

    // 3. Exact price match
    final numeric = double.tryParse(q);
    if (numeric != null) {
      for (int i = 0; i < products.length; i++) {
        if ((products[i].sellPrice - numeric).abs() < 0.001) {
          return i;
        }
      }
    }

    return -1;
  }

  KeyEventResult _handleSearchKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;

    final query = widget.searchController.text.trim();

    if (event.logicalKey == LogicalKeyboardKey.enter ||
        event.logicalKey == LogicalKeyboardKey.numpadEnter) {
      if (query.isNotEmpty) {
        _confirmAndAddSelectedProduct();
        return KeyEventResult.handled;
      }
    }

    final isDropdownVisible = _activeDropdown == BillingDropdownType.product &&
        query.isNotEmpty;
    if (!isDropdownVisible) return KeyEventResult.ignored;

    final state = ref.read(billingItemsProvider);
    final products = (state.valueOrNull ?? const <Product>[]).take(8).toList();
    if (products.isEmpty) return KeyEventResult.ignored;

    if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
      if (_highlightedIndex < 0) {
        _highlightedIndex = 0;
      } else if (_highlightedIndex < products.length - 1) {
        _highlightedIndex++;
      } else {
        _highlightedIndex = 0;
      }
      return KeyEventResult.handled;
    } else if (event.logicalKey == LogicalKeyboardKey.arrowUp) {
      if (_highlightedIndex <= 0) {
        _highlightedIndex = products.length - 1;
      } else {
        _highlightedIndex--;
      }
      return KeyEventResult.handled;
    } else if (event.logicalKey == LogicalKeyboardKey.escape) {
      _closeAllDropdowns();
      return KeyEventResult.handled;
    }

    return KeyEventResult.ignored;
  }

  Future<void> _confirmAndAddSelectedProduct() async {
    final query = widget.searchController.text.trim();
    if (query.isEmpty) return;

    final state = ref.read(billingItemsProvider);
    final products = (state.valueOrNull ?? const <Product>[]).take(8).toList();

    Product? target;
    if (products.isNotEmpty) {
      final bestIdx = _calculateExactOrBestMatchIndex(products, query);
      final idx = (_highlightedIndex >= 0 && _highlightedIndex < products.length)
          ? _highlightedIndex
          : (bestIdx >= 0 ? bestIdx : 0);
      if (idx >= 0 && idx < products.length) {
        target = products[idx];
      }
    }

    if (target == null) {
      final repo = ref.read(itemRepositoryProvider);
      final directBarcode = await repo.getByBarcode(query);
      if (directBarcode != null) {
        target = directBarcode;
      } else {
        final results = await repo.search(query);
        if (results.isNotEmpty) {
          final bestIdx = _calculateExactOrBestMatchIndex(results, query);
          target = bestIdx >= 0 ? results[bestIdx] : results.first;
        }
      }
    }

    if (target != null) {
      if (_isOutOfStock(target)) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('સ્ટોક ઉપલબ્ધ નથી')),
        );
        return;
      }
      _closeAllDropdowns();
      if (!mounted) return;
      _addProductToBill(target);
    }
  }

  void _openDropdown(BillingDropdownType type) {
    if (!mounted) return;
    final query = widget.searchController.text.trim();
    final products = (ref.read(billingItemsProvider).valueOrNull ?? const <Product>[]).take(8).toList();
    final defaultIdx = _calculateExactOrBestMatchIndex(products, query);
    setState(() {
      _activeDropdown = type;
    });
    _highlightedIndex = defaultIdx >= 0 ? defaultIdx : -1;
  }

  void _closeAllDropdowns() {
    if (!mounted) return;
    setState(() {
      _activeDropdown = BillingDropdownType.none;
    });
    _highlightedIndex = -1;
  }

  RelativeRect? _dropdownAnchorRect(GlobalKey anchorKey) {
    final stackContext = _productPanelStackKey.currentContext;
    final anchorContext = anchorKey.currentContext;
    if (stackContext == null || anchorContext == null) return null;

    final stackBox = stackContext.findRenderObject() as RenderBox?;
    final anchorBox = anchorContext.findRenderObject() as RenderBox?;
    if (stackBox == null || anchorBox == null) return null;
    if (!stackBox.attached || !anchorBox.attached) return null;

    final anchorTopLeft = anchorBox.localToGlobal(
      Offset.zero,
      ancestor: stackBox,
    );
    return RelativeRect.fromLTRB(
      anchorTopLeft.dx,
      anchorTopLeft.dy + anchorBox.size.height,
      stackBox.size.width - (anchorTopLeft.dx + anchorBox.size.width),
      0,
    );
  }

  String _nextDraftLineKey(int? itemId) {
    _draftLineCounter++;
    return '${itemId ?? 0}_$_draftLineCounter';
  }

  bool _isOutOfStock(Product item) => item.stockQty <= 0;

  bool _isLowStock(Product item) =>
      item.stockQty > 0 && item.isLowStock;

  // Performance: Get cached theme to avoid repeated string matching
  ProductVisualTheme _getCachedTheme(Product item) {
    final itemId = item.id ?? item.hashCode;
    return _badgeThemeCache.putIfAbsent(itemId, () => getProductVisualTheme(item.nameGujarati));
  }

  Widget _buildStockBadge(Product item) {
    if (_isOutOfStock(item)) {
      return Container(
        margin: const EdgeInsets.only(left: 8),
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
        decoration: BoxDecoration(
          color: Colors.red.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: Colors.red.withValues(alpha: 0.4)),
        ),
        child: const Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.block, size: 14, color: Colors.red),
            SizedBox(width: 4),
            Text(
              'સ્ટોક નથી',
              style: TextStyle(
                fontSize: 11,
                color: Colors.red,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
      );
    }

    if (_isLowStock(item)) {
      return Container(
        margin: const EdgeInsets.only(left: 8),
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
        decoration: BoxDecoration(
          color: Colors.amber.withValues(alpha: 0.16),
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: Colors.amber.withValues(alpha: 0.5)),
        ),
        child: const Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.warning_amber_rounded, size: 14, color: Colors.amber),
            SizedBox(width: 4),
            Text(
              'ઓછો સ્ટોક',
              style: TextStyle(
                fontSize: 11,
                color: Color(0xFF8A5A00),
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
      );
    }

    return const SizedBox.shrink();
  }

  // Performance: Build badge using cached theme - avoids repeated string matching
  Widget _buildCachedProductBadge(Product item, ProductVisualTheme theme, {double size = 44}) {
    final isOutOfStock = item.stockQty <= 0;
    final isLowStock = !isOutOfStock && item.isLowStock;

    final indicatorColor = isOutOfStock
        ? const Color(0xFFDC2626)
        : (isLowStock ? const Color(0xFFD97706) : const Color(0xFF16A34A));

    return SizedBox(
      width: size,
      height: size,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          // Main realistic badge container
          Container(
            width: size,
            height: size,
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                  theme.gradientStart,
                  theme.gradientEnd,
                ],
              ),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: theme.borderColor.withValues(alpha: 0.45),
                width: 1.4,
              ),
              boxShadow: [
                BoxShadow(
                  color: theme.shadowColor.withValues(alpha: 0.14),
                  blurRadius: 4,
                  offset: const Offset(0, 2),
                ),
                const BoxShadow(
                  color: Colors.white,
                  blurRadius: 1,
                  offset: Offset(-0.5, -0.5),
                ),
              ],
            ),
            child: Center(
              child: Icon(
                theme.icon,
                size: size * 0.52,
                color: theme.iconColor,
              ),
            ),
          ),

          // Live stock status indicator dot on the badge
          Positioned(
            right: -2,
            bottom: -2,
            child: Container(
              width: 11,
              height: 11,
              decoration: BoxDecoration(
                color: indicatorColor,
                shape: BoxShape.circle,
                border: Border.all(
                  color: Colors.white,
                  width: 1.8,
                ),
                boxShadow: [
                  BoxShadow(
                    color: indicatorColor.withValues(alpha: 0.4),
                    blurRadius: 3,
                    offset: const Offset(0, 1),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildProductNameLine(Product item) {
    final hasBadge = _isOutOfStock(item) || _isLowStock(item);
    return Row(
      children: [
        Expanded(
          child: Text(
            item.nameGujarati,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontWeight: FontWeight.w700),
          ),
        ),
        if (hasBadge) _buildStockBadge(item),
      ],
    );
  }

  void _addProductToBill(Product item) async {
    try {
      if (item.stockQty <= 0) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('સ્ટોક ઉપલબ્ધ નથી'),
            duration: Duration(seconds: 1),
          ),
        );
        return;
      }

      if (item.isLowStock && item.id != null) {
        final notified = await NotificationService.instance.showLowStockAlert(
          productId: item.id,
          productName: item.nameGujarati,
          qty: item.stockQty,
        );
        if (notified && mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                '${item.nameGujarati} નો સ્ટોક ઓછો છે (${item.stockQty.toStringAsFixed(2)})',
              ),
              duration: const Duration(seconds: 2),
            ),
          );
        }
      }

      if (!mounted) return;

      final isWeight = item.isWeightProduct;
      final double defaultQty = isWeight ? 1000.0 : 1.0;
      final double defaultAmount = item.sellPrice;

      final currentLines = ref.read(billingControllerProvider).billLines;
      final existingIndex =
          currentLines.indexWhere((l) => l.item.id == item.id);

      int targetIndex;
      if (existingIndex >= 0 && !isWeight) {
        final existingLine = currentLines[existingIndex];
        final newQty = existingLine.qtyGrams + 1.0;
        final newAmount = newQty * item.sellPrice;
        ref.read(billingControllerProvider.notifier).updateLine(
              existingIndex,
              existingLine.copyWith(qtyGrams: newQty, amount: newAmount),
            );
        targetIndex = existingIndex;
      } else {
        ref.read(billingControllerProvider.notifier).addLine(
              BillLineItem(
                draftKey: _nextDraftLineKey(item.id),
                item: item,
                qtyGrams: defaultQty,
                amount: defaultAmount,
              ),
            );
        targetIndex = currentLines.length;
      }

      widget.searchController.clear();
      ref.read(billingSearchProvider.notifier).state = '';

      if (mounted) {
        widget.onProductAdded?.call(item, targetIndex, isWeight);
      }
    } catch (error, stack) {
      await ErrorLogger.log(
        AppError(
          code: 'BILLING_ADD_002',
          category: ErrorCategory.validation,
          technicalMessage: error.toString(),
          userMessage: 'આઇટમ ઉમેરવામાં ભૂલ આવી. ફરી પ્રયાસ કરો.',
          isCritical: false,
          timestamp: DateTime.now(),
          stackTrace: stack,
        ),
        currentScreen: 'BillingProductPanel._addProductToBill',
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('આઇટમ ઉમેરવામાં ભૂલ આવી')));
      }
    }
  }

  Widget _buildActiveDropdown(List<Product> products) {
    final isProduct = _activeDropdown == BillingDropdownType.product;
    if (!isProduct) {
      return const SizedBox.shrink();
    }

    final anchorRect = _dropdownAnchorRect(_productFieldKey);
    if (anchorRect == null) return const SizedBox.shrink();

    final query = widget.searchController.text.trim();
    if (query.isEmpty) return const SizedBox.shrink();

    final productRows = products.take(8).toList();
    if (productRows.isEmpty) {
      return const SizedBox.shrink();
    }

    // defaultMatchIndex is computed inside ValueListenableBuilder
    // to ensure we always use the latest highlightedIndex value

    return Positioned(
      left: anchorRect.left,
      right: anchorRect.right,
      top: anchorRect.top,
      child: Material(
        elevation: 10,
        borderRadius: BorderRadius.circular(14),
        color: Colors.white,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 320),
          child: ValueListenableBuilder<int>(
            valueListenable: _highlightedIndexNotifier,
            builder: (context, highlightedIndex, _) {
              final children = productRows.asMap().entries.map((entry) {
                final index = entry.key;
                final item = entry.value;
                final outOfStock = _isOutOfStock(item);
                final isHighlighted = index == highlightedIndex;

                return Container(
                  decoration: BoxDecoration(
                    color: isHighlighted
                        ? AppColors.primarySurface
                        : (outOfStock ? Colors.grey.shade50 : Colors.white),
                    border: isHighlighted
                        ? Border(
                            left: BorderSide(
                              color: Theme.of(context).primaryColor,
                              width: 4,
                            ),
                          )
                        : null,
                  ),
                  child: Opacity(
                    opacity: outOfStock ? 0.5 : 1,
                    child: InkWell(
                      onTap: outOfStock
                          ? null
                          : () {
                              if (!mounted) return;
                              _closeAllDropdowns();
                              WidgetsBinding.instance.addPostFrameCallback((_) {
                                if (!mounted) return;
                                _addProductToBill(item);
                              });
                            },
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                        child: Row(
                          children: [
                            if (isHighlighted)
                              Padding(
                                padding: const EdgeInsets.only(right: 6),
                                child: Icon(
                                  Icons.arrow_right,
                                  size: 20,
                                  color: Theme.of(context).primaryColor,
                                ),
                              ),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  _buildProductNameLine(item),
                                  const SizedBox(height: 4),
                                  Text(
                                    '₹${item.sellPrice.toStringAsFixed(2)} | સ્ટોક: ${item.stockQty.toStringAsFixed(2)} ${item.unitType}',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(color: Colors.grey.shade700, fontSize: 12),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                );
              }).toList();

              return ListView(
                shrinkWrap: true,
                padding: EdgeInsets.zero,
                children: children,
              );
            },
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(billingItemsProvider);
    final categoriesAsync = ref.watch(categoryListProvider);
    final productsForDropdown = state.valueOrNull ?? const <Product>[];
    
    return Stack(
      key: _productPanelStackKey,
      clipBehavior: Clip.none,
      children: [
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.all(8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Container(
                    key: _productFieldKey,
                    child: TextField(
                      controller: widget.searchController,
                      focusNode: widget.productSearchFocusNode,
                      decoration: const InputDecoration(
                        prefixIcon: Icon(Icons.search),
                        hintText: strings.AppStrings.searchHintProducts,
                        border: OutlineInputBorder(),
                        contentPadding: EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                      ),
                      onTap: () {
                        if (widget.searchController.text.trim().isNotEmpty) {
                          _openDropdown(BillingDropdownType.product);
                        }
                      },
                      onChanged: (value) {
                        ref.read(billingSearchProvider.notifier).state = value;
                        if (value.trim().isEmpty) {
                          _closeAllDropdowns();
                        } else {
                          _openDropdown(BillingDropdownType.product);
                        }
                      },
                      onSubmitted: (_) {
                        _confirmAndAddSelectedProduct();
                      },
                    ),
                  ),
                  const SizedBox(height: 8),
                  // Category filter chips in billing module + Add Category action
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        FilterChip(
                          label: const Text('બધા'),
                          selected: _selectedCategoryId == null,
                          onSelected: (_) => setState(() => _selectedCategoryId = null),
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(horizontal: 4),
                        ),
                        const SizedBox(width: 6),
                        ...categoriesAsync.maybeWhen(
                          data: (categories) => categories.map((cat) {
                            return Padding(
                              padding: const EdgeInsets.only(right: 6),
                              child: FilterChip(
                                label: Text(cat.nameGu),
                                selected: _selectedCategoryId == cat.id,
                                onSelected: (sel) {
                                  setState(() {
                                    _selectedCategoryId = sel ? cat.id : null;
                                  });
                                },
                                visualDensity: VisualDensity.compact,
                                padding: const EdgeInsets.symmetric(horizontal: 4),
                              ),
                            );
                          }),
                          orElse: () => [],
                        ),
                        ActionChip(
                          avatar: const Icon(Icons.add, size: 16),
                          label: const Text('કેટેગરી ઉમેરો'),
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(horizontal: 4),
                          onPressed: () async {
                            final newCat = await showCategoryDialog(context, ref);
                            if (newCat?.id != null && mounted) {
                              setState(() {
                                _selectedCategoryId = newCat!.id;
                              });
                            }
                          },
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              child: state.when(
                data: (items) {
                  final displayItems = _selectedCategoryId == null
                      ? items
                      : items.where((p) => p.categoryId == _selectedCategoryId).toList();

                  if (displayItems.isEmpty) {
                    return Center(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          const Icon(
                            Icons.shopping_bag_outlined,
                            size: 48,
                            color: Colors.grey,
                          ),
                          const SizedBox(height: 16),
                          Text(
                            _selectedCategoryId != null
                                ? 'આ કેટેગરીમાં કોઈ ઉત્પાદન નથી'
                                : 'કોઈ ઉત્પાદન મળ્યું નહીં',
                            style: const TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          const SizedBox(height: 8),
                          Text(
                            widget.searchController.text.isEmpty
                                ? 'ઉત્પાદન ઉમેરવા માટે ઇન્વેન્ટરીમાં જાઓ'
                                : '"${widget.searchController.text}" માટે કોઈ ઉત્પાદન નથી',
                            style: const TextStyle(color: Colors.grey),
                            textAlign: TextAlign.center,
                          ),
                          const SizedBox(height: 16),
                          ElevatedButton.icon(
                            icon: const Icon(Icons.refresh),
                            label: const Text('પુનરાવર્તમાન કરો'),
                            onPressed: () {
                              ref.read(billingSearchProvider.notifier).state = '';
                              widget.searchController.clear();
                              setState(() => _selectedCategoryId = null);
                              ref.invalidate(billingItemsProvider);
                            },
                          ),
                        ],
                      ),
                    );
                  }


                  return ListView.builder(
                    itemCount: displayItems.length,
                    itemBuilder: (ctx, i) {
                      final item = displayItems[i];
                      // Performance: Use cached theme to avoid repeated string matching in getProductVisualTheme
                      final cachedTheme = _getCachedTheme(item);
                      return Opacity(
                        opacity: _isOutOfStock(item) ? 0.5 : 1,
                        child: ListTile(
                          leading: _buildCachedProductBadge(item, cachedTheme, size: 40),
                          title: _buildProductNameLine(item),
                          subtitle: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text('₹${item.sellPrice.toStringAsFixed(2)}'),
                              Text(
                                'સ્ટોક: ${item.stockQty.toStringAsFixed(2)} ${item.unitType}',
                                style: TextStyle(
                                  color: item.isLowStock
                                      ? Colors.red
                                      : Colors.grey,
                                  fontWeight: item.isLowStock
                                      ? FontWeight.w600
                                      : FontWeight.normal,
                                ),
                              ),
                            ],
                          ),
                          onTap: _isOutOfStock(item)
                              ? null
                              : () => _addProductToBill(item),
                        ),
                      );
                    },
                  );
                },
                loading: () => const Center(child: CircularProgressIndicator()),
                error: (e, st) {
                  final appError = e is AppError
                      ? e
                      : ErrorHandler.handle(
                          e,
                          st,
                          context: 'BillingProductPanel',
                        );
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    ErrorDialogue.showSnackbar(
                      context,
                      message: appError.userMessage,
                      code: appError.code,
                      type: ErrorDialogueType.error,
                    );
                  });
                  return Center(
                    child: Text(
                      appError.userMessage,
                      style: const TextStyle(fontSize: 14),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
        _buildActiveDropdown(productsForDropdown),
      ],
    );
  }
}

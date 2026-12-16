import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../providers/cart_provider.dart';
import '../../screens/sub_category_explorer_screen.dart';
import '../product_card.dart';

class HomeProductSections extends StatelessWidget {
  final List<QueryDocumentSnapshot> allDocs;
  final VoidCallback onCartUpdated;

  const HomeProductSections({
    super.key,
    required this.allDocs,
    required this.onCartUpdated,
  });

  static int _parseOrder(Map<String, dynamic> m) {
    final raw = m['displayOrder'] ?? m['order'];
    if (raw is num) {
      final v = raw.toInt();
      return v > 0 ? v : 999999;
    }
    final v = int.tryParse(raw?.toString() ?? '') ?? 0;
    return v > 0 ? v : 999999;
  }

  static bool _isTrendingCategory(String categoryName) {
    final hour = DateTime.now().hour;
    final lower = categoryName.toLowerCase();
    if (hour >= 6 && hour < 11) {
      return lower.contains('break') || lower.contains('tiffin') || lower.contains('milk') || lower.contains('dairy');
    } else if (hour >= 11 && hour < 16) {
      return lower.contains('meal') || lower.contains('food') || lower.contains('biryani') || lower.contains('curr');
    } else if (hour >= 16 && hour < 23) {
      return lower.contains('drink') || lower.contains('snack') || lower.contains('biryani') || lower.contains('fast');
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    if (allDocs.isEmpty) return const SizedBox.shrink();

    // Group approved products strictly by their category
    final Map<String, List<QueryDocumentSnapshot>> grouped = {};
    final Map<String, String> displayLabels = {};

    for (final doc in allDocs) {
      final data = doc.data() as Map<String, dynamic>;
      final rawCat = (data['category'] ?? data['categoryName'] ?? 'Essentials').toString().trim();
      final catName = rawCat.isEmpty ? 'Essentials' : rawCat;
      final key = catName.toLowerCase();
      grouped.putIfAbsent(key, () => []);
      grouped[key]!.add(doc);
      displayLabels.putIfAbsent(key, () => catName);
    }

    // Sort products inside each category: in-stock first, then Admin displayOrder silently
    for (final list in grouped.values) {
      list.sort((a, b) {
        final dA = a.data() as Map<String, dynamic>;
        final dB = b.data() as Map<String, dynamic>;
        final bool inStockA = ((dA['stock'] ?? 1) as num).toInt() > 0;
        final bool inStockB = ((dB['stock'] ?? 1) as num).toInt() > 0;
        if (inStockA != inStockB) return inStockA ? -1 : 1;
        return _parseOrder(dA).compareTo(_parseOrder(dB));
      });
    }

    return StreamBuilder<QuerySnapshot>(
      stream: FirebaseFirestore.instance.collection('categories').snapshots(),
      builder: (context, catSnap) {
        final Map<String, int> categoryRank = {};
        if (catSnap.hasData) {
          for (final cd in catSnap.data!.docs) {
            final cData = cd.data() as Map<String, dynamic>;
            final cName = (cData['name'] ?? cData['title'] ?? '').toString().trim();
            if (cName.isEmpty) continue;
            final rank = _parseOrder(cData);
            categoryRank[cName.toLowerCase()] = rank;
          }
        }

        // Sort category sections by Admin `categories.order` ascending
        final sortedKeys = grouped.keys.toList()
          ..sort((a, b) {
            final rA = categoryRank[a] ?? 999999;
            final rB = categoryRank[b] ?? 999999;
            if (rA != rB) return rA.compareTo(rB);
            return (displayLabels[a] ?? a).compareTo(displayLabels[b] ?? b);
          });

        return Container(
          color: const Color(0xFFF4F6F9),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: sortedKeys.map((key) {
            final allCatDocs = grouped[key]!;
            final title = displayLabels[key] ?? key;
            final visibleDocs = allCatDocs.take(6).toList();
            if (visibleDocs.isEmpty) return const SizedBox.shrink();

            return _VerticalProductSection(
              title: title,
              totalCount: allCatDocs.length,
              isTrending: _isTrendingCategory(title),
              docs: visibleDocs,
              onCartUpdated: onCartUpdated,
              onSeeAll: () {
                Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => SubCategoryExplorerScreen(
                      mainCategoryName: title,
                      subCategoryName: 'All',
                    ),
                  ),
                );
              },
            );
            }).toList(),
          ),
        );
      },
    );
  }
}

class _VerticalProductSection extends StatelessWidget {
  final String title;
  final int totalCount;
  final bool isTrending;
  final List<QueryDocumentSnapshot> docs;
  final VoidCallback onCartUpdated;
  final VoidCallback onSeeAll;

  const _VerticalProductSection({
    required this.title,
    required this.totalCount,
    required this.isTrending,
    required this.docs,
    required this.onCartUpdated,
    required this.onSeeAll,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(top: 10),
      padding: const EdgeInsets.only(top: 14, bottom: 14),
      decoration: const BoxDecoration(
        color: Colors.white,
        border: Border(
          top: BorderSide(color: Color(0xFFF1F5F9), width: 1),
          bottom: BorderSide(color: Color(0xFFF1F5F9), width: 1),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14),
            child: Row(
              children: [
                Expanded(
                  child: Row(
                    children: [
                      Flexible(
                        child: Text(
                          title,
                          style: const TextStyle(
                            fontSize: 15.5,
                            fontWeight: FontWeight.w700,
                            color: Color(0xFF1E293B),
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      if (isTrending) ...[
                        const SizedBox(width: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                          decoration: BoxDecoration(
                            color: const Color(0xFFECFDF5),
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(color: const Color(0xFFA7F3D0)),
                          ),
                          child: const Text(
                            'Trending Now',
                            style: TextStyle(
                              fontSize: 9.5,
                              fontWeight: FontWeight.w800,
                              color: Color(0xFF047857),
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                InkWell(
                  borderRadius: BorderRadius.circular(8),
                  onTap: onSeeAll,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          totalCount > docs.length ? 'See All ($totalCount)' : 'See All',
                          style: const TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w800,
                            color: Color(0xFF00875A),
                          ),
                        ),
                        const SizedBox(width: 2),
                        const Icon(Icons.arrow_forward_ios_rounded, size: 11, color: Color(0xFF00875A)),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),

          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10),
            child: GridView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              itemCount: docs.length,
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 2,
                childAspectRatio: 0.72,
                crossAxisSpacing: 10,
                mainAxisSpacing: 10,
              ),
              itemBuilder: (context, index) {
                final doc = docs[index];
                final data = doc.data() as Map<String, dynamic>;
                final String productId = doc.id;
                final String name =
                    (data['name'] ?? data['title'] ?? 'Product').toString();
                final double price = ((data['price'] ?? 0) as num).toDouble();
                final double marketPrice =
                    ((data['marketPrice'] ?? price) as num).toDouble();
                final String unit =
                    (data['unit'] ?? data['weight'] ?? '1 unit').toString();
                final String imageUrl = (data['imageBase64'] ??
                        data['imageUrl'] ??
                        data['image'] ??
                        '')
                    .toString();
                final int stock = ((data['stock'] ?? 1) as num).toInt();
                final String merchantId =
                    (data['merchantId'] ?? '').toString();
                final String category =
                    (data['category'] ?? 'Grocery / Supermarket').toString();
                final String description =
                    (data['description'] ?? '').toString();
                final bool isCombo = data['isCombo'] == true || data['isComboOffer'] == true || category.toLowerCase().contains('combo');
                final String comboItems = (data['comboItems'] ?? '').toString();
                final List<String> comboImages = (data['images'] is List)
                    ? (data['images'] as List).map((e) => e.toString()).toList()
                    : const [];
                final List<Map<String, dynamic>> comboProductsList = (data['comboProductsList'] is List)
                    ? (data['comboProductsList'] as List).whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList()
                    : const [];

                return Selector<CartProvider, int>(
                  selector: (context, cart) =>
                      cart.items[productId]?.quantity ?? 0,
                  builder: (context, qty, child) {
                    return ProductCard(
                      key: ValueKey('vsec_${title}_$productId'),
                      id: productId,
                      name: name,
                      price: price,
                      marketPrice: marketPrice,
                      unit: unit,
                      imageUrl: imageUrl,
                      stock: stock,
                      merchantId: merchantId,
                      category: category,
                      description: description,
                      isCombo: isCombo,
                      comboItems: comboItems,
                      comboImages: comboImages,
                      comboProductsList: comboProductsList,
                      quantityInCart: qty,
                      onAdd: () {
                        context.read<CartProvider>().addItem(
                              id: productId,
                              name: name,
                              price: price,
                              unit: unit,
                              imageUrl: imageUrl,
                            );
                        onCartUpdated();
                      },
                      onRemove: () {
                        context
                            .read<CartProvider>()
                            .removeSingleItem(productId);
                        onCartUpdated();
                      },
                    );
                  },
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class HomeProductSkeletonGrid extends StatelessWidget {
  const HomeProductSkeletonGrid({super.key});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      child: GridView.builder(
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        itemCount: 6,
        gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: 2,
          childAspectRatio: 0.72,
          crossAxisSpacing: 10,
          mainAxisSpacing: 10,
        ),
        itemBuilder: (_, _) => Container(
          decoration: BoxDecoration(
            color: const Color(0xFFF1F5F9),
            borderRadius: BorderRadius.circular(12),
          ),
        ),
      ),
    );
  }
}

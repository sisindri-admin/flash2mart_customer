import 'dart:convert';
import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:geocoding/geocoding.dart';
import 'package:geolocator/geolocator.dart';
import 'package:provider/provider.dart';

import '../providers/cart_provider.dart';
import '../services/smart_recommendation_engine.dart';
import '../services/app_preload_cache.dart';
import '../services/app_update_service.dart';
import '../widgets/ai_assistant_sheet.dart';
import '../widgets/bottom_order_bar.dart';
import '../widgets/custom_bottom_navbar.dart';
import '../widgets/home/active_order_floating_banner.dart';
import '../widgets/home/festival_offer_banner.dart';
import '../widgets/home/home_product_sections.dart';
import '../widgets/home/home_trust_and_promo_widgets.dart';
import '../widgets/offer_slider_banner.dart';
import '../widgets/product_card.dart';
import 'checkout_screen.dart';
import 'sub_category_explorer_screen.dart';
import 'help_screen.dart';
import 'location_map_picker_screen.dart';
import 'my_orders_screen.dart';
import 'profile_screen.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  int _currentIndex = 0;

  final ScrollController _homeScrollController = ScrollController();
  final TextEditingController _searchController = TextEditingController();
  final TextEditingController _addressEditController = TextEditingController();

  // Search Tab Controller
  final TextEditingController _dedicatedSearchController =
      TextEditingController();
  String _dedicatedSearchQuery = '';

  // Today Offers Tab Category Filter
  String _selectedOfferCategory = 'All';

  // Cached single Firestore stream + cached docs so products NEVER blink on rebuild!
  late final Stream<QuerySnapshot> _productsStream;
  List<QueryDocumentSnapshot> _cachedProductDocs = AppPreloadCache.products;

  static List<QueryDocumentSnapshot> filterApprovedProducts(List<QueryDocumentSnapshot> docs) {
    final filtered = docs.where((doc) {
      final data = doc.data() as Map<String, dynamic>;
      final bool isApp = data['isApproved'] == true;
      final String s = (data['status'] ?? data['approvalStatus'] ?? '').toString().toLowerCase();
      if (!isApp || s == 'pending' || s == 'pending_approval' || s == 'rejected' || s == 'paused') {
        return false;
      }
      return true;
    }).toList();
    // Silent Admin Display Order sort (zero badges on customer cards)
    filtered.sort((a, b) {
      final dA = a.data() as Map<String, dynamic>;
      final dB = b.data() as Map<String, dynamic>;
      int parseOrder(Map<String, dynamic> m) {
        final raw = m['displayOrder'] ?? m['order'];
        if (raw is num) {
          final v = raw.toInt();
          return v > 0 ? v : 999999;
        }
        final v = int.tryParse(raw?.toString() ?? '') ?? 0;
        return v > 0 ? v : 999999;
      }
      return parseOrder(dA).compareTo(parseOrder(dB));
    });
    return filtered;
  }


  String _searchQuery = '';
  String _selectedCategory = 'All';
  String _activeQuickFilter = 'all';
  int _endlessBatchCount = 2;

  String _currentAddress = AppPreloadCache.address ?? 'Fetch Live Location...';
  double? _currentLat = AppPreloadCache.lat;
  double? _currentLng = AppPreloadCache.lng;
  bool _isLoadingLocation = false;
  bool _homeContentReady = false;
  final ValueNotifier<bool> _showBottomNavNotifier = ValueNotifier<bool>(true);
  final ValueNotifier<bool> _showHoverSearchNotifier = ValueNotifier<bool>(false);
  bool _isInlineSearchOpen = false;
  double _lastScrollOffset = 0.0;
  int _lastScrollTimeMs = 0;

  bool _handleAnyScroll(ScrollNotification notification) {
    if (_isInlineSearchOpen || notification.metrics.axis != Axis.vertical) {
      return false;
    }
    final double pixels = notification.metrics.pixels;
    final int nowMs = DateTime.now().millisecondsSinceEpoch;
    final int dtMs = nowMs - _lastScrollTimeMs;
    final double delta = pixels - _lastScrollOffset;

    if (pixels <= 24) {
      if (!_showBottomNavNotifier.value) _showBottomNavNotifier.value = true;
      if (_showHoverSearchNotifier.value) _showHoverSearchNotifier.value = false;
      _lastScrollOffset = pixels;
      _lastScrollTimeMs = nowMs;
      return false;
    }

    if (dtMs >= 50) {
      final double velocity = (delta.abs() / dtMs) * 1000.0;
      if (delta > 10 && _showBottomNavNotifier.value) {
        _showBottomNavNotifier.value = false;
      } else if (delta < -10 && !_showBottomNavNotifier.value) {
        _showBottomNavNotifier.value = true;
      }

      if ((velocity > 900 || pixels > 260) && !_showHoverSearchNotifier.value) {
        _showHoverSearchNotifier.value = true;
      } else if (pixels < 120 && _showHoverSearchNotifier.value) {
        _showHoverSearchNotifier.value = false;
      }

      _lastScrollOffset = pixels;
      _lastScrollTimeMs = nowMs;
    }
    return false;
  }

  @override
  void initState() {
    super.initState();
    _productsStream = FirebaseFirestore.instance
        .collection('products')
        .where('isApproved', isEqualTo: true)
        .snapshots();
    // Phase 1 (0–520ms): Keep frame 1 feather-light so Splash Hero flies at 60fps.
    // Phase 2 (520ms): Address settles -> reveal products with fade + gentle slide.
    Future.delayed(const Duration(milliseconds: 520), () {
      if (mounted) {
        setState(() => _homeContentReady = true);
      }
    });
    final bool hasPreloadedAddr =
        AppPreloadCache.address != null &&
        AppPreloadCache.address!.trim().isNotEmpty &&
        AppPreloadCache.address != 'Fetch Live Location...';
    if (!hasPreloadedAddr) {
      Future.delayed(const Duration(milliseconds: 550), () {
        if (mounted) _fetchLiveLocation();
      });
    } else {
      Future.delayed(const Duration(milliseconds: 850), () {
        if (mounted) _fetchLiveLocation();
      });
    }
    Future.delayed(const Duration(milliseconds: 900), () {
      if (mounted) AppUpdateService.checkForUpdate(context);
    });
    _homeScrollController.addListener(_onHomeScroll);
  }

  void _onHomeScroll() {
    if (!_homeScrollController.hasClients) return;
    final maxScroll = _homeScrollController.position.maxScrollExtent;
    final currentScroll = _homeScrollController.position.pixels;
    if (maxScroll - currentScroll <= 420 && _endlessBatchCount < 14) {
      setState(() {
        _endlessBatchCount += 2;
      });
    }
  }

  @override
  void dispose() {
    _homeScrollController.removeListener(_onHomeScroll);
    _homeScrollController.dispose();
    _searchController.dispose();
    _dedicatedSearchController.dispose();
    _addressEditController.dispose();
    _showBottomNavNotifier.dispose();
    _showHoverSearchNotifier.dispose();
    super.dispose();
  }

  List<String> _extractOfferImageUrls() {
    final List<String> list = [];
    for (final doc in _cachedProductDocs) {
      final data = doc.data() as Map<String, dynamic>;
      final String img =
          (data['imageUrl'] ?? data['imageBase64'] ?? data['image'] ?? '')
              .toString()
              .trim();
      if (img.isNotEmpty) {
        list.add(img);
        if (list.length >= 8) break;
      }
    }
    return list;
  }

  Future<void> _saveUserLiveCoordinatesToFirestore(
    double lat,
    double lng,
    String address,
  ) async {
    final User? user = FirebaseAuth.instance.currentUser;
    if (user == null) return;
    try {
      await FirebaseFirestore.instance
          .collection('customers')
          .doc(user.uid)
          .set({
        'address': address,
        'customerLocation': GeoPoint(lat, lng),
        'latitude': lat,
        'longitude': lng,
        'customerLat': lat,
        'customerLng': lng,
        'updatedAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));
    } catch (_) {}
  }

  Future<void> _fetchLiveLocation() async {
    final bool hasPreloadedAddress =
        AppPreloadCache.address != null &&
        AppPreloadCache.address!.trim().isNotEmpty &&
        AppPreloadCache.address != 'Fetch Live Location...';
    if (mounted && !hasPreloadedAddress) {
      setState(() => _isLoadingLocation = true);
    }
    try {
      bool serviceEnabled = await Geolocator.isLocationServiceEnabled();
      if (!serviceEnabled) {
        if (mounted) {
          setState(() {
            _currentAddress = 'GPS Off - Select Manually';
            _currentLat ??= 14.4426;
            _currentLng ??= 79.9865;
            _isLoadingLocation = false;
          });
        }
        return;
      }

      LocationPermission permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
        if (permission == LocationPermission.denied) {
          if (mounted) {
            setState(() {
              _currentAddress = 'Permission Denied';
              _currentLat ??= 14.4426;
              _currentLng ??= 79.9865;
              _isLoadingLocation = false;
            });
          }
          return;
        }
      }

      if (permission == LocationPermission.deniedForever) {
        if (mounted) {
          setState(() {
            _currentAddress = 'Enable Location in Settings';
            _currentLat ??= 14.4426;
            _currentLng ??= 79.9865;
            _isLoadingLocation = false;
          });
        }
        return;
      }

      Position position = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
        ),
      );

      _currentLat = position.latitude;
      _currentLng = position.longitude;

      final String? fullAddress =
          await AppPreloadCache.reverseGeocodeFullAddress(
        position.latitude,
        position.longitude,
      );

      if (mounted) {
        final String resolvedAddr =
            (fullAddress != null && fullAddress.trim().isNotEmpty)
                ? fullAddress.trim()
                : 'Location Detected';
        AppPreloadCache.address = resolvedAddr;
        AppPreloadCache.lat = position.latitude;
        AppPreloadCache.lng = position.longitude;
        setState(() {
          _currentAddress = resolvedAddr;
          _addressEditController.text = _currentAddress;
          _isLoadingLocation = false;
        });

        _saveUserLiveCoordinatesToFirestore(
          position.latitude,
          position.longitude,
          _currentAddress,
        );
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _currentAddress = 'Vedayapalem, Main Road, Nellore - 524004';
          _currentLat ??= 14.4426;
          _currentLng ??= 79.9865;
          _addressEditController.text = _currentAddress;
          _isLoadingLocation = false;
        });
      }
    }
  }

  void _showLocationBottomSheet() {
    _addressEditController.text = _currentAddress;

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (context) {
        return Padding(
          padding: EdgeInsets.only(
            left: 16,
            right: 16,
            top: 20,
            bottom: MediaQuery.of(context).viewInsets.bottom + 20,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text(
                    'Select Delivery Location',
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close),
                    onPressed: () => Navigator.pop(context),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              InkWell(
                onTap: () {
                  Navigator.pop(context);
                  _fetchLiveLocation();
                },
                borderRadius: BorderRadius.circular(12),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    vertical: 12,
                    horizontal: 12,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0x1400875A),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: const Row(
                    children: [
                      Icon(Icons.my_location, color: Color(0xFF00875A)),
                      SizedBox(width: 12),
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Use Current GPS Location',
                            style: TextStyle(
                              fontWeight: FontWeight.bold,
                              color: Color(0xFF00875A),
                            ),
                          ),
                          Text(
                            'Saves exact GPS Lat-Long for Delivery Partner',
                            style: TextStyle(fontSize: 11, color: Colors.grey),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 10),
              InkWell(
                onTap: () async {
                  final nav = Navigator.of(context);
                  nav.pop();
                  final result = await nav.push<LocationMapPickerResult>(
                    MaterialPageRoute(
                      builder: (_) => LocationMapPickerScreen(
                        initialLat: _currentLat ?? AppPreloadCache.lat ?? 14.4426,
                        initialLng: _currentLng ?? AppPreloadCache.lng ?? 79.9865,
                        initialAddress: _currentAddress,
                      ),
                    ),
                  );
                  if (result != null && mounted) {
                    AppPreloadCache.address = result.address;
                    AppPreloadCache.lat = result.latitude;
                    AppPreloadCache.lng = result.longitude;
                    setState(() {
                      _currentAddress = result.address;
                      _currentLat = result.latitude;
                      _currentLng = result.longitude;
                      _addressEditController.text = result.address;
                    });
                    _saveUserLiveCoordinatesToFirestore(
                      result.latitude,
                      result.longitude,
                      result.address,
                    );
                  }
                },
                borderRadius: BorderRadius.circular(12),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    vertical: 12,
                    horizontal: 12,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0xFFF0FDF4),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: const Color(0xFFBBF7D0)),
                  ),
                  child: const Row(
                    children: [
                      Icon(Icons.map_rounded, color: Color(0xFF00875A)),
                      SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Pin Exact Location on Map',
                              style: TextStyle(
                                fontWeight: FontWeight.bold,
                                color: Color(0xFF00875A),
                              ),
                            ),
                            Text(
                              'Drag pin to your doorstep like Swiggy (Free Map)',
                              style: TextStyle(fontSize: 11, color: Colors.grey),
                            ),
                          ],
                        ),
                      ),
                      Icon(
                        Icons.arrow_forward_ios_rounded,
                        size: 14,
                        color: Color(0xFF00875A),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 16),
              const Text(
                'Edit / Customize Complete Address:',
                style: TextStyle(
                  fontWeight: FontWeight.w600,
                  fontSize: 13,
                  color: Colors.grey,
                ),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _addressEditController,
                maxLines: 2,
                decoration: InputDecoration(
                  hintText: 'Enter Door No, Street Name, Area...',
                  prefixIcon: const Icon(
                    Icons.edit_location_alt_outlined,
                    color: Color(0xFF00875A),
                  ),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: const BorderSide(
                      color: Color(0xFF00875A),
                      width: 2,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  ActionChip(
                    avatar:
                        const Icon(Icons.home, size: 16, color: Colors.blue),
                    label: const Text('Home'),
                    onPressed: () {
                      _addressEditController.text =
                          'D.No: 12-3-45, Home Street, Vedayapalem, Nellore';
                    },
                  ),
                  const SizedBox(width: 8),
                  ActionChip(
                    avatar: const Icon(
                      Icons.work,
                      size: 16,
                      color: Colors.orange,
                    ),
                    label: const Text('Work'),
                    onPressed: () {
                      _addressEditController.text =
                          'Plot 402, Tech Hub, Magunta Layout, Nellore';
                    },
                  ),
                ],
              ),
              const SizedBox(height: 16),
              SizedBox(
                width: double.infinity,
                height: 48,
                child: ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF00875A),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  onPressed: () async {
                    final String typed = _addressEditController.text.trim();
                    if (typed.isNotEmpty) {
                      AppPreloadCache.address = typed;
                      setState(() {
                        _currentAddress = typed;
                      });
                      try {
                        final List<Location> locs =
                            await locationFromAddress(typed);
                        if (locs.isNotEmpty && mounted) {
                          setState(() {
                            _currentLat = locs.first.latitude;
                            _currentLng = locs.first.longitude;
                          });
                          _saveUserLiveCoordinatesToFirestore(
                            locs.first.latitude,
                            locs.first.longitude,
                            typed,
                          );
                        }
                      } catch (_) {}
                    }
                    if (context.mounted) {
                      Navigator.pop(context);
                    }
                  },
                  child: const Text(
                    'CONFIRM LOCATION',
                    style: TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildProductCardFromDoc(
    QueryDocumentSnapshot doc, {
    String keyPrefix = 'product',
  }) {
    final data = doc.data() as Map<String, dynamic>;
    final String productId = doc.id;
    final String productName =
        (data['name'] ?? data['title'] ?? 'Product').toString();
    final double productPrice = ((data['price'] ?? 0) as num).toDouble();
    final double marketPrice =
        ((data['marketPrice'] ?? productPrice) as num).toDouble();
    final String productUnit =
        (data['unit'] ?? data['weight'] ?? '1 unit').toString();
    final String imageUrl =
        (data['imageBase64'] ?? data['imageUrl'] ?? data['image'] ?? '')
            .toString();
    final int productStock = ((data['stock'] ?? 1) as num).toInt();

    final String merchantId = (data['merchantId'] ?? '').toString();
    final String category =
        (data['category'] ?? 'Grocery / Supermarket').toString();
    final String description = (data['description'] ?? '').toString();
    final bool isCombo = data['isCombo'] == true || data['isComboOffer'] == true || category.toLowerCase().contains('combo');
    final String comboItems = (data['comboItems'] ?? '').toString();
    final List<String> comboImages = (data['images'] is List)
        ? (data['images'] as List).map((e) => e.toString()).toList()
        : const [];
    final List<Map<String, dynamic>> comboProductsList = (data['comboProductsList'] is List)
        ? (data['comboProductsList'] as List).whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList()
        : const [];

    return Selector<CartProvider, int>(
      selector: (context, cart) => cart.items[productId]?.quantity ?? 0,
      builder: (context, currentQty, child) {
        return ProductCard(
          key: ValueKey('${keyPrefix}_$productId'),
          id: productId,
          name: productName,
          price: productPrice,
          marketPrice: marketPrice,
          unit: productUnit,
          imageUrl: imageUrl,
          stock: productStock,
          merchantId: merchantId,
          category: category,
          description: description,
          isCombo: isCombo,
          comboItems: comboItems,
          comboImages: comboImages,
          comboProductsList: comboProductsList,
          quantityInCart: currentQty,
          onAdd: () {
            context.read<CartProvider>().addItem(
                  id: productId,
                  name: productName,
                  price: productPrice,
                  unit: productUnit,
                  imageUrl: imageUrl,
                );
          },
          onRemove: () {
            context.read<CartProvider>().removeSingleItem(productId);
          },
        );
      },
    );
  }

  /// Tab 0: Home Screen
  Widget _buildHomeBody() {
    return SafeArea(
      bottom: false,
      child: StreamBuilder<QuerySnapshot>(
        stream: _productsStream,
        builder: (context, snapshot) {
          if (snapshot.hasData && snapshot.data!.docs.isNotEmpty) {
            _cachedProductDocs = filterApprovedProducts(snapshot.data!.docs);
          }
          final List<QueryDocumentSnapshot> allDocs = _cachedProductDocs;
          final bool isInitialLoading =
              allDocs.isEmpty && snapshot.connectionState == ConnectionState.waiting;

          final List<QueryDocumentSnapshot> filteredDocs =
              allDocs.where((doc) {
            final data = doc.data() as Map<String, dynamic>;
            final String name = (data['name'] ?? data['title'] ?? '')
                .toString()
                .toLowerCase();
            final String category =
                (data['category'] ?? '').toString().toLowerCase();
            final double price = ((data['price'] ?? 0) as num).toDouble();
            final double marketPrice =
                ((data['marketPrice'] ?? price) as num).toDouble();
            final int stock = ((data['stock'] ?? 1) as num).toInt();

            if (_searchQuery.isNotEmpty && !name.contains(_searchQuery)) {
              return false;
            }
            if (_selectedCategory != 'All' &&
                !category.contains(_selectedCategory.toLowerCase())) {
              return false;
            }
            if (_activeQuickFilter == 'offers' && !(marketPrice > price)) {
              return false;
            }
            if (_activeQuickFilter == 'under99' && !(price <= 99)) {
              return false;
            }
            if (_activeQuickFilter == 'instock' && !(stock > 0)) {
              return false;
            }
            return true;
          }).toList();

          if (_activeQuickFilter == 'price_asc') {
            filteredDocs.sort((a, b) {
              final aData = a.data() as Map<String, dynamic>;
              final bData = b.data() as Map<String, dynamic>;
              final double aPrice = ((aData['price'] ?? 0) as num).toDouble();
              final double bPrice = ((bData['price'] ?? 0) as num).toDouble();
              return aPrice.compareTo(bPrice);
            });
          }

          final bool showCuratedCarousels = _searchQuery.isEmpty &&
              _selectedCategory == 'All' &&
              _activeQuickFilter == 'all' &&
              allDocs.isNotEmpty;

          return CustomScrollView(
            controller: _homeScrollController,
            physics: const BouncingScrollPhysics(),
            slivers: [
              // 1. SCROLLABLE BRAND & LOCATION HEADER
              SliverToBoxAdapter(
                child: _buildScrollableTopHeader(),
              ),

              // 2. PINNED ENLARGED CATEGORIES STRIP (clean header, no top search bar)
              SliverPersistentHeader(
                pinned: true,
                delegate: _StickySearchAndCategoriesDelegate(
                  height: 105.0,
                  child: Container(
                    color: Colors.white,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          color: Colors.white,
                          padding: const EdgeInsets.only(top: 4, bottom: 2),
                          child: HomeCategoryGridSection(
                            selectedCategory: _selectedCategory,
                            onCategorySelected: (cat) {
                              setState(() => _selectedCategory = cat);
                            },
                          ),
                        ),
                        const Divider(height: 1, color: Color(0xFFE2E8F0)),
                      ],
                    ),
                  ),
                ),
              ),

              // 3. BANNERS, SUB-CATEGORIES & FILTERS
              SliverToBoxAdapter(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const SizedBox(height: 4),
                    FestivalOfferBanner(
                      onShopFestivalTap: () {
                        setState(() {
                          _currentIndex = 4; // Switch to Today Offer
                        });
                      },
                    ),
                    const OfferSliderBanner(),
                    if (_selectedCategory != 'All')
                      _buildInlineHomeSubCategories(_selectedCategory),
                    if (showCuratedCarousels)
                      HomeProductSections(
                        allDocs: allDocs,
                        onCartUpdated: () {},
                      ),
                    const SizedBox(height: 8),
                    HomeQuickFilterBar(
                      activeFilter: _activeQuickFilter,
                      onFilterSelected: (filterId) {
                        setState(() => _activeQuickFilter = filterId);
                      },
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(14, 14, 14, 10),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(
                            _selectedCategory == 'All'
                                ? 'All Fresh Products'
                                : _selectedCategory,
                            style: const TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w900,
                              color: Color(0xFF0F172A),
                            ),
                          ),
                          Text(
                            '${filteredDocs.length} items',
                            style: const TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              color: Color(0xFF64748B),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),

              // 3. PRODUCT GRID
              if (isInitialLoading)
                const SliverPadding(
                  padding: EdgeInsets.symmetric(horizontal: 12),
                  sliver: SliverToBoxAdapter(
                    child: HomeProductSkeletonGrid(),
                  ),
                )
              else if (filteredDocs.isEmpty)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 24,
                      vertical: 36,
                    ),
                    child: Column(
                      children: [
                        const Icon(
                          Icons.search_off_rounded,
                          size: 46,
                          color: Color(0xFF94A3B8),
                        ),
                        const SizedBox(height: 8),
                        const Text(
                          'No matching products found',
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.bold,
                            color: Color(0xFF334155),
                          ),
                        ),
                        const SizedBox(height: 8),
                        TextButton.icon(
                          onPressed: () {
                            _searchController.clear();
                            setState(() {
                              _searchQuery = '';
                              _selectedCategory = 'All';
                              _activeQuickFilter = 'all';
                            });
                          },
                          icon: const Icon(Icons.refresh_rounded, size: 16),
                          label: const Text('Reset All Filters'),
                        ),
                      ],
                    ),
                  ),
                )
              else ...[
                // Main 3-Column Clean Grid
                SliverPadding(
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  sliver: SliverGrid(
                    delegate: SliverChildBuilderDelegate(
                      (context, index) {
                        return _buildProductCardFromDoc(
                          filteredDocs[index],
                          keyPrefix: 'main',
                        );
                      },
                      childCount: filteredDocs.length,
                    ),
                    gridDelegate:
                        const SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: 2,
                      childAspectRatio: 0.72,
                      crossAxisSpacing: 10,
                      mainAxisSpacing: 10,
                    ),
                  ),
                ),

                // Endless / Infinite Category Sections
                SliverToBoxAdapter(
                  child: Column(
                    children: List.generate(_endlessBatchCount, (batchIdx) {
                      final group =
                          SmartRecommendationEngine.generateEndlessSection(
                        batchIndex: batchIdx,
                        allDocs: filteredDocs,
                      );
                      if (group.products.isEmpty) {
                        return const SizedBox.shrink();
                      }
                      return Padding(
                        padding: const EdgeInsets.fromLTRB(10, 2, 10, 1),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              group.title,
                              style: const TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w900,
                                color: Color(0xFF0F172A),
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              group.subtitle,
                              style: const TextStyle(
                                fontSize: 11.5,
                                color: Color(0xFF64748B),
                              ),
                            ),
                            const SizedBox(height: 12),
                            GridView.builder(
                              shrinkWrap: true,
                              physics: const NeverScrollableScrollPhysics(),
                              itemCount: group.products.length,
                              gridDelegate:
                                  const SliverGridDelegateWithFixedCrossAxisCount(
                                crossAxisCount: 2,
                                childAspectRatio: 0.72,
                                crossAxisSpacing: 10,
                                mainAxisSpacing: 10,
                              ),
                              itemBuilder: (context, idx) {
                                return _buildProductCardFromDoc(
                                  group.products[idx],
                                  keyPrefix: 'endless_${batchIdx}_$idx',
                                );
                              },
                            ),
                          ],
                        ),
                      );
                    }),
                  ),
                ),
              ],

              const SliverToBoxAdapter(
                child: SizedBox(height: 195),
              ),
            ],
          );
        },
      ),
    );
  }


  Widget _buildInlineHomeSubCategories(String categoryName) {
    return StreamBuilder<QuerySnapshot>(
      stream: FirebaseFirestore.instance.collection('categories').snapshots(),
      builder: (context, catSnap) {
        if (!catSnap.hasData || catSnap.data!.docs.isEmpty) {
          return const SizedBox.shrink();
        }
        Map<String, dynamic>? matchedCat;
        for (final doc in catSnap.data!.docs) {
          final data = doc.data() as Map<String, dynamic>;
          final cName = (data['name'] ?? data['title'] ?? '').toString().trim();
          if (cName.toLowerCase() == categoryName.toLowerCase()) {
            matchedCat = data;
            break;
          }
        }
        if (matchedCat == null || matchedCat['subCategories'] is! List) {
          return const SizedBox.shrink();
        }
        final List<Map<String, dynamic>> subCats = (matchedCat['subCategories'] as List)
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
        if (subCats.isEmpty) return const SizedBox.shrink();

        return Container(
          margin: const EdgeInsets.fromLTRB(12, 8, 12, 4),
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: const Color(0xFFE2E8F0)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    "$categoryName Sub-Categories",
                    style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w900, color: Color(0xFF0F172A)),
                  ),
                  Text(
                    "${subCats.length} items",
                    style: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: Color(0xFF00875A)),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              GridView.builder(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                itemCount: subCats.length,
                gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: 4,
                  childAspectRatio: 0.74,
                  crossAxisSpacing: 10,
                  mainAxisSpacing: 10,
                ),
                itemBuilder: (context, sIdx) {
                  final sub = subCats[sIdx];
                  final String sName = (sub['name'] ?? 'Sub').toString();
                  final String sImg = (sub['imageBase64'] ?? sub['imageUrl'] ?? '').toString();
                  final List<Map<String, dynamic>> children = (sub['childCategories'] is List)
                      ? (sub['childCategories'] as List).whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList()
                      : [];

                  return GestureDetector(
                    onTap: () {
                      Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) => SubCategoryExplorerScreen(
                            mainCategoryName: categoryName,
                            subCategoryName: sName,
                            subCategoryImage: sImg,
                            allSubCategories: subCats,
                            childCategories: children,
                            deliveryAddress: _currentAddress,
                          ),
                        ),
                      );
                    },
                    child: Column(
                      children: [
                        Expanded(
                          child: Container(
                            width: double.infinity,
                            padding: const EdgeInsets.all(5),
                            decoration: BoxDecoration(
                              color: const Color(0xFFFAF5EB),
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(color: const Color(0xFFF1E8D6)),
                            ),
                            clipBehavior: Clip.antiAlias,
                            child: _buildSubCategoryThumb(sName, sImg, false),
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          sName,
                          textAlign: TextAlign.center,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.w700,
                            color: Color(0xFF0F172A),
                            height: 1.15,
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ],
          ),
        );
      },
    );
  }

  /// Tab 1: Categories Tab (Image 1: Top Main Category Tabs + 4-Column Sub-Categories Grid -> pushes Image 2 & 3 Left-Rail Explorer)
  Widget _buildCategoriesBody() {
    return SafeArea(
      bottom: false,
      child: Column(
        children: [
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            color: const Color(0xFF00875A),
            child: const Row(
              children: [
                Icon(Icons.dashboard_rounded, color: Colors.white, size: 20),
                SizedBox(width: 8),
                Text(
                  'Shop by Categories',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 16.5,
                    fontWeight: FontWeight.w900,
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: StreamBuilder<QuerySnapshot>(
              stream: FirebaseFirestore.instance.collection('categories').snapshots(),
              builder: (context, catSnap) {
                final List<Map<String, dynamic>> mainCats = [];
                if (catSnap.hasData && catSnap.data!.docs.isNotEmpty) {
                  final active = catSnap.data!.docs.where((d) {
                    final data = d.data() as Map<String, dynamic>;
                    return data['isActive'] != false;
                  }).toList();
                  active.sort((a, b) {
                    final ao = (a.data() as Map<String, dynamic>)['order'];
                    final bo = (b.data() as Map<String, dynamic>)['order'];
                    return (ao is num ? ao.toInt() : 99).compareTo(bo is num ? bo.toInt() : 99);
                  });
                  for (final d in active) {
                    mainCats.add(Map<String, dynamic>.from(d.data() as Map));
                  }
                }

                // Filter Main Categories to display sections for
                final List<Map<String, dynamic>> visibleMainCats = _selectedCategory == 'All'
                    ? mainCats
                    : mainCats.where((c) => (c['name'] ?? c['title'] ?? '').toString().toLowerCase() == _selectedCategory.toLowerCase()).toList();

                return Column(
                  children: [
                    // Top Horizontal Main Categories Tabs (Image 1 style)
                    Container(
                      height: 46,
                      color: Colors.white,
                      child: ListView(
                        scrollDirection: Axis.horizontal,
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                        children: [
                          _buildMainCatTab('All'),
                          ...mainCats.map((c) => _buildMainCatTab((c['name'] ?? c['title'] ?? '').toString())),
                        ],
                      ),
                    ),
                    const Divider(height: 1, color: Color(0xFFE2E8F0)),

                    // Main Content: 4-Column Sub-Categories Grid per Category (Image 1 style)
                    Expanded(
                      child: Container(
                        color: Colors.white,
                        child: visibleMainCats.isEmpty
                            ? const Center(
                                child: Text(
                                  'No categories available yet.',
                                  style: TextStyle(color: Color(0xFF64748B), fontWeight: FontWeight.w600),
                                ),
                              )
                            : ListView.builder(
                                padding: const EdgeInsets.fromLTRB(12, 10, 12, 180),
                                itemCount: visibleMainCats.length,
                                itemBuilder: (context, idx) {
                                  final cat = visibleMainCats[idx];
                                  final String catName = (cat['name'] ?? cat['title'] ?? 'Category').toString();
                                  final String catImg = (cat['imageBase64'] ?? cat['imageUrl'] ?? '').toString();
                                  final List<Map<String, dynamic>> subCats = (cat['subCategories'] is List)
                                      ? (cat['subCategories'] as List).whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList()
                                      : [];

                                  // If no sub-categories added yet, show a single tile to open the Category directly
                                  final List<Map<String, dynamic>> gridItems = subCats.isNotEmpty
                                      ? subCats
                                      : [
                                          {'name': 'All $catName', 'imageUrl': catImg, 'childCategories': const []}
                                        ];

                                  return Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Padding(
                                        padding: const EdgeInsets.only(top: 6, bottom: 8),
                                        child: Text(
                                          catName,
                                          style: const TextStyle(
                                            fontSize: 15.5,
                                            fontWeight: FontWeight.w900,
                                            color: Color(0xFF0F172A),
                                          ),
                                        ),
                                      ),
                                      GridView.builder(
                                        shrinkWrap: true,
                                        physics: const NeverScrollableScrollPhysics(),
                                        itemCount: gridItems.length,
                                        gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                                          crossAxisCount: 4,
                                          childAspectRatio: 0.72,
                                          crossAxisSpacing: 10,
                                          mainAxisSpacing: 10,
                                        ),
                                        itemBuilder: (context, sIdx) {
                                          final sub = gridItems[sIdx];
                                          final String sName = (sub['name'] ?? 'Sub').toString();
                                          final String sImg = (sub['imageBase64'] ?? sub['imageUrl'] ?? '').toString();
                                          final List<Map<String, dynamic>> children = (sub['childCategories'] is List)
                                              ? (sub['childCategories'] as List).whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList()
                                              : [];

                                          return GestureDetector(
                                            onTap: () {
                                              Navigator.push(
                                                context,
                                                MaterialPageRoute(
                                                  builder: (_) => SubCategoryExplorerScreen(
                                                    mainCategoryName: catName,
                                                    subCategoryName: subCats.isEmpty ? "All" : sName,
                                                    subCategoryImage: sImg,
                                                    allSubCategories: subCats,
                                                    childCategories: children,
                                                    deliveryAddress: _currentAddress,
                                                  ),
                                                ),
                                              );
                                            },
                                            child: Column(
                                              children: [
                                                Expanded(
                                                  child: Container(
                                                    width: double.infinity,
                                                    padding: const EdgeInsets.all(6),
                                                    decoration: BoxDecoration(
                                                      color: CategoryColorPalette.getColors(sName, index: sIdx).bgColor,
                                                      borderRadius: BorderRadius.circular(14),
                                                      border: Border.all(color: CategoryColorPalette.getColors(sName, index: sIdx).borderColor, width: 1.0),
                                                    ),
                                                    clipBehavior: Clip.antiAlias,
                                                    child: _buildSubCategoryThumb(sName, sImg, false),
                                                  ),
                                                ),
                                                const SizedBox(height: 4),
                                                Text(
                                                  sName,
                                                  textAlign: TextAlign.center,
                                                  maxLines: 2,
                                                  overflow: TextOverflow.ellipsis,
                                                  style: const TextStyle(
                                                    fontSize: 10.5,
                                                    fontWeight: FontWeight.w700,
                                                    color: Color(0xFF0F172A),
                                                    height: 1.15,
                                                  ),
                                                ),
                                              ],
                                            ),
                                          );
                                        },
                                      ),
                                      const SizedBox(height: 10),
                                    ],
                                  );
                                },
                              ),
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMainCatTab(String catName) {
    final bool isSel = _selectedCategory.toLowerCase() == catName.toLowerCase();
    return GestureDetector(
      onTap: () {
        setState(() {
          _selectedCategory = catName;
        });
      },
      child: Container(
        margin: const EdgeInsets.only(right: 16),
        decoration: BoxDecoration(
          border: Border(
            bottom: BorderSide(
              color: isSel ? const Color(0xFF00875A) : Colors.transparent,
              width: 2.5,
            ),
          ),
        ),
        alignment: Alignment.center,
        child: Text(
          catName == 'All' ? 'All' : catName,
          style: TextStyle(
            fontSize: 12.5,
            fontWeight: isSel ? FontWeight.w900 : FontWeight.w600,
            color: isSel ? const Color(0xFF00875A) : const Color(0xFF475569),
          ),
        ),
      ),
    );
  }

  Widget _buildSubCategoryThumb(String name, String imgStr, bool isSel) {
    final trimmed = imgStr.trim();
    if (trimmed.isNotEmpty) {
      if (trimmed.startsWith('http://') || trimmed.startsWith('https://')) {
        return Image.network(trimmed, fit: BoxFit.contain, errorBuilder: (c, e, s) => Icon(Icons.category_rounded, color: isSel ? const Color(0xFF00875A) : const Color(0xFF64748B), size: 24));
      }
      try {
        final clean = trimmed.contains(',') ? trimmed.split(',').last : trimmed;
        return Image.memory(base64Decode(clean.trim()), fit: BoxFit.contain);
      } catch (_) {}
    }
    return Icon(
      name == 'All' ? Icons.grid_view_rounded : Icons.local_mall_rounded,
      color: isSel ? const Color(0xFF00875A) : const Color(0xFF00875A).withAlpha(180),
      size: 26,
    );
  }

  /// Tab 2: Dedicated Search Tab (Requirement 3: Search with animated product names and icons scrolling UPWARD)
  Widget _buildSearchBody() {
    return SafeArea(
      bottom: false,
      child: Column(
        children: [
          Container(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
            color: const Color(0xFF00875A),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Row(
                  children: [
                    Icon(Icons.search_rounded, color: Colors.white, size: 22),
                    SizedBox(width: 8),
                    Text(
                      'Search Fresh Groceries & Essentials',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 16.5,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                // Requirement 3: Dedicated animated search bar where "search for milk" scrolls UPWARD with changing icons
                _DedicatedSearchBarWithRotatingHints(
                  controller: _dedicatedSearchController,
                  searchQuery: _dedicatedSearchQuery,
                  onQueryChanged: (val) {
                    setState(() {
                      _dedicatedSearchQuery = val;
                    });
                  },
                ),
              ],
            ),
          ),

          // Trending Search Suggestion Chips
          Container(
            color: const Color(0xFFF8FAFC),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  const Text(
                    'Trending: ',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.bold,
                      color: Color(0xFF64748B),
                    ),
                  ),
                  ...[
                    'Milk & Curd',
                    'Tomato',
                    'Onion',
                    'Sona Masoori',
                    'Sunflower Oil',
                    'Atta',
                    'Biscuits',
                  ].map((chip) {
                    return Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: ActionChip(
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        label: Text(chip),
                        labelStyle: const TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: Color(0xFF1E293B),
                        ),
                        backgroundColor: Colors.white,
                        side: const BorderSide(color: Color(0xFFCBD5E1)),
                        onPressed: () {
                          _dedicatedSearchController.text = chip;
                          setState(() {
                            _dedicatedSearchQuery = chip.toLowerCase();
                          });
                        },
                      ),
                    );
                  }),
                ],
              ),
            ),
          ),

          // Search Results in 3-column clean grid
          Expanded(
            child: StreamBuilder<QuerySnapshot>(
              stream: _productsStream,
              builder: (context, snapshot) {
                if (snapshot.hasData && snapshot.data!.docs.isNotEmpty) {
                  _cachedProductDocs = filterApprovedProducts(snapshot.data!.docs);
                }
                final List<QueryDocumentSnapshot> allDocs = _cachedProductDocs;

                final List<QueryDocumentSnapshot> matchedDocs =
                    allDocs.where((doc) {
                  if (_dedicatedSearchQuery.isEmpty) return true;
                  final data = doc.data() as Map<String, dynamic>;
                  final String name = (data['name'] ?? data['title'] ?? '')
                      .toString()
                      .toLowerCase();
                  final String category =
                      (data['category'] ?? '').toString().toLowerCase();
                  return name.contains(_dedicatedSearchQuery) ||
                      category.contains(_dedicatedSearchQuery);
                }).toList();

                if (matchedDocs.isEmpty) {
                  return Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24.0),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          const Icon(
                            Icons.search_off_rounded,
                            size: 46,
                            color: Color(0xFF94A3B8),
                          ),
                          const SizedBox(height: 8),
                          Text(
                            'No items matching "$_dedicatedSearchQuery"',
                            style: const TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.bold,
                              color: Color(0xFF334155),
                            ),
                          ),
                          const SizedBox(height: 4),
                          const Text(
                            'Try searching for milk, rice, oil or fresh vegetables',
                            style: TextStyle(
                              fontSize: 12,
                              color: Color(0xFF64748B),
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                }

                return GridView.builder(
                  physics: const BouncingScrollPhysics(),
                  padding: const EdgeInsets.fromLTRB(12, 12, 12, 195),
                  itemCount: matchedDocs.length,
                  gridDelegate:
                      const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 2,
                    childAspectRatio: 0.72,
                    crossAxisSpacing: 10,
                    mainAxisSpacing: 10,
                  ),
                  itemBuilder: (context, idx) {
                    return _buildProductCardFromDoc(
                      matchedDocs[idx],
                      keyPrefix: 'search_$idx',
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

  /// Tab 4: Today Offer Tab
  Widget _buildTodayOffersBody() {
    return SafeArea(
      bottom: false,
      child: Column(
        children: [
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            decoration: const BoxDecoration(
              gradient: LinearGradient(
                colors: [
                  Color(0xFFE11D48),
                  Color(0xFFBE123C),
                  Color(0xFF9F1239),
                ],
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
              ),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Row(
                  children: [
                    Icon(
                      Icons.celebration_rounded,
                      color: Colors.white,
                      size: 22,
                    ),
                    SizedBox(width: 8),
                    Text(
                      'Today Offers & Combos',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 17,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                  ],
                ),
                TextButton.icon(
                  style: TextButton.styleFrom(
                    foregroundColor: Colors.white,
                    backgroundColor: const Color(0x33FFFFFF),
                    padding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  ),
                  onPressed: () {
                    Navigator.push(
                      context,
                      MaterialPageRoute(builder: (_) => const HelpScreen()),
                    );
                  },
                  icon: const Icon(Icons.support_agent_rounded, size: 16),
                  label: const Text(
                    'Help',
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
                  ),
                ),
              ],
            ),
          ),

          // Category Shortcut Pills for Today Offers
          Container(
            color: const Color(0xFFFFF1F2),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  ...[
                    'All',
                    'Milk & Dairy',
                    'Vegetables',
                    'Grocery',
                    'Pharmacy',
                    'Snacks',
                  ].map((cat) {
                    final bool isSel = _selectedOfferCategory == cat;
                    return Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: InkWell(
                        onTap: () {
                          setState(() {
                            _selectedOfferCategory = cat;
                          });
                        },
                        borderRadius: BorderRadius.circular(16),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 5,
                          ),
                          decoration: BoxDecoration(
                            color: isSel ? const Color(0xFFE11D48) : Colors.white,
                            borderRadius: BorderRadius.circular(16),
                            border: Border.all(
                              color: isSel
                                  ? const Color(0xFFE11D48)
                                  : const Color(0xFFFECDD3),
                            ),
                          ),
                          child: Text(
                            cat,
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight:
                                  isSel ? FontWeight.w900 : FontWeight.w600,
                              color:
                                  isSel ? Colors.white : const Color(0xFF9F1239),
                            ),
                          ),
                        ),
                      ),
                    );
                  }),
                ],
              ),
            ),
          ),

          Expanded(
            child: StreamBuilder<QuerySnapshot>(
              stream: _productsStream,
              builder: (context, snapshot) {
                if (snapshot.hasData && snapshot.data!.docs.isNotEmpty) {
                  _cachedProductDocs = filterApprovedProducts(snapshot.data!.docs);
                }
                final List<QueryDocumentSnapshot> allDocs = _cachedProductDocs;

                // Strictly show ONLY Admin-approved & Admin-created Combo Offers
                final List<QueryDocumentSnapshot> comboDocs = allDocs.where((doc) {
                  final data = doc.data() as Map<String, dynamic>;
                  final String category = (data['category'] ?? '').toString().toLowerCase();
                  final bool isCombo = data['isCombo'] == true || data['isComboOffer'] == true || category.contains('combo');
                  if (!isCombo) return false;
                  if (_selectedOfferCategory != 'All') {
                    final sel = _selectedOfferCategory.toLowerCase();
                    final String name = (data['name'] ?? data['title'] ?? '').toString().toLowerCase();
                    final String items = (data['comboItems'] ?? '').toString().toLowerCase();
                    return category.contains(sel) || name.contains(sel) || items.contains(sel);
                  }
                  return true;
                }).toList();

                // Recommended non-combo products to show directly below Combos
                final List<QueryDocumentSnapshot> recommendedDocs = allDocs.where((doc) {
                  final data = doc.data() as Map<String, dynamic>;
                  final String category = (data['category'] ?? '').toString().toLowerCase();
                  return !(data['isCombo'] == true || data['isComboOffer'] == true || category.contains('combo'));
                }).take(9).toList();

                final List<QueryDocumentSnapshot> displayDocs = comboDocs;

                return ListView(
                  physics: const BouncingScrollPhysics(),
                  padding: const EdgeInsets.only(bottom: 195),
                  children: [
                    const FestivalOfferBanner(),
                    const SizedBox(height: 6),
                    const OfferSliderBanner(),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(10, 2, 10, 1),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(
                            _selectedOfferCategory == 'All'
                                ? 'Today\'s Special Deals & Combos'
                                : '$_selectedOfferCategory Special Deals',
                            style: const TextStyle(
                              fontSize: 15.5,
                              fontWeight: FontWeight.w900,
                              color: Color(0xFF0F172A),
                            ),
                          ),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              color: const Color(0xFFFFE4E6),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Text(
                              '${displayDocs.length} Deals',
                              style: const TextStyle(
                                fontSize: 10.5,
                                fontWeight: FontWeight.bold,
                                color: Color(0xFFBE123C),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (displayDocs.isEmpty)
                      Container(
                        margin: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                        padding: const EdgeInsets.all(20),
                        decoration: BoxDecoration(
                          color: const Color(0xFFFAF5FF),
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: const Color(0xFF7C3AED).withAlpha(60)),
                        ),
                        child: const Column(
                          children: [
                            Icon(Icons.local_offer_outlined, color: Color(0xFF7C3AED), size: 36),
                            SizedBox(height: 8),
                            Text(
                              'No approved combo deals available right now.',
                              style: TextStyle(fontWeight: FontWeight.bold, color: Color(0xFF4C1D95), fontSize: 13),
                            ),
                            Text(
                              'Check back soon for curated combo packs!',
                              style: TextStyle(color: Color(0xFF64748B), fontSize: 11),
                            ),
                          ],
                        ),
                      )
                    else
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                        child: GridView.builder(
                          shrinkWrap: true,
                          physics: const NeverScrollableScrollPhysics(),
                          itemCount: displayDocs.length,
                          gridDelegate:
                              const SliverGridDelegateWithFixedCrossAxisCount(
                            crossAxisCount: 2,
                            childAspectRatio: 0.72,
                            crossAxisSpacing: 10,
                            mainAxisSpacing: 10,
                          ),
                          itemBuilder: (context, idx) {
                            return _buildProductCardFromDoc(
                              displayDocs[idx],
                              keyPrefix: 'offer_$idx',
                            );
                          },
                        ),
                      ),
                    if (recommendedDocs.isNotEmpty) ...[
                      const Padding(
                        padding: EdgeInsets.fromLTRB(14, 18, 14, 8),
                        child: Row(
                          children: [
                            Icon(Icons.thumb_up_alt_rounded, color: Color(0xFF00875A), size: 18),
                            SizedBox(width: 6),
                            Text(
                              'Recommended Products for You',
                              style: TextStyle(
                                fontSize: 15.5,
                                fontWeight: FontWeight.w900,
                                color: Color(0xFF0F172A),
                              ),
                            ),
                          ],
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                        child: GridView.builder(
                          shrinkWrap: true,
                          physics: const NeverScrollableScrollPhysics(),
                          itemCount: recommendedDocs.length,
                          gridDelegate:
                              const SliverGridDelegateWithFixedCrossAxisCount(
                            crossAxisCount: 2,
                            childAspectRatio: 0.72,
                            crossAxisSpacing: 10,
                            mainAxisSpacing: 10,
                          ),
                          itemBuilder: (context, idx) {
                            return _buildProductCardFromDoc(
                              recommendedDocs[idx],
                              keyPrefix: 'rec_offer_$idx',
                            );
                          },
                        ),
                      ),
                    ],
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTransitionSkeletonBody() {
    return Container(
      color: const Color(0xFFF8FAFC),
      child: Column(
        children: [
          _buildScrollableTopHeader(),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    height: 118,
                    width: double.infinity,
                    decoration: BoxDecoration(
                      color: const Color(0xFFE2E8F0).withValues(alpha: 0.55),
                      borderRadius: BorderRadius.circular(16),
                    ),
                  ),
                  const SizedBox(height: 16),
                  Row(
                    children: List.generate(
                      4,
                      (index) => Expanded(
                        child: Container(
                          height: 68,
                          margin: EdgeInsets.only(right: index == 3 ? 0 : 10),
                          decoration: BoxDecoration(
                            color: const Color(0xFFE2E8F0).withValues(alpha: 0.55),
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                  Expanded(
                    child: GridView.builder(
                      physics: const NeverScrollableScrollPhysics(),
                      gridDelegate:
                          const SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: 2,
                        crossAxisSpacing: 12,
                        mainAxisSpacing: 12,
                        childAspectRatio: 0.85,
                      ),
                      itemCount: 4,
                      itemBuilder: (_, _) => Container(
                        decoration: BoxDecoration(
                          color: Colors.white,
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: const Color(0xFFF1F5F9)),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final List<Widget> pages = _homeContentReady
        ? [
            _buildHomeBody(),
            _buildCategoriesBody(),
            const MyOrdersScreen(),
            _buildTodayOffersBody(),
          ]
        : [_buildTransitionSkeletonBody()];

    final int safeIndex =
        (_currentIndex < pages.length && _currentIndex >= 0) ? _currentIndex : 0;

    final List<String> offerImages = _extractOfferImageUrls();

    return Scaffold(
      backgroundColor: Colors.white,
      body: Stack(
        children: [
          Positioned.fill(
            child: NotificationListener<ScrollNotification>(
              onNotification: _handleAnyScroll,
              child: RepaintBoundary(
                child: _homeContentReady
                  ? IndexedStack(
                      key: const ValueKey('home_ready_stack'),
                      index: safeIndex,
                      children: pages,
                    )
                  : pages.first,
              ),
            ),
          ),
          // Inline Home Search Overlay (opens directly on Home Screen when Hover Search tapped)
          if (_isInlineSearchOpen)
            Positioned.fill(
              child: Material(
                color: Colors.white,
                child: Column(
                  children: [
                    SafeArea(
                      bottom: false,
                      child: Container(
                        padding: const EdgeInsets.fromLTRB(6, 6, 8, 6),
                        decoration: const BoxDecoration(
                          color: Colors.white,
                          border: Border(
                            bottom: BorderSide(color: Color(0xFFE2E8F0)),
                          ),
                        ),
                        child: Row(
                          children: [
                            IconButton(
                              icon: const Icon(
                                Icons.arrow_back_ios_new_rounded,
                                size: 19,
                                color: Color(0xFF0F172A),
                              ),
                              onPressed: () {
                                FocusScope.of(context).unfocus();
                                setState(() => _isInlineSearchOpen = false);
                              },
                            ),
                            const Expanded(
                              child: Text(
                                'Search Flash2Mart',
                                style: TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w800,
                                  color: Color(0xFF0F172A),
                                ),
                              ),
                            ),
                            TextButton(
                              onPressed: () {
                                FocusScope.of(context).unfocus();
                                setState(() {
                                  _dedicatedSearchController.clear();
                                  _dedicatedSearchQuery = '';
                                  _isInlineSearchOpen = false;
                                });
                              },
                              child: const Text(
                                'Close',
                                style: TextStyle(
                                  color: Color(0xFF00875A),
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    Expanded(child: _buildSearchBody()),
                  ],
                ),
              ),
            ),
          // Smart floating hover Search icon (zero-rebuild ValueListenableBuilder)
          if (!_isInlineSearchOpen && safeIndex != 2)
            Positioned(
              right: 16,
              bottom: 148,
              child: ValueListenableBuilder<bool>(
                valueListenable: _showHoverSearchNotifier,
                builder: (context, showSearch, child) {
                  return IgnorePointer(
                    ignoring: !showSearch,
                    child: AnimatedScale(
                      scale: showSearch ? 1.0 : 0.0,
                      duration: const Duration(milliseconds: 180),
                      curve: Curves.easeOutCubic,
                      child: AnimatedOpacity(
                        opacity: showSearch ? 1.0 : 0.0,
                        duration: const Duration(milliseconds: 160),
                        child: child,
                      ),
                    ),
                  );
                },
                child: Material(
                  color: Colors.white,
                  elevation: 6,
                  shadowColor: const Color(0x3300875A),
                  shape: const CircleBorder(
                    side: BorderSide(color: Color(0xFF00875A), width: 1.5),
                  ),
                  child: InkWell(
                    customBorder: const CircleBorder(),
                    onTap: () {
                      setState(() => _isInlineSearchOpen = true);
                    },
                    child: const SizedBox(
                      width: 50,
                      height: 50,
                      child: Icon(
                        Icons.search_rounded,
                        color: Color(0xFF00875A),
                        size: 26,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                // Floating AI Assistant button on Home & Categories
                if ((safeIndex == 0 || safeIndex == 1) && !_isInlineSearchOpen) const Flash2MartAiButton(),
                // Pinned on all 4 main screens
                if (safeIndex != 2 && !_isInlineSearchOpen) const ActiveOrderFloatingBanner(),
                Selector<CartProvider, int>(
                  selector: (context, cart) => cart.totalQuantity,
                  builder: (context, totalQuantity, child) {
                    if (totalQuantity <= 0) return const SizedBox.shrink();

                    final cartProvider =
                        Provider.of<CartProvider>(context, listen: false);
                    return BottomOrderBar(
                      totalQuantity: totalQuantity,
                      totalAmount: cartProvider.totalAmount,
                      selectedAddress: _currentAddress,
                      onViewCartPressed: () {
                        Navigator.push(
                          context,
                          MaterialPageRoute(
                            builder: (_) => CheckoutScreen(
                              selectedAddress: _currentAddress,
                              customerLat: _currentLat,
                              customerLng: _currentLng,
                            ),
                          ),
                        );
                      },
                    );
                  },
                ),
                if (!_isInlineSearchOpen)
                  ValueListenableBuilder<bool>(
                    valueListenable: _showBottomNavNotifier,
                    builder: (context, showNav, child) {
                      return IgnorePointer(
                        ignoring: !showNav,
                        child: AnimatedSlide(
                          offset: showNav ? Offset.zero : const Offset(0, 1.35),
                          duration: const Duration(milliseconds: 220),
                          curve: Curves.easeOutCubic,
                          child: child,
                        ),
                      );
                    },
                    child: CustomBottomNavBar(
                      currentIndex: safeIndex,
                      offerImages: offerImages,
                      onTap: (index) {
                        _showBottomNavNotifier.value = true;
                        setState(() {
                          _currentIndex = index;
                        });
                      },
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// Scrollable Header containing the Flash2Mart App Icon, Title, Location, Help & Search
  Widget _buildScrollableTopHeader() {
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 8, 14, 6),
      decoration: const BoxDecoration(
        color: Color(0xFF00875A),
      ),
      child: Column(
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        // Flash2Mart App Icon
                        Container(
                          width: 32,
                          height: 32,
                          decoration: BoxDecoration(
                            color: Colors.white,
                            borderRadius: BorderRadius.circular(9),
                            boxShadow: const [
                              BoxShadow(
                                color: Color(0x22000000),
                                blurRadius: 4,
                                offset: Offset(0, 2),
                              ),
                            ],
                          ),
                          clipBehavior: Clip.antiAlias,
                          child: Image.asset(
                            'assets/icon/app_icon.png',
                            fit: BoxFit.cover,
                            errorBuilder: (context, error, stackTrace) =>
                                const Icon(
                              Icons.flash_on_rounded,
                              color: Color(0xFF00875A),
                              size: 22,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        const Text(
                          'Flash2Mart',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 21,
                            fontWeight: FontWeight.w900,
                            letterSpacing: 0.4,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.amber.shade400,
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: const Row(
                            children: [
                              Icon(Icons.bolt, size: 12, color: Colors.black),
                              Text(
                                '15 MINS',
                                style: TextStyle(
                                  fontSize: 9.5,
                                  fontWeight: FontWeight.w900,
                                  color: Colors.black,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 5),
                    Hero(
                      tag: 'deliver_to_address_hero',
                      createRectTween: (begin, end) =>
                          MaterialRectArcTween(begin: begin, end: end),
                      child: Material(
                        type: MaterialType.transparency,
                        child: GestureDetector(
                          onTap: _showLocationBottomSheet,
                          child: Row(
                            children: [
                              const Icon(
                                Icons.near_me_rounded,
                                color: Colors.white,
                                size: 14,
                              ),
                              const SizedBox(width: 4),
                              Expanded(
                                child: Text(
                                  _isLoadingLocation
                                      ? 'Finding delivery address...'
                                      : 'Deliver to: $_currentAddress',
                                  maxLines: 1,
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 12,
                                    fontWeight: FontWeight.w700,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              ),
                              const Icon(
                                Icons.keyboard_arrow_down,
                                color: Colors.white70,
                                size: 16,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),

              // Small Help Icon next to Profile Icon
              GestureDetector(
                onTap: () {
                  Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (context) => const HelpScreen(),
                    ),
                  );
                },
                child: Tooltip(
                  message: 'Help & Support',
                  child: Container(
                    width: 36,
                    height: 36,
                    decoration: BoxDecoration(
                      color: const Color(0x33FFFFFF),
                      shape: BoxShape.circle,
                      border: Border.all(color: Colors.white30),
                    ),
                    child: const Icon(
                      Icons.help_outline_rounded,
                      color: Colors.white,
                      size: 20,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),

              // Profile Icon
              GestureDetector(
                onTap: () {
                  Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (context) => ProfileScreen(
                        currentAddress: _currentAddress,
                        onAddressTap: _showLocationBottomSheet,
                      ),
                    ),
                  );
                },
                child: const CircleAvatar(
                  radius: 18,
                  backgroundColor: Color(0x33FFFFFF),
                  child: Icon(Icons.person_outline, color: Colors.white),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Dedicated Search Bar for Tab 2 where 'Search for "Milk"' etc. scrolls UPWARD with changing icons!
class _DedicatedSearchBarWithRotatingHints extends StatefulWidget {
  final TextEditingController controller;
  final String searchQuery;
  final ValueChanged<String> onQueryChanged;

  const _DedicatedSearchBarWithRotatingHints({
    required this.controller,
    required this.searchQuery,
    required this.onQueryChanged,
  });

  @override
  State<_DedicatedSearchBarWithRotatingHints> createState() =>
      _DedicatedSearchBarWithRotatingHintsState();
}

class _DedicatedSearchBarWithRotatingHintsState
    extends State<_DedicatedSearchBarWithRotatingHints> {
  final FocusNode _focusNode = FocusNode();
  Timer? _hintTimer;
  int _hintIndex = 0;
  bool _isFocused = false;

  static const List<Map<String, dynamic>> _searchHints = [
    {'icon': Icons.egg_alt_rounded, 'text': 'Search for "Milk, Curd & Dairy"'},
    {'icon': Icons.eco_rounded, 'text': 'Search for "Fresh Tomatoes & Veggies"'},
    {'icon': Icons.soup_kitchen_rounded, 'text': 'Search for "Sona Masoori Rice & Atta"'},
    {'icon': Icons.water_drop_rounded, 'text': 'Search for "Sunflower Oil & Ghee"'},
    {'icon': Icons.cookie_rounded, 'text': 'Search for "Biscuits, Tea & Snacks"'},
    {'icon': Icons.local_fire_department_rounded, 'text': 'Search for "Masala, Spices & Dal"'},
  ];

  @override
  void initState() {
    super.initState();
    _focusNode.addListener(() {
      if (mounted) {
        setState(() {
          _isFocused = _focusNode.hasFocus;
        });
      }
    });
    _hintTimer = Timer.periodic(const Duration(milliseconds: 2200), (_) {
      if (mounted && widget.searchQuery.isEmpty && !_isFocused) {
        setState(() {
          _hintIndex = (_hintIndex + 1) % _searchHints.length;
        });
      }
    });
  }

  @override
  void dispose() {
    _hintTimer?.cancel();
    _focusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final bool showAnimatedHint = widget.searchQuery.isEmpty && !_isFocused;
    final currentHint = _searchHints[_hintIndex];
    final IconData hintIcon = currentHint['icon'] as IconData;
    final String hintText = currentHint['text'] as String;

    return Container(
      height: 36,
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        boxShadow: const [
          BoxShadow(
            color: Color(0x14000000),
            blurRadius: 8,
            offset: Offset(0, 3),
          ),
        ],
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        alignment: Alignment.centerLeft,
        children: [
          if (showAnimatedHint)
            Positioned(
              left: 42,
              right: 16,
              top: 0,
              bottom: 0,
              child: IgnorePointer(
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: AnimatedSwitcher(
                    duration: const Duration(milliseconds: 400),
                    transitionBuilder:
                        (Widget child, Animation<double> animation) {
                      final inTween = Tween<Offset>(
                        begin: const Offset(0.0, 1.0), // Scroll UPWARD
                        end: Offset.zero,
                      );
                      return ClipRect(
                        child: SlideTransition(
                          position: inTween.animate(
                            CurvedAnimation(
                              parent: animation,
                              curve: Curves.easeOutCubic,
                            ),
                          ),
                          child: FadeTransition(
                            opacity: animation,
                            child: child,
                          ),
                        ),
                      );
                    },
                    child: Row(
                      key: ValueKey<int>(_hintIndex),
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          hintIcon,
                          size: 15,
                          color: const Color(0xFF00875A),
                        ),
                        const SizedBox(width: 6),
                        Flexible(
                          child: Text(
                            hintText,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Color(0xFF64748B),
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          TextField(
            controller: widget.controller,
            focusNode: _focusNode,
            onChanged: (v) => widget.onQueryChanged(v.trim().toLowerCase()),
            decoration: InputDecoration(
              hintText: showAnimatedHint ? '' : 'Type product name...',
              hintStyle: const TextStyle(
                color: Color(0xFF64748B),
                fontSize: 12.5,
              ),
              prefixIcon: const Icon(
                Icons.search_rounded,
                color: Color(0xFF00875A),
                size: 20,
              ),
              suffixIcon: widget.searchQuery.isNotEmpty
                  ? IconButton(
                      icon: const Icon(
                        Icons.cancel_rounded,
                        size: 18,
                        color: Colors.grey,
                      ),
                      onPressed: () {
                        widget.controller.clear();
                        widget.onQueryChanged('');
                      },
                    )
                  : null,
              border: InputBorder.none,
              contentPadding: const EdgeInsets.symmetric(vertical: 11),
            ),
          ),
        ],
      ),
    );
  }
}

/// Standalone StatefulWidget for the rotating search bar hints on Home Screen
class _SearchBarWithRotatingHints extends StatefulWidget {
  final TextEditingController controller;
  final String searchQuery;
  final ValueChanged<String> onQueryChanged;

  const _SearchBarWithRotatingHints({
    required this.controller,
    required this.searchQuery,
    required this.onQueryChanged,
  });

  @override
  State<_SearchBarWithRotatingHints> createState() =>
      _SearchBarWithRotatingHintsState();
}

class _SearchBarWithRotatingHintsState
    extends State<_SearchBarWithRotatingHints> {
  final FocusNode _focusNode = FocusNode();
  Timer? _hintTimer;
  int _hintIndex = 0;
  bool _isFocused = false;

  static const List<String> _hints = [
    'Search "Fresh Milk, Curd & Pure Ghee" 🥛',
    'Search "Sona Masoori Rice & Toor Dal" 🌾',
    'Search "Farm Fresh Tomatoes & Onions" 🍅',
    'Search "Sunflower Oil, Atta & Masala" 🌻',
    'Search "Festival Sweets & Dry Fruits" 🪔',
    'Search "Cold Drinks, Biscuits & Snacks" 🍪',
    '"Order Now — 15 Mins Doorstep Delivery!" ⚡',
  ];

  @override
  void initState() {
    super.initState();
    _focusNode.addListener(() {
      if (mounted) {
        setState(() {
          _isFocused = _focusNode.hasFocus;
        });
      }
    });
    _hintTimer = Timer.periodic(const Duration(milliseconds: 2400), (_) {
      if (mounted && widget.searchQuery.isEmpty && !_isFocused) {
        setState(() {
          _hintIndex = (_hintIndex + 1) % _hints.length;
        });
      }
    });
  }

  @override
  void dispose() {
    _hintTimer?.cancel();
    _focusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final bool showAnimatedHint = widget.searchQuery.isEmpty && !_isFocused;

    return Container(
      height: 36,
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        boxShadow: const [
          BoxShadow(
            color: Color(0x14000000),
            blurRadius: 8,
            offset: Offset(0, 3),
          ),
        ],
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        alignment: Alignment.centerLeft,
        children: [
          if (showAnimatedHint)
            Positioned(
              left: 46,
              right: 16,
              top: 0,
              bottom: 0,
              child: IgnorePointer(
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: AnimatedSwitcher(
                    duration: const Duration(milliseconds: 420),
                    transitionBuilder:
                        (Widget child, Animation<double> animation) {
                      final inTween = Tween<Offset>(
                        begin: const Offset(0.0, 0.95),
                        end: Offset.zero,
                      );
                      return ClipRect(
                        child: SlideTransition(
                          position: inTween.animate(
                            CurvedAnimation(
                              parent: animation,
                              curve: Curves.easeOutCubic,
                            ),
                          ),
                          child: FadeTransition(
                            opacity: animation,
                            child: child,
                          ),
                        ),
                      );
                    },
                    child: SizedBox(
                      key: ValueKey<int>(_hintIndex),
                      width: double.infinity,
                      child: Text(
                        _hints[_hintIndex],
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Color(0xFF64748B),
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          TextField(
            controller: widget.controller,
            focusNode: _focusNode,
            onChanged: (v) => widget.onQueryChanged(v.trim().toLowerCase()),
            decoration: InputDecoration(
              hintText: showAnimatedHint
                  ? ''
                  : 'Search milk, vegetables, rice, snacks...',
              hintStyle: const TextStyle(
                color: Color(0xFF64748B),
                fontSize: 12.5,
              ),
              prefixIcon: const Icon(
                Icons.search_rounded,
                color: Color(0xFF00875A),
              ),
              suffixIcon: widget.searchQuery.isNotEmpty
                  ? IconButton(
                      icon: const Icon(
                        Icons.cancel_rounded,
                        size: 18,
                        color: Colors.grey,
                      ),
                      onPressed: () {
                        widget.controller.clear();
                        widget.onQueryChanged('');
                      },
                    )
                  : null,
              border: InputBorder.none,
              contentPadding: const EdgeInsets.symmetric(vertical: 11),
            ),
          ),
        ],
      ),
    );
  }
}

class _StickySearchAndCategoriesDelegate extends SliverPersistentHeaderDelegate {
  final double height;
  final Widget child;

  const _StickySearchAndCategoriesDelegate({
    required this.height,
    required this.child,
  });

  @override
  double get minExtent => height;

  @override
  double get maxExtent => height;

  @override
  Widget build(BuildContext context, double shrinkOffset, bool overlapsContent) {
    return SizedBox(height: height, child: child);
  }

  @override
  bool shouldRebuild(covariant _StickySearchAndCategoriesDelegate oldDelegate) {
    return oldDelegate.height != height || oldDelegate.child != child;
  }
}

import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart';
import 'package:provider/provider.dart';

import '../models/cart_item_model.dart';
import '../providers/cart_provider.dart';
import '../services/app_preload_cache.dart';
import '../services/order_sound_service.dart';
import '../widgets/checkout/checkout_promo_and_bill_widgets.dart';
import 'order_success_screen.dart';
import 'upi_payment_screen.dart';

class CheckoutScreen extends StatefulWidget {
  final String? selectedAddress;
  final double? customerLat;
  final double? customerLng;

  const CheckoutScreen({
    super.key,
    this.selectedAddress,
    this.customerLat,
    this.customerLng,
  });

  @override
  State<CheckoutScreen> createState() => _CheckoutScreenState();
}

class _CheckoutScreenState extends State<CheckoutScreen> {
  String _selectedPaymentMethod = 'COD';
  bool _isPlacingOrder = false;
  CouponOffer? _appliedCoupon;
  double _cfgDeliveryFee = 25.0;
  double _cfgFreeThreshold = 199.0;
  double _cfgHandlingFee = 5.0;
  double _cfgSurgeFee = 0.0;

  double? _resolvedLat;
  double? _resolvedLng;

  // Prefetched merchant metadata so Place Order submits with 1 single write
  String _prefetchedMerchantId = '';
  String _prefetchedStoreName = '';
  GeoPoint? _prefetchedStoreGeoPoint;
  bool _merchantPrefetched = false;

  final TextEditingController _instructionController = TextEditingController();
  final ScrollController _scrollController =
      ScrollController(keepScrollOffset: true);

  @override
  void initState() {
    super.initState();
    _resolvedLat = widget.customerLat ?? AppPreloadCache.lat;
    _resolvedLng = widget.customerLng ?? AppPreloadCache.lng;
    _ensureLiveCustomerCoordinates();
    _loadLivePricingConfig();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _prefetchMerchantForCart();
    });
  }

  Future<void> _loadLivePricingConfig() async {
    try {
      final doc = await FirebaseFirestore.instance.collection('app_settings').doc('pricing').get();
      if (!doc.exists || !mounted) return;
      final d = doc.data() ?? {};
      final bool surgeOn = d['isSurgeActive'] == true;
      setState(() {
        _cfgDeliveryFee = (d['deliveryFee'] is num) ? (d['deliveryFee'] as num).toDouble() : 25.0;
        _cfgFreeThreshold = (d['freeDeliveryThreshold'] is num) ? (d['freeDeliveryThreshold'] as num).toDouble() : 199.0;
        _cfgHandlingFee = (d['handlingFee'] is num) ? (d['handlingFee'] as num).toDouble() : 5.0;
        _cfgSurgeFee = surgeOn && (d['surgeFee'] is num) ? (d['surgeFee'] as num).toDouble() : 0.0;
      });
    } catch (_) {}
  }

  Future<void> _prefetchMerchantForCart() async {
    try {
      final cart = Provider.of<CartProvider>(context, listen: false);
      if (cart.items.isEmpty) return;

      final String rawId = cart.items.values.first.id;
      final String baseProductId =
          rawId.contains('__') ? rawId.split('__').first : rawId;

      String merchantId = '';
      String storeName = '';

      // 1. Instant lookup from AppPreloadCache.products (zero network delay!)
      for (final doc in AppPreloadCache.products) {
        if (doc.id == baseProductId || doc.id == rawId) {
          final pData = doc.data() as Map<String, dynamic>?;
          if (pData != null) {
            merchantId = (pData['merchantId'] ??
                    pData['merchantUid'] ??
                    pData['vendorId'] ??
                    '')
                .toString();
            storeName =
                (pData['storeName'] ?? pData['shopName'] ?? '').toString();
          }
          break;
        }
      }

      // 2. Fallback Firestore read only if not found in cache
      if (merchantId.isEmpty) {
        final productDoc = await FirebaseFirestore.instance
            .collection('products')
            .doc(baseProductId)
            .get()
            .timeout(const Duration(seconds: 3));
        if (productDoc.exists && productDoc.data() != null) {
          final pData = productDoc.data()!;
          merchantId = (pData['merchantId'] ??
                  pData['merchantUid'] ??
                  pData['vendorId'] ??
                  '')
              .toString();
          if (storeName.isEmpty) {
            storeName =
                (pData['storeName'] ?? pData['shopName'] ?? '').toString();
          }
        }
      }

      GeoPoint? storeGeo;
      if (merchantId.isNotEmpty) {
        final merchantDoc = await FirebaseFirestore.instance
            .collection('merchants')
            .doc(merchantId)
            .get()
            .timeout(const Duration(seconds: 3));
        if (merchantDoc.exists && merchantDoc.data() != null) {
          final mData = merchantDoc.data()!;
          if (storeName.isEmpty) {
            storeName = (mData['storeName'] ??
                    mData['shopName'] ??
                    mData['name'] ??
                    mData['businessName'] ??
                    '')
                .toString();
          }
          final dynamic rawStoreLoc = mData['storeLocation'] ??
              mData['location'] ??
              mData['merchantLocation'];
          if (rawStoreLoc is GeoPoint) {
            storeGeo = rawStoreLoc;
          } else if ((mData['storeLat'] ?? mData['latitude']) is num &&
              (mData['storeLng'] ?? mData['longitude']) is num) {
            storeGeo = GeoPoint(
              ((mData['storeLat'] ?? mData['latitude']) as num).toDouble(),
              ((mData['storeLng'] ?? mData['longitude']) as num).toDouble(),
            );
          }
        }
      }

      _prefetchedMerchantId = merchantId;
      _prefetchedStoreName = storeName;
      _prefetchedStoreGeoPoint = storeGeo;
      _merchantPrefetched = true;
    } catch (_) {}
  }

  Future<void> _ensureLiveCustomerCoordinates() async {
    try {
      bool serviceEnabled = await Geolocator.isLocationServiceEnabled();
      if (!serviceEnabled) return;

      LocationPermission permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }
      if (permission == LocationPermission.denied ||
          permission == LocationPermission.deniedForever) {
        return;
      }

      final Position pos = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          timeLimit: Duration(seconds: 5),
        ),
      );

      if (mounted) {
        setState(() {
          _resolvedLat = pos.latitude;
          _resolvedLng = pos.longitude;
        });
      }
    } catch (_) {}
  }

  @override
  void dispose() {
    _instructionController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _handleBackNavigation() {
    if (_isPlacingOrder) return;

    if (Navigator.canPop(context)) {
      Navigator.pop(context);
    } else {
      Navigator.pushNamedAndRemoveUntil(
        context,
        '/home',
        (route) => false,
      );
    }
  }

  String _generateNumericOrderId() {
    final random = Random();
    int number = 100000 + random.nextInt(900000);
    return number.toString();
  }

  Widget _buildProductImage(String? imageStr) {
    if (imageStr == null || imageStr.trim().isEmpty) {
      return Icon(
        Icons.shopping_bag_outlined,
        size: 24,
        color: Colors.green.shade400,
      );
    }

    if (!imageStr.startsWith('http://') && !imageStr.startsWith('https://')) {
      try {
        final cleanBase64 =
            imageStr.contains(',') ? imageStr.split(',').last : imageStr;
        final bytes = base64Decode(cleanBase64.trim());
        return Image.memory(
          bytes,
          fit: BoxFit.cover,
          gaplessPlayback: true,
          errorBuilder: (context, error, stackTrace) => Icon(
            Icons.shopping_bag_outlined,
            size: 24,
            color: Colors.green.shade400,
          ),
        );
      } catch (_) {
        return Icon(
          Icons.shopping_bag_outlined,
          size: 24,
          color: Colors.green.shade400,
        );
      }
    }

    return Image.network(
      imageStr,
      fit: BoxFit.contain,
      gaplessPlayback: true,
      errorBuilder: (context, error, stackTrace) => Icon(
        Icons.shopping_bag_outlined,
        size: 24,
        color: Colors.green.shade400,
      ),
    );
  }

  Future<void> _handleCheckoutAction(
    CartProvider cartProvider,
    double grandTotal,
  ) async {
    if (cartProvider.items.isEmpty) return;

    if (_selectedPaymentMethod == 'UPI') {
      final result = await Navigator.of(context).push<UpiPaymentResult>(
        MaterialPageRoute(
          builder: (_) => UpiPaymentScreen(
            amount: grandTotal,
            itemCount: cartProvider.itemCount,
          ),
        ),
      );
      if (!mounted || result == null) return;

      if (result.switchToCod) {
        setState(() => _selectedPaymentMethod = 'COD');
        await _placeOrder(cartProvider, overridePaymentMethod: 'COD');
        return;
      }

      if (result.utrNumber.isNotEmpty) {
        await _placeOrder(
          cartProvider,
          overridePaymentMethod: 'UPI',
          utrNumber: result.utrNumber,
        );
      }
      return;
    }

    await _placeOrder(cartProvider);
  }

  Future<void> _placeOrder(
    CartProvider cartProvider, {
    String? overridePaymentMethod,
    String utrNumber = '',
  }) async {
    if (cartProvider.items.isEmpty) return;

    final User? currentUser = FirebaseAuth.instance.currentUser;
    if (currentUser == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('దయచేసి ఆర్డర్ చేయడానికి ముందు లాగిన్ అవ్వండి.'),
          backgroundColor: Colors.red,
        ),
      );
      return;
    }

    setState(() => _isPlacingOrder = true);

    try {
      // Use live coordinates already fetched (never block Place Order on GPS)
      final double finalLat =
          _resolvedLat ?? widget.customerLat ?? AppPreloadCache.lat ?? 14.4426;
      final double finalLng =
          _resolvedLng ?? widget.customerLng ?? AppPreloadCache.lng ?? 79.9865;
      final GeoPoint customerGeoPoint = GeoPoint(finalLat, finalLng);
      final String googleMapsPinUrl =
          'https://www.google.com/maps/dir/?api=1&destination=$finalLat,$finalLng';

      final double itemTotal = cartProvider.totalAmount;
      final double discountAmount = _appliedCoupon != null
          ? _appliedCoupon!.calculateDiscount(itemTotal)
          : 0.0;
      final double deliveryFee = (itemTotal >= _cfgFreeThreshold ? 0.0 : _cfgDeliveryFee) + _cfgSurgeFee;
      final double handlingFee = _cfgHandlingFee;
      final double grandTotal =
          (itemTotal - discountAmount + deliveryFee + handlingFee)
              .clamp(0.0, double.infinity);

      final String numericOrderId = _generateNumericOrderId();
      final String deliveryOtp = (1000 + Random().nextInt(9000)).toString();

      if (!_merchantPrefetched && cartProvider.items.isNotEmpty) {
        await _prefetchMerchantForCart()
            .timeout(const Duration(milliseconds: 2200), onTimeout: () {});
      }
      final String extractedMerchantId = _prefetchedMerchantId;
      final String extractedStoreName = _prefetchedStoreName;
      final GeoPoint? storeGeoPoint = _prefetchedStoreGeoPoint;

      final orderItems = cartProvider.items.values.map((item) {
        return {
          'id': item.id,
          'name': item.name,
          'price': item.price,
          'originalAddedPrice': item.originalAddedPrice,
          'quantity': item.quantity,
          'unit': item.unit,
          'imageUrl': item.imageUrl,
          'totalPrice': item.price * item.quantity,
        };
      }).toList();

      final String finalAddress = (widget.selectedAddress != null &&
              widget.selectedAddress!.trim().isNotEmpty)
          ? widget.selectedAddress!.trim()
          : 'Standard Doorstep Delivery ($finalLat, $finalLng)';

      // Fire-and-forget customer profile update so Place Order isn't blocked
      unawaited(
        FirebaseFirestore.instance
            .collection('customers')
            .doc(currentUser.uid)
            .set({
          'address': finalAddress,
          'customerLocation': customerGeoPoint,
          'latitude': finalLat,
          'longitude': finalLng,
          'customerLat': finalLat,
          'customerLng': finalLng,
          'googleMapsUrl': googleMapsPinUrl,
          'lastOrderAt': FieldValue.serverTimestamp(),
        }, SetOptions(merge: true)).catchError((_) {}),
      );

      await FirebaseFirestore.instance
          .collection('orders')
          .doc(numericOrderId)
          .set({
        'orderId': numericOrderId,
        'deliveryOtp': deliveryOtp,
        'userId': currentUser.uid,
        'userPhone': currentUser.phoneNumber ?? '',
        'merchantId': extractedMerchantId,
        'storeName': extractedStoreName,
        if (storeGeoPoint != null) 'storeLocation': storeGeoPoint,
        if (storeGeoPoint != null) 'merchantLocation': storeGeoPoint,
        if (storeGeoPoint != null) 'storeLat': storeGeoPoint.latitude,
        if (storeGeoPoint != null) 'storeLng': storeGeoPoint.longitude,
        'customerLocation': customerGeoPoint,
        'customerLat': finalLat,
        'customerLng': finalLng,
        'latitude': finalLat,
        'longitude': finalLng,
        'deliveryLocation': {
          'latitude': finalLat,
          'longitude': finalLng,
          'lat': finalLat,
          'lng': finalLng,
          'address': finalAddress,
        },
        'customerGoogleMapsUrl': googleMapsPinUrl,
        'items': orderItems,
        'itemTotal': itemTotal,
        'couponCode': _appliedCoupon?.code ?? '',
        'discountAmount': discountAmount,
        'deliveryFee': deliveryFee,
        'handlingFee': handlingFee,
        'grandTotal': grandTotal,
        'deliveryAddress': finalAddress,
        'paymentMethod': overridePaymentMethod ?? _selectedPaymentMethod,
        'paymentStatus':
            (overridePaymentMethod ?? _selectedPaymentMethod) == 'COD'
                ? 'Pending'
                : 'Verification Pending',
        if ((overridePaymentMethod ?? _selectedPaymentMethod) == 'UPI' &&
            utrNumber.isNotEmpty)
          'utrNumber': utrNumber,
        'orderStatus': 'Placed',
        'status': 'Placed',
        'currentStatus': 'Placed',
        'deliveryInstructions': _instructionController.text.trim(),
        'createdAt': FieldValue.serverTimestamp(),
        'updatedAt': FieldValue.serverTimestamp(),
        'trackingHistory': [
          {
            'status': 'Placed',
            'title': 'Order Placed Successfully',
            'timestamp': DateTime.now().toIso8601String(),
            'updatedBy': 'Customer',
          }
        ],
      });

      unawaited(OrderSoundService.playOrderPlacedSound().catchError((_) {}));

      cartProvider.clearCart();

      if (!mounted) return;

      setState(() {
        _isPlacingOrder = false;
        _appliedCoupon = null;
      });
      Navigator.of(context).pushReplacement(
        MaterialPageRoute(
          builder: (_) => OrderSuccessScreen(
            orderId: numericOrderId,
            deliveryOtp: deliveryOtp,
            lat: finalLat,
            lng: finalLng,
          ),
        ),
      );
    } catch (e) {
      setState(() => _isPlacingOrder = false);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('ఆర్డర్ ప్లేస్ చేయడంలో లోపం: $e'),
            backgroundColor: Colors.red,
          ),
        );
      }
    }
  }

  Widget _buildPriceChangeNoticeBanner(List<CartItem> changedItems) {
    if (changedItems.isEmpty) return const SizedBox.shrink();

    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFFFFFBEB),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFFFDE68A), width: 1.4),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(
                Icons.price_change_rounded,
                color: Color(0xFFD97706),
                size: 20,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Live Price Update (${changedItems.length} ${changedItems.length == 1 ? 'item' : 'items'} updated)',
                  style: const TextStyle(
                    fontWeight: FontWeight.w900,
                    fontSize: 13,
                    color: Color(0xFF92400E),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          const Text(
            'మీరు కార్ట్‌లో యాడ్ చేసినప్పటి నుండి ఈ ప్రొడక్ట్స్ ధరలు మారాయి. ప్రస్తుత లైవ్ ధరలు క్రింద అప్‌డేట్ చేయబడ్డాయి:',
            style: TextStyle(
              fontSize: 11.5,
              color: Color(0xFF78350F),
              fontWeight: FontWeight.w500,
            ),
          ),
          const SizedBox(height: 6),
          ...changedItems.map((item) {
            final bool isDrop = item.price < item.originalAddedPrice;
            return Padding(
              padding: const EdgeInsets.only(top: 3),
              child: Row(
                children: [
                  Icon(
                    isDrop
                        ? Icons.trending_down_rounded
                        : Icons.trending_up_rounded,
                    size: 14,
                    color: isDrop
                        ? const Color(0xFF16A34A)
                        : const Color(0xFFDC2626),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      item.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                        color: Color(0xFF1E293B),
                      ),
                    ),
                  ),
                  Text(
                    '₹${item.originalAddedPrice.toStringAsFixed(0)}',
                    style: const TextStyle(
                      fontSize: 11,
                      color: Color(0xFF94A3B8),
                      decoration: TextDecoration.lineThrough,
                    ),
                  ),
                  const SizedBox(width: 4),
                  const Icon(
                    Icons.arrow_forward_rounded,
                    size: 11,
                    color: Color(0xFF64748B),
                  ),
                  const SizedBox(width: 4),
                  Text(
                    '₹${item.price.toStringAsFixed(0)}',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w900,
                      color: isDrop
                          ? const Color(0xFF16A34A)
                          : const Color(0xFFDC2626),
                    ),
                  ),
                ],
              ),
            );
          }),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final String displayAddress =
        (widget.selectedAddress != null && widget.selectedAddress!.isNotEmpty)
            ? widget.selectedAddress!
            : 'దయచేసి అడ్రస్‌ని ఎంచుకోండి';

    final double? activeLat = _resolvedLat ?? widget.customerLat;
    final double? activeLng = _resolvedLng ?? widget.customerLng;

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) {
        if (didPop) return;
        _handleBackNavigation();
      },
      child: Scaffold(
        backgroundColor: const Color(0xFFF8FAFC),
        appBar: AppBar(
          title: const Text(
            'Checkout & Bill',
            style: TextStyle(
              color: Color(0xFF0F172A),
              fontSize: 18,
              fontWeight: FontWeight.bold,
            ),
          ),
          backgroundColor: Colors.white,
          elevation: 0.5,
          leading: IconButton(
            icon: const Icon(Icons.arrow_back, color: Color(0xFF0F172A)),
            tooltip: 'Back',
            onPressed: _handleBackNavigation,
          ),
        ),
        body: Consumer<CartProvider>(
          builder: (context, cartProvider, child) {
            if (cartProvider.items.isEmpty) {
              return _buildEmptyCartView();
            }

            final cartItems = cartProvider.items.values.toList();
            final changedItems = cartProvider.priceChangedItems;
            final double itemTotal = cartProvider.totalAmount;
            final double discountAmount = _appliedCoupon != null
                ? _appliedCoupon!.calculateDiscount(itemTotal)
                : 0.0;
            final double deliveryFee =
                itemTotal == 0 ? 0.0 : ((itemTotal >= _cfgFreeThreshold ? 0.0 : _cfgDeliveryFee) + _cfgSurgeFee);
            final double handlingFee = itemTotal > 0 ? _cfgHandlingFee : 0.0;
            final double grandTotal =
                (itemTotal - discountAmount + deliveryFee + handlingFee)
                    .clamp(0.0, double.infinity);

            final double totalSavings = discountAmount +
                (deliveryFee == 0 && itemTotal > 0 ? _cfgDeliveryFee : 0.0);

            return SingleChildScrollView(
              controller: _scrollController,
              padding: const EdgeInsets.all(16),
              child: Column(
                key: const ValueKey('checkout_column'),
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _buildPriceChangeNoticeBanner(changedItems),
                  CheckoutFreeDeliveryBanner(itemTotal: itemTotal),
                  const SizedBox(height: 14),
                  _buildSectionCard(
                    title: 'Delivery Address & Live GPS Pin',
                    icon: Icons.location_on_rounded,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          displayAddress,
                          style: const TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w600,
                            color: Color(0xFF1E293B),
                          ),
                        ),
                        const SizedBox(height: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 6,
                          ),
                          decoration: BoxDecoration(
                            color: const Color(0xFFF0FDF4),
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(color: const Color(0xFFBBF7D0)),
                          ),
                          child: Row(
                            children: [
                              const Icon(
                                Icons.gps_fixed_rounded,
                                size: 15,
                                color: Color(0xFF00875A),
                              ),
                              const SizedBox(width: 6),
                              Expanded(
                                child: Text(
                                  activeLat != null && activeLng != null
                                      ? 'Live GPS Locked (${activeLat.toStringAsFixed(4)}, ${activeLng.toStringAsFixed(4)}) • Shared with Delivery Partner'
                                      : 'Capturing live GPS coordinates for Delivery Partner...',
                                  style: const TextStyle(
                                    fontSize: 11.5,
                                    color: Color(0xFF15803D),
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 14),
                  _buildSectionCard(
                    title: 'Order Summary (${cartItems.length} Items)',
                    icon: Icons.shopping_bag_outlined,
                    trailing: TextButton(
                      onPressed: () => cartProvider.clearCart(),
                      style: TextButton.styleFrom(
                        padding: EdgeInsets.zero,
                        minimumSize: Size.zero,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      child: const Text(
                        'Clear All',
                        style: TextStyle(
                          fontSize: 11.5,
                          color: Color(0xFFDC2626),
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                    child: ListView.separated(
                      key: const PageStorageKey('cart_items_list'),
                      shrinkWrap: true,
                      physics: const NeverScrollableScrollPhysics(),
                      itemCount: cartItems.length,
                      separatorBuilder: (context, index) =>
                          const Divider(height: 16),
                      itemBuilder: (context, index) {
                        final item = cartItems[index];
                        final bool priceChanged = item.hasPriceChanged;
                        final bool isPriceDrop =
                            item.price < item.originalAddedPrice;

                        return Row(
                          key: ValueKey(item.id),
                          children: [
                            Container(
                              width: 48,
                              height: 48,
                              decoration: BoxDecoration(
                                color: const Color(0xFFF8FAFC),
                                borderRadius: BorderRadius.circular(8),
                                border: Border.all(
                                  color: const Color(0xFFE2E8F0),
                                ),
                              ),
                              child: ClipRRect(
                                borderRadius: BorderRadius.circular(8),
                                child: _buildProductImage(item.imageUrl),
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    item.name,
                                    style: const TextStyle(
                                      fontWeight: FontWeight.bold,
                                      fontSize: 13.5,
                                      color: Color(0xFF1E293B),
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  if (!priceChanged)
                                    Text(
                                      '${item.unit} • ₹${item.price.toStringAsFixed(0)}',
                                      style: const TextStyle(
                                        fontSize: 11,
                                        color: Color(0xFF64748B),
                                      ),
                                    )
                                  else
                                    Wrap(
                                      crossAxisAlignment:
                                          WrapCrossAlignment.center,
                                      spacing: 5,
                                      children: [
                                        Text(
                                          '${item.unit} •',
                                          style: const TextStyle(
                                            fontSize: 11,
                                            color: Color(0xFF64748B),
                                          ),
                                        ),
                                        Text(
                                          '₹${item.originalAddedPrice.toStringAsFixed(0)}',
                                          style: const TextStyle(
                                            fontSize: 11,
                                            color: Color(0xFF94A3B8),
                                            decoration:
                                                TextDecoration.lineThrough,
                                          ),
                                        ),
                                        Text(
                                          '₹${item.price.toStringAsFixed(0)}',
                                          style: TextStyle(
                                            fontSize: 11.5,
                                            fontWeight: FontWeight.w900,
                                            color: isPriceDrop
                                                ? const Color(0xFF16A34A)
                                                : const Color(0xFFD97706),
                                          ),
                                        ),
                                        Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 5,
                                            vertical: 1,
                                          ),
                                          decoration: BoxDecoration(
                                            color: isPriceDrop
                                                ? const Color(0xFFDCFCE7)
                                                : const Color(0xFFFEF3C7),
                                            borderRadius:
                                                BorderRadius.circular(4),
                                          ),
                                          child: Text(
                                            isPriceDrop
                                                ? 'Price Dropped'
                                                : 'Updated Price',
                                            style: TextStyle(
                                              fontSize: 9,
                                              fontWeight: FontWeight.bold,
                                              color: isPriceDrop
                                                  ? const Color(0xFF15803D)
                                                  : const Color(0xFFB45309),
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                ],
                              ),
                            ),
                            Container(
                              height: 32,
                              decoration: BoxDecoration(
                                color: const Color(0x1A00875A),
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  InkWell(
                                    onTap: () =>
                                        cartProvider.removeSingleItem(item.id),
                                    child: const Padding(
                                      padding: EdgeInsets.symmetric(
                                        horizontal: 10,
                                        vertical: 6,
                                      ),
                                      child: Icon(
                                        Icons.remove,
                                        size: 16,
                                        color: Color(0xFF00875A),
                                      ),
                                    ),
                                  ),
                                  Text(
                                    '${item.quantity}',
                                    style: const TextStyle(
                                      fontWeight: FontWeight.bold,
                                      fontSize: 13,
                                      color: Color(0xFF00875A),
                                    ),
                                  ),
                                  InkWell(
                                    onTap: () => cartProvider.addItem(
                                      id: item.id,
                                      name: item.name,
                                      price: item.price,
                                      unit: item.unit,
                                      imageUrl: item.imageUrl,
                                    ),
                                    child: const Padding(
                                      padding: EdgeInsets.symmetric(
                                        horizontal: 10,
                                        vertical: 6,
                                      ),
                                      child: Icon(
                                        Icons.add,
                                        size: 16,
                                        color: Color(0xFF00875A),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 12),
                            Text(
                              '₹${(item.price * item.quantity).toStringAsFixed(0)}',
                              style: const TextStyle(
                                fontWeight: FontWeight.bold,
                                fontSize: 14,
                                color: Color(0xFF0F172A),
                              ),
                            ),
                          ],
                        );
                      },
                    ),
                  ),
                  const SizedBox(height: 14),
                  CheckoutCouponSectionCard(
                    itemTotal: itemTotal,
                    appliedCoupon: _appliedCoupon,
                    onCouponChanged: (coupon) {
                      setState(() => _appliedCoupon = coupon);
                    },
                  ),
                  const SizedBox(height: 14),
                  _buildSectionCard(
                    title: 'Delivery Instructions (Optional)',
                    icon: Icons.note_alt_outlined,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        CheckoutInstructionQuickChips(
                          controller: _instructionController,
                          onChanged: () => setState(() {}),
                        ),
                        const SizedBox(height: 8),
                        TextField(
                          controller: _instructionController,
                          decoration: const InputDecoration(
                            hintText:
                                'Add custom note for delivery partner...',
                            hintStyle:
                                TextStyle(fontSize: 12, color: Colors.grey),
                            border: InputBorder.none,
                            isDense: true,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 14),
                  _buildSectionCard(
                    title: 'Payment Method',
                    icon: Icons.payment_rounded,
                    child: Column(
                      children: [
                        RadioListTile<String>(
                          value: 'COD',
                          groupValue: _selectedPaymentMethod,
                          activeColor: const Color(0xFF00875A),
                          contentPadding: EdgeInsets.zero,
                          title: const Text(
                            'Cash on Delivery / Pay on Delivery',
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          secondary:
                              const Icon(Icons.money, color: Colors.green),
                          onChanged: (val) {
                            if (val != null) {
                              setState(() => _selectedPaymentMethod = val);
                            }
                          },
                        ),
                        RadioListTile<String>(
                          value: 'UPI',
                          groupValue: _selectedPaymentMethod,
                          activeColor: const Color(0xFF00875A),
                          contentPadding: EdgeInsets.zero,
                          title: const Text(
                            'UPI / GooglePay / PhonePe',
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          secondary: const Icon(
                            Icons.qr_code_scanner,
                            color: Colors.deepPurple,
                          ),
                          onChanged: (val) {
                            if (val != null) {
                              setState(() => _selectedPaymentMethod = val);
                            }
                          },
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 14),
                  StreamBuilder<QuerySnapshot>(
                    stream: FirebaseFirestore.instance
                        .collection('products')
                        .where('isApproved', isEqualTo: true)
                        .limit(40)
                        .snapshots(),
                    builder: (pCtx, pSnap) {
                      if (!pSnap.hasData) return const SizedBox.shrink();
                      final inCartIds = cartProvider.items.keys.toSet();
                      final suggestions = pSnap.data!.docs.where((d) {
                        if (inCartIds.contains(d.id)) return false;
                        final pd = d.data() as Map<String, dynamic>;
                        final stock = ((pd['stock'] ?? 1) as num).toInt();
                        if (stock <= 0) return false;
                        final cat = (pd['category'] ?? '').toString().toLowerCase();
                        final price = ((pd['price'] ?? 0) as num).toDouble();
                        return price > 0 &&
                            (cat.contains('drink') ||
                                cat.contains('curr') ||
                                cat.contains('snack') ||
                                cat.contains('beverage') ||
                                price <= 60);
                      }).take(5).toList();
                      if (suggestions.isEmpty) return const SizedBox.shrink();

                      return _buildSectionCard(
                        title: 'Pair With Your Order',
                        icon: Icons.add_shopping_cart_rounded,
                        child: SizedBox(
                          height: 82,
                          child: ListView.separated(
                            scrollDirection: Axis.horizontal,
                            itemCount: suggestions.length,
                            separatorBuilder: (_, _) => const SizedBox(width: 8),
                            itemBuilder: (_, idx) {
                              final sd = suggestions[idx];
                              final pd = sd.data() as Map<String, dynamic>;
                              final sName = (pd['name'] ?? pd['title'] ?? 'Item').toString();
                              final sPrice = ((pd['price'] ?? 0) as num).toDouble();
                              final sUnit = (pd['unit'] ?? pd['weight'] ?? '1 pack').toString();
                              final sImg = (pd['imageUrl'] ?? pd['imageBase64'] ?? pd['image'] ?? '').toString();
                              return Container(
                                width: 170,
                                padding: const EdgeInsets.all(8),
                                decoration: BoxDecoration(
                                  color: const Color(0xFFF8FAFC),
                                  borderRadius: BorderRadius.circular(10),
                                  border: Border.all(color: const Color(0xFFE2E8F0)),
                                ),
                                child: Row(
                                  children: [
                                    ClipRRect(
                                      borderRadius: BorderRadius.circular(8),
                                      child: SizedBox(
                                        width: 48,
                                        height: 48,
                                        child: _buildProductImage(sImg),
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: Column(
                                        mainAxisAlignment: MainAxisAlignment.center,
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            sName,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800, color: Color(0xFF0F172A)),
                                          ),
                                          const SizedBox(height: 2),
                                          Row(
                                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                            children: [
                                              Text(
                                                '₹${sPrice.toStringAsFixed(0)}',
                                                style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w900, color: Color(0xFF047857)),
                                              ),
                                              InkWell(
                                                onTap: () {
                                                  cartProvider.addItem(
                                                    id: sd.id,
                                                    name: sName,
                                                    price: sPrice,
                                                    unit: sUnit,
                                                    imageUrl: sImg,
                                                  );
                                                },
                                                child: Container(
                                                  padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                                                  decoration: BoxDecoration(
                                                    color: const Color(0xFFECFDF5),
                                                    borderRadius: BorderRadius.circular(6),
                                                    border: Border.all(color: const Color(0xFF00875A)),
                                                  ),
                                                  child: const Text(
                                                    '+ ADD',
                                                    style: TextStyle(fontSize: 9.5, fontWeight: FontWeight.w900, color: Color(0xFF047857)),
                                                  ),
                                                ),
                                              ),
                                            ],
                                          ),
                                        ],
                                      ),
                                    ),
                                  ],
                                ),
                              );
                            },
                          ),
                        ),
                      );
                    },
                  ),
                  const SizedBox(height: 14),
                  _buildSectionCard(
                    title: 'Bill Details',
                    icon: Icons.receipt_long_outlined,
                    child: Column(
                      children: [
                        _buildBillRow(
                          'Item Total',
                          '₹${itemTotal.toStringAsFixed(2)}',
                        ),
                        if (discountAmount > 0) ...[
                          const SizedBox(height: 8),
                          _buildBillRow(
                            'Coupon Discount (${_appliedCoupon?.code})',
                            '-₹${discountAmount.toStringAsFixed(2)}',
                            isFree: true,
                          ),
                        ],
                        const SizedBox(height: 8),
                        _buildBillRow(
                          'Delivery Charge (Free on ₹199+)',
                          deliveryFee == 0
                              ? 'FREE'
                              : '₹${deliveryFee.toStringAsFixed(2)}',
                          isFree: deliveryFee == 0,
                        ),
                        const SizedBox(height: 8),
                        _buildBillRow(
                          'Handling & Packaging Charge',
                          '₹${handlingFee.toStringAsFixed(2)}',
                        ),
                        const Divider(height: 20),
                        _buildBillRow(
                          'To Pay',
                          '₹${grandTotal.toStringAsFixed(2)}',
                          isBold: true,
                        ),
                        if (totalSavings > 0) ...[
                          const SizedBox(height: 10),
                          Container(
                            width: double.infinity,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 6,
                            ),
                            decoration: BoxDecoration(
                              color: const Color(0xFFF0FDF4),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text(
                              '🎉 You are saving ₹${totalSavings.toStringAsFixed(0)} on this order!',
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.bold,
                                color: Color(0xFF15803D),
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(height: 80),
                ],
              ),
            );
          },
        ),
        bottomNavigationBar: Consumer<CartProvider>(
          builder: (context, cartProvider, child) {
            if (cartProvider.items.isEmpty) return const SizedBox.shrink();

            final double itemTotal = cartProvider.totalAmount;
            final double discountAmount = _appliedCoupon != null
                ? _appliedCoupon!.calculateDiscount(itemTotal)
                : 0.0;
            final double deliveryFee =
                itemTotal == 0 ? 0.0 : ((itemTotal >= _cfgFreeThreshold ? 0.0 : _cfgDeliveryFee) + _cfgSurgeFee);
            final double handlingFee = itemTotal > 0 ? _cfgHandlingFee : 0.0;
            final double grandTotal =
                (itemTotal - discountAmount + deliveryFee + handlingFee)
                    .clamp(0.0, double.infinity);

            return Container(
              padding: const EdgeInsets.all(16),
              decoration: const BoxDecoration(
                color: Colors.white,
                boxShadow: [
                  BoxShadow(
                    color: Color(0x14000000),
                    blurRadius: 10,
                    offset: Offset(0, -4),
                  ),
                ],
              ),
              child: SafeArea(
                top: false,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'TOTAL PAYABLE',
                          style: TextStyle(
                            fontSize: 10,
                            color: Color(0xFF64748B),
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        Text(
                          '₹${grandTotal.toStringAsFixed(2)}',
                          style: const TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w900,
                            color: Color(0xFF00875A),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(width: 16),
                    Expanded(
                      child: SizedBox(
                        height: 48,
                        child: ElevatedButton(
                          style: ElevatedButton.styleFrom(
                            backgroundColor: const Color(0xFF00875A),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                          ),
                          onPressed: _isPlacingOrder
                              ? null
                              : () => _handleCheckoutAction(
                                    cartProvider,
                                    grandTotal,
                                  ),
                          child: _isPlacingOrder
                              ? const SizedBox(
                                  width: 24,
                                  height: 24,
                                  child: CircularProgressIndicator(
                                    color: Colors.white,
                                    strokeWidth: 2,
                                  ),
                                )
                              : Text(
                                  _selectedPaymentMethod == 'UPI'
                                      ? 'PROCEED TO UPI PAYMENT'
                                      : 'PLACE ORDER',
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontWeight: FontWeight.bold,
                                    fontSize: 14.5,
                                  ),
                                ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _buildEmptyCartView() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24.0),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              padding: const EdgeInsets.all(24),
              decoration: const BoxDecoration(
                color: Color(0x1400875A),
                shape: BoxShape.circle,
              ),
              child: const Icon(
                Icons.shopping_cart_outlined,
                size: 62,
                color: Color(0xFF00875A),
              ),
            ),
            const SizedBox(height: 16),
            const Text(
              'మీ కార్ట్ ఖాళీగా ఉంది (Your Cart is Empty)',
              style: TextStyle(
                fontSize: 16.5,
                fontWeight: FontWeight.bold,
                color: Color(0xFF0F172A),
              ),
            ),
            const SizedBox(height: 6),
            const Text(
              'Add fresh vegetables, fruits & daily groceries to get delivery in 15 mins!',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 12.5, color: Color(0xFF64748B)),
            ),
            const SizedBox(height: 18),
            ElevatedButton.icon(
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFF00875A),
                foregroundColor: Colors.white,
                padding:
                    const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
              onPressed: _handleBackNavigation,
              icon: const Icon(Icons.storefront_rounded, size: 18),
              label: const Text(
                'BROWSE PRODUCTS',
                style: TextStyle(fontWeight: FontWeight.bold),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSectionCard({
    required String title,
    required IconData icon,
    required Widget child,
    Widget? trailing,
  }) {
    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFFE2E8F0)),
      ),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Row(
                  children: [
                    Icon(icon, size: 18, color: const Color(0xFF00875A)),
                    const SizedBox(width: 8),
                    Text(
                      title,
                      style: const TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 14,
                        color: Color(0xFF0F172A),
                      ),
                    ),
                  ],
                ),
                if (trailing != null) trailing,
              ],
            ),
            const SizedBox(height: 10),
            Material(
              color: Colors.transparent,
              child: child,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildBillRow(
    String label,
    String value, {
    bool isFree = false,
    bool isBold = false,
  }) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Text(
          label,
          style: TextStyle(
            fontSize: isBold ? 15 : 13,
            fontWeight: isBold ? FontWeight.bold : FontWeight.normal,
            color: isBold ? const Color(0xFF0F172A) : const Color(0xFF475569),
          ),
        ),
        Text(
          value,
          style: TextStyle(
            fontSize: isBold ? 16 : 13,
            fontWeight: isBold ? FontWeight.w900 : FontWeight.w600,
            color: isFree
                ? const Color(0xFF16A34A)
                : (isBold ? const Color(0xFF00875A) : const Color(0xFF1E293B)),
          ),
        ),
      ],
    );
  }
}
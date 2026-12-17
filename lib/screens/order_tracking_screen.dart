import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../models/order_tracking_model.dart';
import '../widgets/order_tracking/live_tracking_map_card.dart';
import '../widgets/order_tracking/order_items_bill_card.dart';
import '../widgets/order_tracking/order_status_stepper_card.dart';
import '../widgets/order_tracking/order_timeline_card.dart';
import 'help_screen.dart';
import 'home_screen.dart';

class OrderTrackingScreen extends StatefulWidget {
  final String orderId;

  const OrderTrackingScreen({
    super.key,
    required this.orderId,
  });

  @override
  State<OrderTrackingScreen> createState() => _OrderTrackingScreenState();
}

class _OrderTrackingScreenState extends State<OrderTrackingScreen> {
  bool _isCancelling = false;
  Map<String, dynamic>? _merchantDocData;
  Map<String, dynamic>? _customerDocData;
  Map<String, dynamic>? _partnerDocData;
  String? _lastLoadedMerchantId;
  String? _lastLoadedPartnerId;
  String? _lastLoadedUserId;

  void _navigateToMyOrders(BuildContext context) {
    if (Navigator.canPop(context)) {
      Navigator.pop(context);
    } else {
      Navigator.pushReplacement(
        context,
        MaterialPageRoute(builder: (context) => const HomeScreen()),
      );
    }
  }

  Future<void> _makePhoneCall(String phoneNumber) async {
    final String cleanNumber = phoneNumber.replaceAll(RegExp(r'[^\d+]'), '');

    if (cleanNumber.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Phone number not available yet')),
        );
      }
      return;
    }

    final Uri launchUri = Uri(scheme: 'tel', path: cleanNumber);
    try {
      final launched = await launchUrl(launchUri, mode: LaunchMode.externalApplication);
      if (!launched && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not open dialer for $cleanNumber')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Error opening dialer: $e')),
        );
      }
    }
  }

  Future<void> _fetchMerchantAndCustomerDetails(
      String merchantId, String userId) async {
    if (merchantId.isNotEmpty && merchantId != _lastLoadedMerchantId) {
      _lastLoadedMerchantId = merchantId;
      try {
        final mDoc = await FirebaseFirestore.instance
            .collection('merchants')
            .doc(merchantId)
            .get();
        if (mDoc.exists && mounted) {
          setState(() {
            _merchantDocData = mDoc.data();
          });
        }
      } catch (_) {}
    }

    if (userId.isNotEmpty && userId != _lastLoadedUserId) {
      _lastLoadedUserId = userId;
      try {
        final cDoc = await FirebaseFirestore.instance
            .collection('customers')
            .doc(userId)
            .get();
        if (cDoc.exists && mounted) {
          setState(() {
            _customerDocData = cDoc.data();
          });
        }
      } catch (_) {}
    }
  }

  Future<void> _confirmAndCancelOrder() async {
    final TextEditingController reasonController = TextEditingController();
    String selectedReason = 'Ordered by mistake';
    final List<String> cancelReasons = [
      'Ordered by mistake',
      'Want to change items or address',
      'Delivery taking longer than expected',
      'Other reason',
    ];

    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          title: const Text(
            'Cancel Order?',
            style: TextStyle(fontWeight: FontWeight.bold, fontSize: 17),
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Are you sure you want to cancel this order?',
                style: TextStyle(fontSize: 13, color: Color(0xFF64748B)),
              ),
              const SizedBox(height: 12),
              ...cancelReasons.map((reason) {
                return RadioListTile<String>(
                  value: reason,
                  groupValue: selectedReason,
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  activeColor: const Color(0xFFDC2626),
                  title: Text(reason, style: const TextStyle(fontSize: 13)),
                  onChanged: (val) {
                    if (val != null) {
                      setDialogState(() => selectedReason = val);
                    }
                  },
                );
              }),
              if (selectedReason == 'Other reason') ...[
                const SizedBox(height: 8),
                TextField(
                  controller: reasonController,
                  decoration: InputDecoration(
                    hintText: 'Enter reason...',
                    isDense: true,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(8),
                    ),
                  ),
                ),
              ],
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('Keep Order'),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFFDC2626),
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(8)),
              ),
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('Confirm Cancel'),
            ),
          ],
        ),
      ),
    );

    if (confirmed != true || !mounted) return;

    final String finalReason = selectedReason == 'Other reason' &&
            reasonController.text.trim().isNotEmpty
        ? reasonController.text.trim()
        : selectedReason;

    setState(() => _isCancelling = true);
    try {
      await FirebaseFirestore.instance
          .collection('orders')
          .doc(widget.orderId)
          .update({
        'status': 'Cancelled',
        'orderStatus': 'Cancelled',
        'currentStatus': 'Cancelled',
        'cancelReason': finalReason,
        'cancelledBy': 'Customer',
        'updatedAt': FieldValue.serverTimestamp(),
        'trackingHistory': FieldValue.arrayUnion([
          {
            'status': 'Cancelled',
            'title': 'Order Cancelled by Customer ($finalReason)',
            'timestamp': DateTime.now().toIso8601String(),
            'updatedBy': 'Customer',
          }
        ]),
      });

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Order cancelled successfully'),
            backgroundColor: Color(0xFFDC2626),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Failed to cancel order: $e'),
            backgroundColor: Colors.red,
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isCancelling = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) {
        if (didPop) return;
        _navigateToMyOrders(context);
      },
      child: Scaffold(
        backgroundColor: const Color(0xFFF8FAFC),
        body: StreamBuilder<DocumentSnapshot>(
          stream: FirebaseFirestore.instance
              .collection('orders')
              .doc(widget.orderId)
              .snapshots(),
          builder: (context, snapshot) {
            if (snapshot.connectionState == ConnectionState.waiting) {
              return const Center(
                child: CircularProgressIndicator(color: Color(0xFF00875A)),
              );
            }

            if (!snapshot.hasData || !snapshot.data!.exists) {
              return SafeArea(
                child: Column(
                  children: [
                    Align(
                      alignment: Alignment.centerLeft,
                      child: IconButton(
                        icon: const Icon(Icons.arrow_back, color: Color(0xFF1E293B)),
                        onPressed: () => _navigateToMyOrders(context),
                      ),
                    ),
                    const Expanded(
                      child: Center(
                        child: Text(
                          'Order details not found',
                          style: TextStyle(
                            fontSize: 14,
                            color: Colors.grey,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              );
            }

            final data =
                snapshot.data!.data() as Map<String, dynamic>? ?? {};

            final String merchantId =
                (data['merchantId'] ?? '').toString().trim();
            final String userId = (data['userId'] ?? '').toString().trim();

            final String partnerId = (data['deliveryPartnerId'] ?? data['driverId'] ?? '').toString().trim();
            if (data['storeLocation'] == null ||
                data['customerLocation'] == null) {
              _fetchMerchantAndCustomerDetails(merchantId, userId);
            }
            if (partnerId.isNotEmpty && partnerId != _lastLoadedPartnerId) {
              _lastLoadedPartnerId = partnerId;
              FirebaseFirestore.instance.collection('delivery_partners').doc(partnerId).get().then((pDoc) {
                if (pDoc.exists && mounted) {
                  setState(() => _partnerDocData = pDoc.data());
                }
              }).catchError((_) {});
            }

            final model = OrderTrackingModel.fromFirestore(
              widget.orderId,
              data,
              merchantDocData: _merchantDocData,
              customerDocData: _customerDocData,
              partnerDocData: _partnerDocData,
            );

            // Cancelled orders keep clean classic scroll layout
            if (model.isCancelled) {
              return Column(
                children: [
                  AppBar(
                    leading: IconButton(
                      icon: const Icon(Icons.arrow_back, color: Color(0xFF1E293B)),
                      onPressed: () => _navigateToMyOrders(context),
                    ),
                    title: Text(
                      'Order #${widget.orderId}',
                      style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 17),
                    ),
                    backgroundColor: Colors.white,
                    foregroundColor: const Color(0xFF1E293B),
                    elevation: 0.5,
                  ),
                  Expanded(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.all(16),
                      physics: const BouncingScrollPhysics(),
                      child: Column(
                        children: [
                          OrderStatusStepperCard(
                            model: model,
                            onCancelTap: null,
                          ),
                          const SizedBox(height: 16),
                          OrderTimelineCard(
                            timeline: model.timeline,
                            isCancelled: true,
                          ),
                          const SizedBox(height: 16),
                          OrderItemsAndBillSection(model: model),
                        ],
                      ),
                    ),
                  ),
                ],
              );
            }

            final partnerName = model.fallbackPartnerName.isNotEmpty
                ? model.fallbackPartnerName
                : (_partnerDocData?['fullName'] ??
                        _partnerDocData?['name'] ??
                        'Assigning partner...')
                    .toString();
            final partnerPhone = model.fallbackPartnerPhone.isNotEmpty
                ? model.fallbackPartnerPhone
                : (_partnerDocData?['phone'] ??
                        _partnerDocData?['phoneNumber'] ??
                        '')
                    .toString();

            // Active order: Best E-Commerce 60% Full-Bleed Map + Draggable Bottom Sheet
            return Stack(
              children: [
                // 1. Full-bleed live map occupying the top ~64% above the sheet
                Positioned.fill(
                  child: LiveTrackingMapCard(
                    model: model,
                    onCallPartner: _makePhoneCall,
                    fullScreenMode: true,
                  ),
                ),

                // 2. Floating top bar (Back • Order #ID • Help)
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  child: SafeArea(
                    bottom: false,
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                      child: Row(
                        children: [
                          Material(
                            color: Colors.white,
                            elevation: 3,
                            shape: const CircleBorder(),
                            child: IconButton(
                              icon: const Icon(Icons.arrow_back_rounded, color: Color(0xFF0F172A), size: 21),
                              onPressed: () => _navigateToMyOrders(context),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Container(
                              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                              decoration: BoxDecoration(
                                color: Colors.white.withValues(alpha: 0.96),
                                borderRadius: BorderRadius.circular(999),
                                boxShadow: const [
                                  BoxShadow(color: Color(0x1F000000), blurRadius: 10, offset: Offset(0, 2)),
                                ],
                              ),
                              child: Row(
                                children: [
                                  Container(
                                    width: 8,
                                    height: 8,
                                    decoration: BoxDecoration(
                                      color: model.isDelivered ? const Color(0xFF16A34A) : const Color(0xFF00875A),
                                      shape: BoxShape.circle,
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      'Order #${widget.orderId}',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        fontSize: 13.5,
                                        fontWeight: FontWeight.w800,
                                        color: Color(0xFF0F172A),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Material(
                            color: Colors.white,
                            elevation: 3,
                            shape: const CircleBorder(),
                            child: IconButton(
                              tooltip: 'Help & Support',
                              icon: const Icon(Icons.support_agent_rounded, color: Color(0xFF00875A), size: 21),
                              onPressed: () {
                                Navigator.push(
                                  context,
                                  MaterialPageRoute(builder: (_) => const HelpScreen()),
                                );
                              },
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),

                // 3. Swiggy/Blinkit Draggable Bottom Sheet (25% min • 36% initial • 92% expanded)
                DraggableScrollableSheet(
                  initialChildSize: 0.36,
                  minChildSize: 0.25,
                  maxChildSize: 0.92,
                  snap: true,
                  snapSizes: const [0.25, 0.36, 0.92],
                  builder: (context, scrollController) {
                    return Container(
                      decoration: const BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
                        boxShadow: [
                          BoxShadow(
                            color: Color(0x26000000),
                            blurRadius: 18,
                            offset: Offset(0, -4),
                          ),
                        ],
                      ),
                      child: ListView(
                        controller: scrollController,
                        padding: const EdgeInsets.fromLTRB(16, 10, 16, 28),
                        physics: const BouncingScrollPhysics(),
                        children: [
                          // Drag handle
                          Center(
                            child: Container(
                              width: 42,
                              height: 4.5,
                              margin: const EdgeInsets.only(bottom: 12),
                              decoration: BoxDecoration(
                                color: const Color(0xFFCBD5E1),
                                borderRadius: BorderRadius.circular(999),
                              ),
                            ),
                          ),

                          // Compact Live ETA & OTP summary row (visible immediately above fold)
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.center,
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      model.isDelivered
                                          ? 'Order Delivered'
                                          : 'Arriving in ~${model.estimatedBikeMinutes} mins',
                                      style: TextStyle(
                                        fontSize: 18,
                                        fontWeight: FontWeight.w800,
                                        color: model.isDelivered
                                            ? const Color(0xFF15803D)
                                            : const Color(0xFF0F172A),
                                      ),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      model.etaSubtitle,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        fontSize: 12.5,
                                        fontWeight: FontWeight.w600,
                                        color: Color(0xFF64748B),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              if (!model.isDelivered && model.deliveryOtp.isNotEmpty)
                                Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                  decoration: BoxDecoration(
                                    color: const Color(0xFFECFDF5),
                                    borderRadius: BorderRadius.circular(10),
                                    border: Border.all(color: const Color(0xFFA7F3D0)),
                                  ),
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      const Text(
                                        'OTP',
                                        style: TextStyle(
                                          fontSize: 9,
                                          fontWeight: FontWeight.w800,
                                          color: Color(0xFF059669),
                                        ),
                                      ),
                                      Text(
                                        model.deliveryOtp,
                                        style: const TextStyle(
                                          fontSize: 15,
                                          fontWeight: FontWeight.w900,
                                          letterSpacing: 1.5,
                                          color: Color(0xFF065F46),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                            ],
                          ),

                          const SizedBox(height: 12),

                          // Compact Delivery Partner Bar with 1-tap Call button
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                            decoration: BoxDecoration(
                              color: const Color(0xFFF8FAFC),
                              borderRadius: BorderRadius.circular(14),
                              border: Border.all(color: const Color(0xFFE2E8F0)),
                            ),
                            child: Row(
                              children: [
                                Container(
                                  width: 40,
                                  height: 40,
                                  decoration: const BoxDecoration(
                                    color: Color(0xFFECFDF5),
                                    shape: BoxShape.circle,
                                  ),
                                  child: const Icon(
                                    Icons.delivery_dining_rounded,
                                    color: Color(0xFF00875A),
                                    size: 22,
                                  ),
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        partnerName,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          fontSize: 13.5,
                                          fontWeight: FontWeight.w800,
                                          color: Color(0xFF0F172A),
                                        ),
                                      ),
                                      Text(
                                        partnerPhone.isNotEmpty
                                            ? 'Delivery Partner • Verified'
                                            : 'Will call once picked up from store',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          fontSize: 11.5,
                                          color: Color(0xFF64748B),
                                          fontWeight: FontWeight.w500,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                if (partnerPhone.isNotEmpty)
                                  Material(
                                    color: const Color(0xFF00875A),
                                    borderRadius: BorderRadius.circular(10),
                                    child: InkWell(
                                      borderRadius: BorderRadius.circular(10),
                                      onTap: () => _makePhoneCall(partnerPhone),
                                      child: const Padding(
                                        padding: EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                                        child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            Icon(Icons.call_rounded, color: Colors.white, size: 15),
                                            SizedBox(width: 4),
                                            Text(
                                              'Call',
                                              style: TextStyle(
                                                color: Colors.white,
                                                fontSize: 12,
                                                fontWeight: FontWeight.w800,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ),

                          const SizedBox(height: 16),

                          // Full 5-Step Status Stepper & Cancel button
                          OrderStatusStepperCard(
                            model: model,
                            onCancelTap: _isCancelling ? null : _confirmAndCancelOrder,
                          ),
                          const SizedBox(height: 16),

                          // Real-time Timeline
                          OrderTimelineCard(
                            timeline: model.timeline,
                            isCancelled: model.isCancelled,
                          ),
                          const SizedBox(height: 16),

                          // Items Ordered, Bill Summary & Address
                          OrderItemsAndBillSection(model: model),
                        ],
                      ),
                    );
                  },
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}
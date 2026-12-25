import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

/// Result returned from [UpiPaymentScreen] to [CheckoutScreen].
class UpiPaymentResult {
  final String paymentMethod; // 'UPI' or 'COD'
  final String utrNumber;
  final bool switchToCod;

  const UpiPaymentResult({
    required this.paymentMethod,
    this.utrNumber = '',
    this.switchToCod = false,
  });
}

class UpiPaymentScreen extends StatefulWidget {
  final double amount;
  final int itemCount;
  final String? initialUpiId;
  final String? initialUpiName;

  const UpiPaymentScreen({
    super.key,
    required this.amount,
    required this.itemCount,
    this.initialUpiId,
    this.initialUpiName,
  });

  @override
  State<UpiPaymentScreen> createState() => _UpiPaymentScreenState();
}

class _UpiPaymentScreenState extends State<UpiPaymentScreen> {
  static const Color _brandEmerald = Color(0xFF00875A);
  static const Color _bgSurface = Color(0xFFF4F6F9);
  static const Color _textPrimary = Color(0xFF0F172A);
  static const Color _textSecondary = Color(0xFF64748B);
  static const Color _borderColor = Color(0xFFE2E8F0);

  static const int _sessionDurationSeconds = 600; // 10 minutes

  final TextEditingController _utrController = TextEditingController();
  final FocusNode _utrFocusNode = FocusNode();

  String _upiId = 'flash2mart@upi';
  String _upiName = 'Flash2Mart';
  bool _isLoadingConfig = true;
  bool _copiedUpi = false;
  bool _hasLaunchedUpiApp = false;
  int _remainingSeconds = _sessionDurationSeconds;
  Timer? _countdownTimer;
  String? _utrError;

  @override
  void initState() {
    super.initState();
    if (widget.initialUpiId != null && widget.initialUpiId!.trim().isNotEmpty) {
      _upiId = widget.initialUpiId!.trim();
    }
    if (widget.initialUpiName != null &&
        widget.initialUpiName!.trim().isNotEmpty) {
      _upiName = widget.initialUpiName!.trim();
    }
    _loadMerchantUpiConfig();
    _startCountdownTimer();
    _utrController.addListener(() {
      if (_utrError != null && _utrController.text.length == 12) {
        setState(() => _utrError = null);
      } else {
        setState(() {});
      }
    });
  }

  @override
  void dispose() {
    _countdownTimer?.cancel();
    _utrController.dispose();
    _utrFocusNode.dispose();
    super.dispose();
  }

  void _startCountdownTimer() {
    _countdownTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      if (_remainingSeconds <= 1) {
        timer.cancel();
        setState(() => _remainingSeconds = 0);
      } else {
        setState(() => _remainingSeconds--);
      }
    });
  }

  Future<void> _loadMerchantUpiConfig() async {
    try {
      final doc = await FirebaseFirestore.instance
          .collection('app_settings')
          .doc('pricing')
          .get();
      if (!mounted) return;
      if (doc.exists) {
        final data = doc.data() ?? {};
        final String remoteUpiId = (data['merchantUpiId'] ?? '').toString().trim();
        final String remoteUpiName =
            (data['merchantUpiName'] ?? '').toString().trim();
        setState(() {
          if (remoteUpiId.isNotEmpty) _upiId = remoteUpiId;
          if (remoteUpiName.isNotEmpty) _upiName = remoteUpiName;
          _isLoadingConfig = false;
        });
        return;
      }
    } catch (_) {}
    if (mounted) {
      setState(() => _isLoadingConfig = false);
    }
  }

  String get _formattedTimer {
    final int mins = _remainingSeconds ~/ 60;
    final int secs = _remainingSeconds % 60;
    return '${mins.toString().padLeft(2, '0')}:${secs.toString().padLeft(2, '0')}';
  }

  bool get _isExpired => _remainingSeconds <= 0;

  Uri _buildUpiUri({String? schemeOverride}) {
    final String amountStr = widget.amount.toStringAsFixed(2);
    final String note = 'Flash2Mart Order (${widget.itemCount} items)';
    final Map<String, String> params = {
      'pa': _upiId,
      'pn': _upiName,
      'am': amountStr,
      'tn': note,
      'cu': 'INR',
    };
    if (schemeOverride != null && schemeOverride.isNotEmpty) {
      return Uri(
        scheme: schemeOverride,
        host: 'upi',
        path: '/pay',
        queryParameters: params,
      );
    }
    return Uri(
      scheme: 'upi',
      host: 'pay',
      queryParameters: params,
    );
  }

  Future<void> _launchUpiApp({
    required String appLabel,
    String? schemeOverride,
  }) async {
    if (_isExpired) {
      _showMessage('Payment session expired. Please restart or switch to COD.');
      return;
    }

    final Uri genericUri = _buildUpiUri();
    bool launched = false;

    try {
      if (schemeOverride != null && schemeOverride.isNotEmpty) {
        final Uri appUri = _buildUpiUri(schemeOverride: schemeOverride);
        if (await canLaunchUrl(appUri)) {
          launched = await launchUrl(
            appUri,
            mode: LaunchMode.externalApplication,
          );
        }
      }

      if (!launched) {
        launched = await launchUrl(
          genericUri,
          mode: LaunchMode.externalApplication,
        );
      }
    } catch (_) {
      launched = false;
    }

    if (!mounted) return;

    if (launched) {
      setState(() => _hasLaunchedUpiApp = true);
      _showMessage(
        'Opened $appLabel. Pay ₹${widget.amount.toStringAsFixed(2)} and enter the 12-digit UTR below.',
        isSuccess: true,
      );
    } else {
      _showMessage(
        'No UPI app found. Copy the UPI ID below and pay via GPay / PhonePe / Paytm.',
      );
    }
  }

  Future<void> _copyUpiId() async {
    await Clipboard.setData(ClipboardData(text: _upiId));
    if (!mounted) return;
    setState(() => _copiedUpi = true);
    _showMessage('UPI ID copied: $_upiId', isSuccess: true);
    Future.delayed(const Duration(seconds: 2), () {
      if (mounted) setState(() => _copiedUpi = false);
    });
  }

  void _verifyAndPlaceOrder() {
    if (_isExpired) {
      _showMessage('Payment session expired. Please go back and try again.');
      return;
    }
    final String utr = _utrController.text.trim();
    if (utr.length != 12 || !RegExp(r'^\d{12}$').hasMatch(utr)) {
      setState(() {
        _utrError = 'Please enter a valid 12-digit UTR / Ref number.';
      });
      _utrFocusNode.requestFocus();
      return;
    }
    Navigator.of(context).pop(
      UpiPaymentResult(
        paymentMethod: 'UPI',
        utrNumber: utr,
        switchToCod: false,
      ),
    );
  }

  void _switchToCod() {
    Navigator.of(context).pop(
      const UpiPaymentResult(
        paymentMethod: 'COD',
        utrNumber: '',
        switchToCod: true,
      ),
    );
  }

  void _showMessage(String text, {bool isSuccess = false}) {
    ScaffoldMessenger.of(context).hideCurrentSnackBar();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(text),
        backgroundColor: isSuccess ? _brandEmerald : const Color(0xFF1E293B),
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        duration: const Duration(seconds: 3),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final int digitsEntered = _utrController.text.trim().length;
    final bool isUtrValid = digitsEntered == 12;

    return Scaffold(
      backgroundColor: _bgSurface,
      appBar: AppBar(
        backgroundColor: Colors.white,
        elevation: 0,
        surfaceTintColor: Colors.transparent,
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_ios_new_rounded,
              color: _textPrimary, size: 19),
          onPressed: () => Navigator.of(context).pop(),
        ),
        title: const Text(
          'UPI Payment',
          style: TextStyle(
            color: _textPrimary,
            fontSize: 17,
            fontWeight: FontWeight.w800,
          ),
        ),
        centerTitle: false,
        actions: [
          Container(
            margin: const EdgeInsets.only(right: 14, top: 11, bottom: 11),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(
              color: _isExpired
                  ? const Color(0xFFFEE2E2)
                  : const Color(0xFFECFDF5),
              borderRadius: BorderRadius.circular(20),
              border: Border.all(
                color: _isExpired
                    ? const Color(0xFFFCA5A5)
                    : const Color(0xFFA7F3D0),
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.timer_outlined,
                  size: 14,
                  color: _isExpired ? Colors.red.shade700 : _brandEmerald,
                ),
                const SizedBox(width: 4),
                Text(
                  _isExpired ? 'Expired' : _formattedTimer,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w800,
                    color: _isExpired ? Colors.red.shade700 : _brandEmerald,
                  ),
                ),
              ],
            ),
          ),
        ],
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(1),
          child: Container(color: _borderColor, height: 1),
        ),
      ),
      body: Column(
        children: [
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _buildAmountHeaderCard(),
                  const SizedBox(height: 14),
                  if (_isExpired) _buildExpiredBanner(),
                  _buildPayWithAppsCard(),
                  const SizedBox(height: 14),
                  _buildCopyUpiIdCard(),
                  const SizedBox(height: 14),
                  _buildHowToPayCard(),
                  const SizedBox(height: 14),
                  _buildUtrVerificationCard(digitsEntered, isUtrValid),
                  const SizedBox(height: 14),
                  Center(
                    child: TextButton.icon(
                      onPressed: _switchToCod,
                      icon: const Icon(
                        Icons.payments_outlined,
                        size: 18,
                        color: _textSecondary,
                      ),
                      label: const Text(
                        'Switch to Cash on Delivery (COD)',
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w700,
                          color: _textSecondary,
                          decoration: TextDecoration.underline,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          _buildBottomActionBar(isUtrValid),
        ],
      ),
    );
  }

  Widget _buildAmountHeaderCard() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: _borderColor),
      ),
      child: Row(
        children: [
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              color: const Color(0xFFECFDF5),
              borderRadius: BorderRadius.circular(12),
            ),
            child: const Icon(
              Icons.verified_user_rounded,
              color: _brandEmerald,
              size: 24,
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Paying $_upiName',
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: _textSecondary,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  '${widget.itemCount} ${widget.itemCount == 1 ? 'item' : 'items'} • 100% Secure UPI',
                  style: const TextStyle(
                    fontSize: 11.5,
                    color: _brandEmerald,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
          ),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              const Text(
                'TOTAL',
                style: TextStyle(
                  fontSize: 10,
                  fontWeight: FontWeight.w700,
                  color: _textSecondary,
                  letterSpacing: 0.5,
                ),
              ),
              Text(
                '₹${widget.amount.toStringAsFixed(2)}',
                style: const TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.w900,
                  color: _textPrimary,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildExpiredBanner() {
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFFFEF2F2),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFFFECACA)),
      ),
      child: Row(
        children: [
          Icon(Icons.error_outline_rounded, color: Colors.red.shade700, size: 20),
          const SizedBox(width: 10),
          const Expanded(
            child: Text(
              'Payment timer expired. Please go back to Checkout or switch to Cash on Delivery.',
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: Color(0xFF991B1B),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPayWithAppsCard() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: _borderColor),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Row(
            children: [
              Icon(Icons.flash_on_rounded, color: _brandEmerald, size: 18),
              SizedBox(width: 6),
              Text(
                'Pay instantly using UPI app',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w800,
                  color: _textPrimary,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: _buildUpiAppTile(
                  label: 'Google Pay',
                  icon: Icons.account_balance_wallet_rounded,
                  accentColor: const Color(0xFF1A73E8),
                  bgColor: const Color(0xFFEFF6FF),
                  onTap: () => _launchUpiApp(
                    appLabel: 'Google Pay',
                    schemeOverride: 'tez',
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _buildUpiAppTile(
                  label: 'PhonePe',
                  icon: Icons.phone_android_rounded,
                  accentColor: const Color(0xFF5F259F),
                  bgColor: const Color(0xFFF5F3FF),
                  onTap: () => _launchUpiApp(
                    appLabel: 'PhonePe',
                    schemeOverride: 'phonepe',
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: _buildUpiAppTile(
                  label: 'Paytm',
                  icon: Icons.currency_rupee_rounded,
                  accentColor: const Color(0xFF00BAF2),
                  bgColor: const Color(0xFFECFEFF),
                  onTap: () => _launchUpiApp(
                    appLabel: 'Paytm',
                    schemeOverride: 'paytmmp',
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _buildUpiAppTile(
                  label: 'Any UPI App',
                  icon: Icons.qr_code_rounded,
                  accentColor: _brandEmerald,
                  bgColor: const Color(0xFFECFDF5),
                  onTap: () => _launchUpiApp(appLabel: 'UPI app'),
                ),
              ),
            ],
          ),
          if (_hasLaunchedUpiApp) ...[
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: const Color(0xFFECFDF5),
                borderRadius: BorderRadius.circular(10),
              ),
              child: const Row(
                children: [
                  Icon(Icons.check_circle_rounded,
                      color: _brandEmerald, size: 16),
                  SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Done paying? Enter the 12-digit UTR number below to confirm your order.',
                      style: TextStyle(
                        fontSize: 11.5,
                        color: Color(0xFF065F46),
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildUpiAppTile({
    required String label,
    required IconData icon,
    required Color accentColor,
    required Color bgColor,
    required VoidCallback onTap,
  }) {
    return Material(
      color: bgColor,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        onTap: _isExpired ? null : onTap,
        borderRadius: BorderRadius.circular(12),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: accentColor.withValues(alpha: 0.25)),
          ),
          child: Row(
            children: [
              Container(
                width: 30,
                height: 30,
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Icon(icon, size: 17, color: accentColor),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    color: _textPrimary,
                  ),
                ),
              ),
              Icon(Icons.chevron_right_rounded,
                  size: 16, color: accentColor.withValues(alpha: 0.8)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildCopyUpiIdCard() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: _borderColor),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Or copy UPI ID to pay manually',
            style: TextStyle(
              fontSize: 13.5,
              fontWeight: FontWeight.w800,
              color: _textPrimary,
            ),
          ),
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: const Color(0xFFF8FAFC),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: _borderColor),
            ),
            child: Row(
              children: [
                const Icon(Icons.alternate_email_rounded,
                    size: 18, color: _brandEmerald),
                const SizedBox(width: 8),
                Expanded(
                  child: _isLoadingConfig
                      ? const Text(
                          'Loading UPI ID...',
                          style: TextStyle(
                            fontSize: 13,
                            color: _textSecondary,
                          ),
                        )
                      : Text(
                          _upiId,
                          style: const TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w800,
                            color: _textPrimary,
                          ),
                        ),
                ),
                InkWell(
                  onTap: _copyUpiId,
                  borderRadius: BorderRadius.circular(8),
                  child: Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    decoration: BoxDecoration(
                      color: _copiedUpi
                          ? _brandEmerald
                          : const Color(0xFFECFDF5),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          _copiedUpi
                              ? Icons.check_rounded
                              : Icons.copy_rounded,
                          size: 14,
                          color: _copiedUpi ? Colors.white : _brandEmerald,
                        ),
                        const SizedBox(width: 4),
                        Text(
                          _copiedUpi ? 'COPIED' : 'COPY',
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w800,
                            color: _copiedUpi ? Colors.white : _brandEmerald,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildHowToPayCard() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: _borderColor),
      ),
      child: const Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '3 quick steps',
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w800,
              color: _textPrimary,
            ),
          ),
          SizedBox(height: 8),
          _StepRow(number: '1', text: 'Tap any UPI app above and pay exact amount.'),
          SizedBox(height: 6),
          _StepRow(number: '2', text: 'Copy the 12-digit UTR / Ref No. from your receipt.'),
          SizedBox(height: 6),
          _StepRow(number: '3', text: 'Paste UTR below & tap Verify to place order.'),
        ],
      ),
    );
  }

  Widget _buildUtrVerificationCard(int digitsEntered, bool isUtrValid) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: isUtrValid ? _brandEmerald : _borderColor,
          width: isUtrValid ? 1.4 : 1,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.receipt_long_rounded,
                  size: 18, color: _brandEmerald),
              const SizedBox(width: 6),
              const Expanded(
                child: Text(
                  'Enter 12-digit UTR / Ref No.',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w800,
                    color: _textPrimary,
                  ),
                ),
              ),
              Text(
                '$digitsEntered/12',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w800,
                  color: isUtrValid ? _brandEmerald : _textSecondary,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _utrController,
            focusNode: _utrFocusNode,
            keyboardType: TextInputType.number,
            maxLength: 12,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
            style: const TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w800,
              letterSpacing: 1.5,
              color: _textPrimary,
            ),
            decoration: InputDecoration(
              counterText: '',
              hintText: 'e.g. 432156789012',
              hintStyle: const TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w500,
                letterSpacing: 0.4,
                color: Color(0xFF94A3B8),
              ),
              errorText: _utrError,
              filled: true,
              fillColor: const Color(0xFFF8FAFC),
              contentPadding:
                  const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: const BorderSide(color: _borderColor),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: const BorderSide(color: _borderColor),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: const BorderSide(color: _brandEmerald, width: 1.5),
              ),
              suffixIcon: isUtrValid
                  ? const Icon(Icons.check_circle_rounded, color: _brandEmerald)
                  : null,
            ),
          ),
          const SizedBox(height: 8),
          const Text(
            'Your order will be placed with status "Verification Pending" until our team confirms the payment.',
            style: TextStyle(
              fontSize: 11.5,
              color: _textSecondary,
              height: 1.35,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBottomActionBar(bool isUtrValid) {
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
        child: SizedBox(
          width: double.infinity,
          height: 50,
          child: ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: _isExpired ? Colors.grey.shade400 : _brandEmerald,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
              elevation: 0,
            ),
            onPressed: _isExpired ? null : _verifyAndPlaceOrder,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(
                  isUtrValid
                      ? Icons.verified_rounded
                      : Icons.lock_outline_rounded,
                  size: 18,
                  color: Colors.white,
                ),
                const SizedBox(width: 8),
                Text(
                  'VERIFY & PLACE ORDER (₹${widget.amount.toStringAsFixed(0)})',
                  style: const TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.w800,
                    fontSize: 14.5,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _StepRow extends StatelessWidget {
  final String number;
  final String text;

  const _StepRow({required this.number, required this.text});

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: 19,
          height: 19,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: const Color(0xFFECFDF5),
            borderRadius: BorderRadius.circular(6),
          ),
          child: Text(
            number,
            style: const TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w900,
              color: Color(0xFF00875A),
            ),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            text,
            style: const TextStyle(
              fontSize: 12,
              color: Color(0xFF475569),
              height: 1.3,
            ),
          ),
        ),
      ],
    );
  }
}

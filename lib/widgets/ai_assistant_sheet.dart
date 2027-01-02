import 'dart:convert';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:speech_to_text/speech_to_text.dart' as stt;

import '../providers/cart_provider.dart';
import '../screens/order_tracking_screen.dart';

class Flash2MartAiButton extends StatefulWidget {
  const Flash2MartAiButton({super.key});

  @override
  State<Flash2MartAiButton> createState() => _Flash2MartAiButtonState();
}

class _Flash2MartAiButtonState extends State<Flash2MartAiButton>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pulseCtrl;
  late final Animation<double> _pulseScale;

  @override
  void initState() {
    super.initState();
    _pulseCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2200),
    )..repeat(reverse: true);
    _pulseScale = Tween<double>(begin: 1.0, end: 1.045).animate(
      CurvedAnimation(parent: _pulseCtrl, curve: Curves.easeInOut),
    );
  }

  @override
  void dispose() {
    _pulseCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(right: 15, bottom: 10),
      child: Align(
        alignment: Alignment.centerRight,
        child: Tooltip(
          message: 'Ask AI',
          child: ScaleTransition(
            scale: _pulseScale,
            child: SizedBox(
              width: 52,
              height: 58,
              child: Stack(
                clipBehavior: Clip.none,
                alignment: Alignment.topCenter,
                children: [
                  Container(
                    width: 52,
                    height: 52,
                    decoration: const BoxDecoration(
                      shape: BoxShape.circle,
                      boxShadow: [
                        BoxShadow(
                          color: Color(0x5500875A),
                          blurRadius: 14,
                          offset: Offset(0, 5),
                        ),
                        BoxShadow(
                          color: Color(0x4506B6D4),
                          blurRadius: 10,
                          spreadRadius: 1,
                        ),
                      ],
                    ),
                    child: Material(
                      color: Colors.transparent,
                      shape: const CircleBorder(),
                      clipBehavior: Clip.antiAlias,
                      child: InkWell(
                        customBorder: const CircleBorder(),
                        onTap: () {
                          HapticFeedback.lightImpact();
                          showModalBottomSheet(
                            context: context,
                            isScrollControlled: true,
                            backgroundColor: Colors.transparent,
                            builder: (_) => const Flash2MartAiAssistantSheet(),
                          );
                        },
                        child: Image.asset(
                          'assets/icon/ask_ai_icon.png',
                          width: 52,
                          height: 52,
                          fit: BoxFit.contain,
                          errorBuilder: (_, __, ___) => Container(
                            decoration: const BoxDecoration(
                              shape: BoxShape.circle,
                              gradient: LinearGradient(
                                colors: [Color(0xFF047857), Color(0xFF0E7490)],
                                begin: Alignment.topLeft,
                                end: Alignment.bottomRight,
                              ),
                            ),
                            child: const Icon(
                              Icons.auto_awesome_rounded,
                              color: Color(0xFFFDE047),
                              size: 26,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                  Positioned(
                    bottom: 0,
                    child: IgnorePointer(
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
                        decoration: BoxDecoration(
                          color: Colors.white,
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(
                            color: const Color(0xFF00875A).withValues(alpha: 0.35),
                            width: 1,
                          ),
                          boxShadow: const [
                            BoxShadow(
                              color: Color(0x220F172A),
                              blurRadius: 4,
                              offset: Offset(0, 1.5),
                            ),
                          ],
                        ),
                        child: const Text(
                          'AI',
                          style: TextStyle(
                            color: Color(0xFF047857),
                            fontSize: 9,
                            fontWeight: FontWeight.w900,
                            letterSpacing: 0.6,
                            height: 1.1,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _AiChatMessage {
  final bool isUser;
  final String text;
  final List<Map<String, dynamic>> products;
  final String? trackOrderId;
  final String? trackOrderLabel;
  final bool showAddAll;

  const _AiChatMessage({
    required this.isUser,
    required this.text,
    this.products = const [],
    this.trackOrderId,
    this.trackOrderLabel,
    this.showAddAll = false,
  });
}

class Flash2MartAiAssistantSheet extends StatefulWidget {
  const Flash2MartAiAssistantSheet({super.key});

  @override
  State<Flash2MartAiAssistantSheet> createState() => _Flash2MartAiAssistantSheetState();
}

class _Flash2MartAiAssistantSheetState extends State<Flash2MartAiAssistantSheet> {
  final TextEditingController _inputCtrl = TextEditingController();
  final ScrollController _scrollCtrl = ScrollController();
  final List<_AiChatMessage> _messages = [];
  List<Map<String, dynamic>> _catalogCache = [];
  bool _isThinking = false;
  bool _catalogLoaded = false;
  final stt.SpeechToText _speech = stt.SpeechToText();
  bool _speechReady = false;
  bool _isListening = false;
  String _speechLocale = 'en_IN';

  static const List<String> _quickPrompts = [
    '₹200 లోపు మీల్స్',
    'బిర్యానీ',
    'కూల్ డ్రింక్స్',
    'నా ఆర్డర్ ఎక్కడుంది?',
    'మళ్ళీ ఆర్డర్',
    'సాంబార్ / పప్పు',
  ];

  // Telugu / Tenglish / English synonym mapping for smart zero-cost matching
  static const Map<String, List<String>> _synonyms = {
    'biryani': ['బిర్యానీ', 'బిరియాని', 'biryani', 'biriyani', 'kushka', 'sada', 'సాదా'],
    'meals': ['మీల్స్', 'భోజనం', 'meals', 'meal', 'thali', 'full', 'half', 'ఫుల్', 'హాఫ్', 'rice', 'రైస్'],
    'curry': ['కర్రీ', 'కూర', 'కూరలు', 'curries', 'curry', 'fry', 'gravy'],
    'sambar': ['సాంబార్', 'sambar'],
    'pappu': ['పప్పు', 'pappu', 'dal', 'dhal'],
    'rasam': ['రసం', 'rasam', 'charu', 'చారు'],
    'pachadi': ['పచ్చడి', 'pachadi', 'chutney', 'చట్నీ', 'pickle', 'ఊరగాయ'],
    'egg': ['గుడ్డు', 'గుడ్లు', 'egg', 'eggs', 'double', 'single', 'డబల్', 'సింగిల్'],
    'chicken': ['చికెన్', 'chicken'],
    'drinks': ['డ్రింక్', 'డ్రింక్స్', 'కూల్', 'drink', 'drinks', 'cool', 'cold', 'beverage', 'soda', 'sprite', 'thums', 'campa', 'cola', 'fanta', 'pepsi', 'స్ప్రైట్', 'క్యాంపా', 'థమ్స్'],
    'milk': ['పాలు', 'పెరుగు', 'milk', 'curd', 'dairy'],
    'veg': ['కూరగాయలు', 'వెజ్', 'vegetable', 'vegetables', 'tomato', 'onion', 'potato'],
    'fruit': ['పండ్లు', 'fruit', 'fruits', 'apple', 'banana', 'mango'],
  };

  @override
  void initState() {
    super.initState();
    _messages.add(
      const _AiChatMessage(
        isUser: false,
        text: 'నమస్తే! నేను మీ Flash2Mart అసిస్టెంట్.\nతెలుగు, Tenglish లేదా English లో ఏదైనా అడగండి — మీల్స్, బిర్యానీ, బడ్జెట్ కాంబో, లేదా లైవ్ ఆర్డర్ స్టేటస్!',
      ),
    );
    _loadCatalog();
  }

  @override
  void dispose() {
    _speech.stop();
    _inputCtrl.dispose();
    _scrollCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadCatalog() async {
    try {
      final snap = await FirebaseFirestore.instance.collection('products').limit(150).get();
      final list = <Map<String, dynamic>>[];
      for (final d in snap.docs) {
        final data = d.data();
        final bool explicitlyUnavailable = data['isAvailable'] == false || data['inStock'] == false;
        final int rawStock = (data['stock'] is num)
            ? (data['stock'] as num).toInt()
            : (int.tryParse(data['stock']?.toString() ?? '') ?? 1);
        final int effectiveStock = explicitlyUnavailable ? 0 : rawStock;
        final name = (data['name'] ?? data['title'] ?? '').toString().trim();
        final price = _toDouble(data['price'] ?? data['sellingPrice'] ?? data['offerPrice']);
        if (name.isEmpty || price <= 0) continue;
        final imgs = data['images'];
        String img = (data['imageUrl'] ?? data['image'] ?? data['imageBase64'] ?? '').toString();
        if (img.isEmpty && imgs is List && imgs.isNotEmpty) {
          img = imgs.first.toString();
        }
        list.add({
          'id': d.id,
          'name': name,
          'price': price,
          'stock': effectiveStock,
          'unit': (data['unit'] ?? data['weight'] ?? '1 pack').toString(),
          'category': (data['category'] ?? data['categoryName'] ?? data['subCategory'] ?? '').toString(),
          'imageUrl': img,
        });
      }
      if (mounted) {
        setState(() {
          _catalogCache = list;
          _catalogLoaded = true;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _catalogLoaded = true);
    }
  }

  double _toDouble(dynamic v) {
    if (v is num) return v.toDouble();
    return double.tryParse(v?.toString() ?? '') ?? 0.0;
  }

  Future<void> _toggleListening() async {
    if (_isListening) {
      await _speech.stop();
      if (mounted) setState(() => _isListening = false);
      return;
    }

    if (!_speechReady) {
      try {
        _speechReady = await _speech.initialize(
          onStatus: (status) {
            if (!mounted) return;
            if (status == 'done' || status == 'notListening') {
              setState(() => _isListening = false);
            }
          },
          onError: (err) {
            if (!mounted) return;
            setState(() => _isListening = false);
          },
        );
      } catch (_) {
        _speechReady = false;
      }
    }

    if (!_speechReady) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('మైక్ పర్మిషన్ Allow చేయండి లేదా Google Speech సర్వీస్ చెక్ చేయండి.'),
            backgroundColor: Color(0xFFDC2626),
            duration: Duration(seconds: 3),
          ),
        );
      }
      return;
    }

    setState(() => _isListening = true);
    await _speech.listen(
      localeId: _speechLocale,
      listenFor: const Duration(seconds: 20),
      pauseFor: const Duration(seconds: 3),
      listenOptions: stt.SpeechListenOptions(
        partialResults: true,
        cancelOnError: true,
      ),
      onResult: (res) {
        if (!mounted) return;
        final words = res.recognizedWords.trim();
        setState(() {
          _inputCtrl.text = words;
          _inputCtrl.selection = TextSelection.fromPosition(TextPosition(offset: words.length));
        });
        if (res.finalResult && words.isNotEmpty) {
          setState(() => _isListening = false);
          _handleSend(words);
        }
      },
    );
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollCtrl.hasClients) {
        _scrollCtrl.animateTo(
          _scrollCtrl.position.maxScrollExtent,
          duration: const Duration(milliseconds: 260),
          curve: Curves.easeOut,
        );
      }
    });
  }

  double? _extractBudget(String q) {
    final re = RegExp(r'(?:₹|rs\.?|inr)?\s*(\d{2,4})\s*(?:లోపు|lopu|under|below|budget|rupees|rs)?', caseSensitive: false);
    final lower = q.toLowerCase();
    final hasBudgetWord = lower.contains('లోపు') ||
        lower.contains('lopu') ||
        lower.contains('under') ||
        lower.contains('below') ||
        lower.contains('budget') ||
        lower.contains('₹') ||
        lower.contains('combo') ||
        lower.contains('కాంబో');
    if (!hasBudgetWord) return null;
    final m = re.firstMatch(q);
    if (m == null) return null;
    return double.tryParse(m.group(1) ?? '');
  }

  Future<void> _handleSend(String raw) async {
    final query = raw.trim();
    if (query.isEmpty || _isThinking) return;
    _inputCtrl.clear();

    setState(() {
      _messages.add(_AiChatMessage(isUser: true, text: query));
      _isThinking = true;
    });
    _scrollToBottom();

    if (!_catalogLoaded) {
      await _loadCatalog();
    }

    final lower = query.toLowerCase();
    _AiChatMessage reply;

    // 1. Live Order Tracking Intent
    if (lower.contains('order') && (lower.contains('where') || lower.contains('track') || lower.contains('status') || lower.contains('ఎక్క') || lower.contains('ekkad')) ||
        lower.contains('ఆర్డర్ ఎక్కడుంది') ||
        lower.contains('స్టేటస్') ||
        lower.contains('ఎక్కడ ఉంది')) {
      reply = await _handleTrackOrderIntent();
    }
    // 2. Reorder Intent
    else if (lower.contains('మళ్ళీ') || lower.contains('మళ్లీ') || lower.contains('reorder') || lower.contains('repeat') || lower.contains('last order') || lower.contains('previous')) {
      reply = await _handleReorderIntent();
    }
    // 3. Budget / Combo Intent
    else if (_extractBudget(query) != null) {
      reply = _handleBudgetIntent(query, _extractBudget(query)!);
    }
    // 4. Smart Product / Keyword / Synonym Search Intent
    else {
      reply = _handleProductSearchIntent(query);
    }

    if (!mounted) return;
    setState(() {
      _messages.add(reply);
      _isThinking = false;
    });
    _scrollToBottom();
  }

  Future<_AiChatMessage> _handleTrackOrderIntent() async {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) {
      return const _AiChatMessage(
        isUser: false,
        text: 'మీ ఆర్డర్ స్టేటస్ చూడాలంటే ముందుగా లాగిన్ అవ్వండి.',
      );
    }
    try {
      final snap = await FirebaseFirestore.instance
          .collection('orders')
          .where('userId', isEqualTo: uid)
          .limit(10)
          .get();
      if (snap.docs.isEmpty) {
        return const _AiChatMessage(
          isUser: false,
          text: 'ప్రస్తుతం మీ అకౌంట్‌లో ఏ ఆర్డర్లూ లేవు. మీకు ఏదైనా ఫుడ్ లేదా డ్రింక్ కావాలంటే చెప్పండి!',
        );
      }
      final docs = snap.docs.toList()
        ..sort((a, b) {
          final tA = (a.data()['createdAt'] as Timestamp?)?.millisecondsSinceEpoch ?? 0;
          final tB = (b.data()['createdAt'] as Timestamp?)?.millisecondsSinceEpoch ?? 0;
          return tB.compareTo(tA);
        });
      final latest = docs.first;
      final d = latest.data();
      final status = (d['orderStatus'] ?? d['status'] ?? 'Placed').toString();
      final amount = _toDouble(d['grandTotal'] ?? d['totalAmount'] ?? d['itemTotal']);
      final displayId = (d['orderId'] ?? latest.id).toString();
      return _AiChatMessage(
        isUser: false,
        text: 'మీ తాజా ఆర్డర్ **#$displayId**\nస్టేటస్: **$status**\nమొత్తం: **₹${amount.toStringAsFixed(0)}**\n\nలైవ్ మ్యాప్ చూడటానికి కింది బటన్ నొక్కండి.',
        trackOrderId: latest.id,
        trackOrderLabel: 'TRACK LIVE ORDER',
      );
    } catch (_) {
      return const _AiChatMessage(
        isUser: false,
        text: 'ఆర్డర్ వివరాలు తీసుకురావడంలో చిన్న సమస్య వచ్చింది. కొద్దిసేపటి తర్వాత మళ్ళీ ప్రయత్నించండి.',
      );
    }
  }

  Future<_AiChatMessage> _handleReorderIntent() async {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) {
      return const _AiChatMessage(
        isUser: false,
        text: 'మీ గత ఆర్డర్ ఐటమ్స్ మళ్ళీ యాడ్ చేయాలంటే ముందుగా లాగిన్ అవ్వండి.',
      );
    }
    try {
      final snap = await FirebaseFirestore.instance
          .collection('orders')
          .where('userId', isEqualTo: uid)
          .limit(10)
          .get();
      if (snap.docs.isEmpty) {
        return const _AiChatMessage(
          isUser: false,
          text: 'మీకు ఇంకా గత ఆర్డర్లు లేవు. కింద ఉన్న బిర్యానీ, మీల్స్ లేదా కూల్ డ్రింక్స్ ట్రై చేయండి!',
        );
      }
      final docs = snap.docs.toList()
        ..sort((a, b) {
          final tA = (a.data()['createdAt'] as Timestamp?)?.millisecondsSinceEpoch ?? 0;
          final tB = (b.data()['createdAt'] as Timestamp?)?.millisecondsSinceEpoch ?? 0;
          return tB.compareTo(tA);
        });
      final items = (docs.first.data()['items'] is List) ? docs.first.data()['items'] as List : [];
      final mapped = <Map<String, dynamic>>[];
      for (final raw in items) {
        if (raw is! Map) continue;
        final id = (raw['id'] ?? '').toString();
        final name = (raw['name'] ?? '').toString();
        final price = _toDouble(raw['price']);
        if (name.isEmpty || price <= 0) continue;
        final liveMatch = _catalogCache.where((c) => c['id'] == id).toList();
        final int liveStock = liveMatch.isNotEmpty ? ((liveMatch.first['stock'] as int?) ?? 0) : 0;
        mapped.add({
          'id': id.isNotEmpty ? id : name,
          'name': name,
          'price': price,
          'stock': liveStock,
          'unit': (raw['unit'] ?? '1 pack').toString(),
          'imageUrl': (raw['imageUrl'] ?? '').toString(),
        });
      }
      if (mapped.isEmpty) {
        return const _AiChatMessage(
          isUser: false,
          text: 'గత ఆర్డర్‌లో ఐటమ్స్ దొరకలేదు. వేరే ప్రొడక్ట్ పేరు టైప్ చేసి వెతకండి!',
        );
      }
      return _AiChatMessage(
        isUser: false,
        text: 'మీ గత ఆర్డర్‌లోని **${mapped.length} ఐటమ్స్** ఇవి — కావాలంటే ఒకే ట్యాప్‌తో కార్ట్‌లో వేసుకోండి!',
        products: mapped,
        showAddAll: mapped.length > 1,
      );
    } catch (_) {
      return const _AiChatMessage(
        isUser: false,
        text: 'గత ఆర్డర్ వివరాలు లోడ్ కాలేదు. మళ్ళీ ప్రయత్నించండి.',
      );
    }
  }

  _AiChatMessage _handleBudgetIntent(String query, double budget) {
    final matches = _matchProducts(query).where((p) => (p['price'] as double) <= budget).toList();
    final pool = matches.isNotEmpty
        ? matches
        : _catalogCache.where((p) => (p['price'] as double) <= budget).toList();
    if (pool.isEmpty) {
      return _AiChatMessage(
        isUser: false,
        text: '₹${budget.toStringAsFixed(0)} లోపు ప్రస్తుతం ఐటమ్స్ దొరకలేదు. బడ్జెట్ కొంచెం పెంచి చూడండి!',
      );
    }
    pool.sort((a, b) => (a['price'] as double).compareTo(b['price'] as double));
    final top = pool.take(6).toList();
    return _AiChatMessage(
      isUser: false,
      text: '**₹${budget.toStringAsFixed(0)} లోపు** మీకు బెస్ట్ ఆప్షన్స్ ఇవి:',
      products: top,
    );
  }

  _AiChatMessage _handleProductSearchIntent(String query) {
    final matches = _matchProducts(query);
    if (matches.isEmpty) {
      final fallback = _catalogCache.take(4).toList();
      return _AiChatMessage(
        isUser: false,
        text: '"$query" కు సరిపోయే ఐటమ్స్ వెంటనే దొరకలేదు. ప్రస్తుతం అందుబాటులో ఉన్న కొన్ని పాపులర్ ఐటమ్స్ ఇవి:',
        products: fallback,
      );
    }
    return _AiChatMessage(
      isUser: false,
      text: 'మీరు అడిగినదానికి సరిపోయే **${matches.length} ఐటమ్స్** దొరికాయి — డైరెక్ట్‌గా **ADD** చేయవచ్చు!',
      products: matches.take(6).toList(),
    );
  }

  List<Map<String, dynamic>> _matchProducts(String query) {
    final lower = query.toLowerCase();
    final expandedKeys = <String>{};
    for (final entry in _synonyms.entries) {
      for (final word in entry.value) {
        if (lower.contains(word.toLowerCase())) {
          expandedKeys.add(entry.key);
          expandedKeys.addAll(entry.value.map((w) => w.toLowerCase()));
        }
      }
    }
    final rawTokens = lower
        .split(RegExp(r'[\s,/]+'))
        .where((t) => t.length >= 2)
        .toList();
    expandedKeys.addAll(rawTokens);

    final scored = <MapEntry<Map<String, dynamic>, int>>[];
    for (final p in _catalogCache) {
      final hay = '${p['name']} ${p['category']} ${p['unit']}'.toLowerCase();
      int score = 0;
      for (final token in expandedKeys) {
        if (token.isEmpty) continue;
        if (hay.contains(token)) score += 2;
      }
      if (score > 0) scored.add(MapEntry(p, score));
    }
    scored.sort((a, b) => b.value.compareTo(a.value));
    return scored.map((e) => e.key).toList();
  }

  Widget _buildProductThumb(String imageStr) {
    final trimmed = imageStr.trim();
    if (trimmed.startsWith('http://') || trimmed.startsWith('https://')) {
      return Image.network(
        trimmed,
        width: 52,
        height: 52,
        fit: BoxFit.cover,
        errorBuilder: (_, _, _) => _thumbPlaceholder(),
      );
    }
    if (trimmed.isNotEmpty) {
      try {
        final clean = trimmed.contains(',') ? trimmed.split(',').last : trimmed;
        return Image.memory(
          base64Decode(clean.trim()),
          width: 52,
          height: 52,
          fit: BoxFit.cover,
          errorBuilder: (_, _, _) => _thumbPlaceholder(),
        );
      } catch (_) {}
    }
    return _thumbPlaceholder();
  }

  Widget _thumbPlaceholder() {
    return Container(
      width: 52,
      height: 52,
      color: const Color(0xFFF1F5F9),
      child: const Icon(Icons.fastfood_rounded, color: Color(0xFF94A3B8), size: 22),
    );
  }

  void _addAllProductsToCart(List<Map<String, dynamic>> products) {
    final cart = Provider.of<CartProvider>(context, listen: false);
    int addedCount = 0;
    for (final p in products) {
      final int stock = (p['stock'] is int) ? p['stock'] as int : 1;
      if (stock <= 0) continue;
      cart.addItem(
        id: p['id'].toString(),
        name: p['name'].toString(),
        price: (p['price'] as double),
        unit: p['unit'].toString(),
        imageUrl: p['imageUrl'].toString(),
      );
      addedCount++;
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(addedCount > 0 ? '$addedCount in-stock items added to cart!' : 'No in-stock items available to add.'),
        backgroundColor: addedCount > 0 ? const Color(0xFF00875A) : const Color(0xFF64748B),
        duration: const Duration(seconds: 2),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;
    return Container(
      height: MediaQuery.of(context).size.height * 0.78,
      padding: EdgeInsets.only(bottom: bottomInset),
      decoration: const BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      child: Column(
        children: [
          // Handle + Header
          const SizedBox(height: 10),
          Container(
            width: 42,
            height: 4,
            decoration: BoxDecoration(
              color: const Color(0xFFCBD5E1),
              borderRadius: BorderRadius.circular(99),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 8, 10),
            child: Row(
              children: [
                Image.asset(
                  'assets/icon/ask_ai_icon.png',
                  width: 38,
                  height: 38,
                  fit: BoxFit.contain,
                  errorBuilder: (_, __, ___) => Container(
                    width: 36,
                    height: 36,
                    decoration: BoxDecoration(
                      color: const Color(0xFFECFDF5),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: const Icon(Icons.auto_awesome_rounded, color: Color(0xFF00875A), size: 20),
                  ),
                ),
                const SizedBox(width: 10),
                const Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Flash2Mart AI Assistant',
                        style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w900, color: Color(0xFF0F172A)),
                      ),
                      Text(
                        'Telugu • Tenglish • English',
                        style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: Color(0xFF64748B)),
                      ),
                    ],
                  ),
                ),
                InkWell(
                  borderRadius: BorderRadius.circular(999),
                  onTap: () {
                    setState(() {
                      _speechLocale = _speechLocale == 'te_IN' ? 'en_IN' : 'te_IN';
                    });
                  },
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                    decoration: BoxDecoration(
                      color: const Color(0xFFECFDF5),
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(color: const Color(0xFF00875A)),
                    ),
                    child: Text(
                      _speechLocale == 'te_IN' ? 'తెలుగు' : 'EN/IN',
                      style: const TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w800,
                        color: Color(0xFF047857),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 4),
                IconButton(
                  icon: const Icon(Icons.close_rounded, color: Color(0xFF475569)),
                  onPressed: () => Navigator.pop(context),
                ),
              ],
            ),
          ),
          const Divider(height: 1, color: Color(0xFFE2E8F0)),

          // Quick suggestion chips
          SizedBox(
            height: 44,
            child: ListView.separated(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
              scrollDirection: Axis.horizontal,
              itemCount: _quickPrompts.length,
              separatorBuilder: (_, _) => const SizedBox(width: 8),
              itemBuilder: (_, idx) {
                final chip = _quickPrompts[idx];
                return InkWell(
                  borderRadius: BorderRadius.circular(999),
                  onTap: () => _handleSend(chip),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
                    decoration: BoxDecoration(
                      color: const Color(0xFFF8FAFC),
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(color: const Color(0xFFE2E8F0)),
                    ),
                    child: Text(
                      chip,
                      style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: Color(0xFF047857)),
                    ),
                  ),
                );
              },
            ),
          ),

          // Chat history
          Expanded(
            child: ListView.builder(
              controller: _scrollCtrl,
              padding: const EdgeInsets.fromLTRB(14, 6, 14, 14),
              itemCount: _messages.length + (_isThinking ? 1 : 0),
              itemBuilder: (context, idx) {
                if (_isThinking && idx == _messages.length) {
                  return const Align(
                    alignment: Alignment.centerLeft,
                    child: Padding(
                      padding: EdgeInsets.symmetric(vertical: 8),
                      child: Text(
                        'Thinking...',
                        style: TextStyle(fontSize: 12.5, fontStyle: FontStyle.italic, color: Color(0xFF64748B)),
                      ),
                    ),
                  );
                }
                final msg = _messages[idx];
                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Column(
                    crossAxisAlignment: msg.isUser ? CrossAxisAlignment.end : CrossAxisAlignment.start,
                    children: [
                      Container(
                        constraints: BoxConstraints(maxWidth: MediaQuery.of(context).size.width * 0.84),
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                        decoration: BoxDecoration(
                          color: msg.isUser ? const Color(0xFF00875A) : const Color(0xFFF8FAFC),
                          borderRadius: BorderRadius.circular(16),
                          border: msg.isUser ? null : Border.all(color: const Color(0xFFE2E8F0)),
                        ),
                        child: Text(
                          msg.text.replaceAll('**', ''),
                          style: TextStyle(
                            fontSize: 13.5,
                            height: 1.38,
                            fontWeight: FontWeight.w600,
                            color: msg.isUser ? Colors.white : const Color(0xFF1E293B),
                          ),
                        ),
                      ),
                      if (msg.trackOrderId != null) ...[
                        const SizedBox(height: 8),
                        ElevatedButton.icon(
                          style: ElevatedButton.styleFrom(
                            backgroundColor: const Color(0xFF00875A),
                            foregroundColor: Colors.white,
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                          ),
                          onPressed: () {
                            Navigator.pop(context);
                            Navigator.push(
                              context,
                              MaterialPageRoute(
                                builder: (_) => OrderTrackingScreen(orderId: msg.trackOrderId!),
                              ),
                            );
                          },
                          icon: const Icon(Icons.location_on_rounded, size: 18),
                          label: Text(msg.trackOrderLabel ?? 'TRACK ORDER', style: const TextStyle(fontWeight: FontWeight.w800)),
                        ),
                      ],
                      if (msg.products.isNotEmpty) ...[
                        const SizedBox(height: 8),
                        ...msg.products.map((p) {
                          final price = (p['price'] as double);
                          return Container(
                            margin: const EdgeInsets.only(bottom: 7),
                            padding: const EdgeInsets.all(8),
                            decoration: BoxDecoration(
                              color: Colors.white,
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(color: const Color(0xFFE2E8F0)),
                            ),
                            child: Row(
                              children: [
                                ClipRRect(
                                  borderRadius: BorderRadius.circular(8),
                                  child: _buildProductThumb(p['imageUrl'].toString()),
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        p['name'].toString(),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w800, color: Color(0xFF0F172A)),
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        '₹${price.toStringAsFixed(0)} • ${p['unit']}',
                                        style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: Color(0xFF047857)),
                                      ),
                                    ],
                                  ),
                                ),
                                const SizedBox(width: 8),
                                ((p['stock'] is int ? p['stock'] as int : 1) <= 0)
                                    ? Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
                                        decoration: BoxDecoration(
                                          color: const Color(0xFFFEE2E2),
                                          borderRadius: BorderRadius.circular(8),
                                          border: Border.all(color: const Color(0xFFFCA5A5)),
                                        ),
                                        child: const Text(
                                          'OUT OF STOCK',
                                          style: TextStyle(
                                            fontSize: 9.5,
                                            fontWeight: FontWeight.w900,
                                            color: Color(0xFFDC2626),
                                          ),
                                        ),
                                      )
                                    : Consumer<CartProvider>(
                                        builder: (_, cart, _) {
                                          final id = p['id'].toString();
                                          final qty = cart.items[id]?.quantity ?? 0;
                                    return ElevatedButton(
                                      style: ElevatedButton.styleFrom(
                                        backgroundColor: qty > 0 ? const Color(0xFF047857) : const Color(0xFFECFDF5),
                                        foregroundColor: qty > 0 ? Colors.white : const Color(0xFF047857),
                                        elevation: 0,
                                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                                        minimumSize: Size.zero,
                                        shape: RoundedRectangleBorder(
                                          borderRadius: BorderRadius.circular(8),
                                          side: const BorderSide(color: Color(0xFF00875A)),
                                        ),
                                      ),
                                      onPressed: () {
                                        cart.addItem(
                                          id: id,
                                          name: p['name'].toString(),
                                          price: price,
                                          unit: p['unit'].toString(),
                                          imageUrl: p['imageUrl'].toString(),
                                        );
                                      },
                                      child: Text(
                                        qty > 0 ? 'ADDED ($qty)' : 'ADD',
                                        style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w900),
                                      ),
                                    );
                                  },
                                ),
                              ],
                            ),
                          );
                        }),
                        if (msg.showAddAll)
                          Align(
                            alignment: Alignment.centerLeft,
                            child: OutlinedButton.icon(
                              onPressed: () => _addAllProductsToCart(msg.products),
                              icon: const Icon(Icons.add_shopping_cart_rounded, size: 16),
                              label: const Text('ADD ALL TO CART', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 12)),
                            ),
                          ),
                      ],
                    ],
                  ),
                );
              },
            ),
          ),

          // Listening status indicator
          if (_isListening)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
              color: const Color(0xFFFEF2F2),
              child: Row(
                children: [
                  const Icon(Icons.graphic_eq_rounded, color: Color(0xFFDC2626), size: 18),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      _speechLocale == 'te_IN'
                          ? 'Listening (తెలుగు)... ఇప్పుడు మాట్లాడండి'
                          : 'Listening (EN/IN)... speak now',
                      style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: Color(0xFFDC2626)),
                    ),
                  ),
                ],
              ),
            ),

          // Input bar with Mic + Send
          Container(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
            decoration: const BoxDecoration(
              color: Colors.white,
              border: Border(top: BorderSide(color: Color(0xFFE2E8F0))),
            ),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _inputCtrl,
                    textInputAction: TextInputAction.send,
                    onSubmitted: _handleSend,
                    decoration: InputDecoration(
                      hintText: 'ఉదా: ₹200 లోపు మీల్స్, బిర్యానీ...',
                      hintStyle: const TextStyle(fontSize: 13, color: Color(0xFF94A3B8)),
                      filled: true,
                      fillColor: const Color(0xFFF8FAFC),
                      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(999),
                        borderSide: const BorderSide(color: Color(0xFFE2E8F0)),
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(999),
                        borderSide: const BorderSide(color: Color(0xFFE2E8F0)),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                InkWell(
                  borderRadius: BorderRadius.circular(999),
                  onTap: _toggleListening,
                  child: Container(
                    width: 44,
                    height: 44,
                    decoration: BoxDecoration(
                      color: _isListening ? const Color(0xFFDC2626) : const Color(0xFFECFDF5),
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: _isListening ? const Color(0xFFDC2626) : const Color(0xFF00875A),
                        width: 1.4,
                      ),
                    ),
                    child: Icon(
                      _isListening ? Icons.stop_rounded : Icons.mic_rounded,
                      color: _isListening ? Colors.white : const Color(0xFF00875A),
                      size: 21,
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                InkWell(
                  borderRadius: BorderRadius.circular(999),
                  onTap: () => _handleSend(_inputCtrl.text),
                  child: Container(
                    width: 44,
                    height: 44,
                    decoration: const BoxDecoration(
                      color: Color(0xFF00875A),
                      shape: BoxShape.circle,
                    ),
                    child: const Icon(Icons.send_rounded, color: Colors.white, size: 20),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

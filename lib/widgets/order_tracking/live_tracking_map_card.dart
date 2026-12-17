import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'package:http/http.dart' as http;
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import '../../models/order_tracking_model.dart';

class LiveTrackingMapCard extends StatefulWidget {
  final OrderTrackingModel model;
  final Future<void> Function(String phoneNumber) onCallPartner;
  final bool fullScreenMode;

  const LiveTrackingMapCard({
    super.key,
    required this.model,
    required this.onCallPartner,
    this.fullScreenMode = false,
  });

  @override
  State<LiveTrackingMapCard> createState() => _LiveTrackingMapCardState();
}

class _LiveTrackingMapCardState extends State<LiveTrackingMapCard>
    with TickerProviderStateMixin {
  final MapController _mapController = MapController();
  bool _autoFollow = true;
  double _currentZoom = 14.2;

  late final AnimationController _bikeAnimController;
  late LatLng _fromPartnerLatLng;
  late LatLng _toPartnerLatLng;
  late LatLng _animatedPartnerLatLng;
  double _fromHeading = 0.0;
  double _toHeading = 0.0;
  double _animatedHeading = 0.0;

  late final AnimationController _pulseController;
  List<LatLng> _osrmRoutePoints = const [];
  LatLng? _lastRoutedPartnerLatLng;
  bool _isFetchingRoute = false;
  bool _routeInitialLoadDone = false;
  Timer? _routeSafetyTimer;
  double? _osrmDistanceKm;
  int? _osrmDurationMins;

  @override
  void initState() {
    super.initState();
    _fromPartnerLatLng = widget.model.partnerLatLng;
    _toPartnerLatLng = widget.model.partnerLatLng;
    _animatedPartnerLatLng = widget.model.partnerLatLng;
    _fromHeading = widget.model.vehicleHeading;
    _toHeading = widget.model.vehicleHeading;
    _animatedHeading = widget.model.vehicleHeading;

    _bikeAnimController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2200),
    )..addListener(() {
        if (!mounted) return;
        final t = Curves.easeInOut.transform(_bikeAnimController.value);
        final lat = _fromPartnerLatLng.latitude +
            (_toPartnerLatLng.latitude - _fromPartnerLatLng.latitude) * t;
        final lng = _fromPartnerLatLng.longitude +
            (_toPartnerLatLng.longitude - _fromPartnerLatLng.longitude) * t;
        // Shortest-angle interpolation for heading rotation
        double delta = ((_toHeading - _fromHeading + 540.0) % 360.0) - 180.0;
        final h = _fromHeading + delta * t;
        setState(() {
          _animatedPartnerLatLng = LatLng(lat, lng);
          _animatedHeading = h;
        });
      });

    _pulseController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1600),
    )..repeat(reverse: true);

    // After first frame, fit all 3 route points & fetch real road route
    // Guarantee loading overlay always clears within 3.5s even on slow/offline OSRM
    _routeSafetyTimer = Timer(const Duration(milliseconds: 3500), () {
      if (!_routeInitialLoadDone && mounted) {
        setState(() => _routeInitialLoadDone = true);
      }
    });

    WidgetsBinding.instance.addPostFrameCallback((_) {
      _fitAllRouteBounds();
      _fetchRealRoadRoute(
        widget.model.partnerLatLng,
        widget.model.customerLatLng,
      );
    });
  }

  @override
  void dispose() {
    _bikeAnimController.dispose();
    _routeSafetyTimer?.cancel();
    _pulseController.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant LiveTrackingMapCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    final oldLat = oldWidget.model.partnerLatLng.latitude;
    final oldLng = oldWidget.model.partnerLatLng.longitude;
    final newLat = widget.model.partnerLatLng.latitude;
    final newLng = widget.model.partnerLatLng.longitude;

    if (oldLat != newLat || oldLng != newLng) {
      _fromPartnerLatLng = _animatedPartnerLatLng;
      _toPartnerLatLng = widget.model.partnerLatLng;
      _fromHeading = _animatedHeading;
      final roadBearing = _computeRoadHeading(
        _fromPartnerLatLng,
        _toPartnerLatLng,
      );
      _toHeading = roadBearing ?? widget.model.vehicleHeading;
      _bikeAnimController
        ..reset()
        ..forward();

      // Re-fetch real road polyline when rider moves > ~25m
      if (_shouldRefetchRoute(widget.model.partnerLatLng)) {
        _fetchRealRoadRoute(
          widget.model.partnerLatLng,
          widget.model.customerLatLng,
        );
      }

      if (_autoFollow) {
        try {
          _mapController.move(widget.model.partnerLatLng, _currentZoom);
        } catch (_) {}
      }
    }
  }

  void _recenterPartner() {
    setState(() => _autoFollow = true);
    try {
      _mapController.move(widget.model.partnerLatLng, 15.0);
    } catch (_) {}
  }

  void _fitAllRouteBounds() {
    setState(() => _autoFollow = false);
    try {
      final model = widget.model;
      final List<LatLng> points = [
        model.partnerLatLng,
        model.storeLatLng,
        model.customerLatLng,
      ];
      final bounds = LatLngBounds.fromPoints(points);
      _mapController.fitCamera(
        CameraFit.bounds(
          bounds: bounds,
          padding: widget.fullScreenMode
              ? const EdgeInsets.fromLTRB(48, 100, 48, 220)
              : const EdgeInsets.symmetric(horizontal: 45, vertical: 35),
        ),
      );
    } catch (_) {}
  }

  void _zoomIn() {
    setState(() {
      _currentZoom = (_currentZoom + 1.0).clamp(3.0, 19.0);
    });
    try {
      _mapController.move(_mapController.camera.center, _currentZoom);
    } catch (_) {}
  }

  void _zoomOut() {
    setState(() {
      _currentZoom = (_currentZoom - 1.0).clamp(3.0, 19.0);
    });
    try {
      _mapController.move(_mapController.camera.center, _currentZoom);
    } catch (_) {}
  }

  double _bearingDegrees(LatLng from, LatLng to) {
    final lat1 = from.latitude * math.pi / 180.0;
    final lat2 = to.latitude * math.pi / 180.0;
    final dLng = (to.longitude - from.longitude) * math.pi / 180.0;
    final y = math.sin(dLng) * math.cos(lat2);
    final x = math.cos(lat1) * math.sin(lat2) -
        math.sin(lat1) * math.cos(lat2) * math.cos(dLng);
    final deg = (math.atan2(y, x) * 180.0 / math.pi + 360.0) % 360.0;
    return deg;
  }

  double? _computeRoadHeading(LatLng from, LatLng to) {
    if (_osrmRoutePoints.length >= 2) {
      // Face toward the next segment ahead along the real road route
      int closestIdx = 0;
      double bestDist = double.infinity;
      for (int i = 0; i < _osrmRoutePoints.length; i++) {
        final dLat = _osrmRoutePoints[i].latitude - to.latitude;
        final dLng = _osrmRoutePoints[i].longitude - to.longitude;
        final d2 = dLat * dLat + dLng * dLng;
        if (d2 < bestDist) {
          bestDist = d2;
          closestIdx = i;
        }
      }
      final nextIdx = (closestIdx + 1 < _osrmRoutePoints.length)
          ? closestIdx + 1
          : closestIdx;
      if (nextIdx != closestIdx) {
        return _bearingDegrees(
          _osrmRoutePoints[closestIdx],
          _osrmRoutePoints[nextIdx],
        );
      }
    }
    final dLat = (to.latitude - from.latitude).abs();
    final dLng = (to.longitude - from.longitude).abs();
    if (dLat < 0.00001 && dLng < 0.00001) return null;
    return _bearingDegrees(from, to);
  }

  bool _shouldRefetchRoute(LatLng newPartner) {
    if (_lastRoutedPartnerLatLng == null) return true;
    const Distance dist = Distance();
    return dist.as(LengthUnit.Meter, _lastRoutedPartnerLatLng!, newPartner) > 25;
  }

  /// Fetches real driving road route from free public OSRM API (₹0 cost)
  /// so the rider glides naturally along actual streets & turns.
  Future<void> _fetchRealRoadRoute(LatLng from, LatLng to) async {
    if (_isFetchingRoute) return;
    if ((from.latitude - to.latitude).abs() < 0.00005 &&
        (from.longitude - to.longitude).abs() < 0.00005) {
      if (!_routeInitialLoadDone && mounted) {
        setState(() => _routeInitialLoadDone = true);
      }
      return;
    }
    _isFetchingRoute = true;
    _lastRoutedPartnerLatLng = from;
    try {
      final url = Uri.parse(
        'https://router.project-osrm.org/route/v1/driving/'
        '${from.longitude},${from.latitude};${to.longitude},${to.latitude}'
        '?overview=full&geometries=geojson',
      );
      final resp = await http.get(
        url,
        headers: const {'User-Agent': 'Flash2MartCustomerApp/1.0'},
      ).timeout(const Duration(seconds: 4));
      if (resp.statusCode == 200) {
        final data = jsonDecode(resp.body);
        if (data is Map &&
            data['routes'] is List &&
            (data['routes'] as List).isNotEmpty) {
          final coords = data['routes'][0]['geometry']['coordinates'];
          if (coords is List && coords.length >= 2) {
            final points = coords
                .map<LatLng>((c) => LatLng(
                      (c[1] as num).toDouble(),
                      (c[0] as num).toDouble(),
                    ))
                .toList();
            final routeObj = data['routes'][0];
            final num? rawDistM = routeObj['distance'] as num?;
            final num? rawDurS = routeObj['duration'] as num?;
            if (mounted) {
              setState(() {
                _osrmRoutePoints = points;
                _routeInitialLoadDone = true;
                if (rawDistM != null) _osrmDistanceKm = rawDistM.toDouble() / 1000.0;
                if (rawDurS != null) _osrmDurationMins = math.max(1, (rawDurS.toDouble() / 60.0).ceil());
                if (points.length >= 2) {
                  _animatedHeading = _bearingDegrees(points[0], points[1]);
                  _fromHeading = _animatedHeading;
                  _toHeading = _animatedHeading;
                }
              });
            }
          }
        }
      }
    } catch (_) {
      // Silently falls back to straight GPS polyline when OSRM is slow/offline
    } finally {
      _isFetchingRoute = false;
      if (!_routeInitialLoadDone && mounted) {
        setState(() => _routeInitialLoadDone = true);
      }
    }
  }

  String _formatLastUpdateLabel(DateTime? lastUpdate, bool hasLive) {
    if (!hasLive) return 'Live Bike Route Active';
    if (lastUpdate == null) return 'Live GPS Active';
    final int seconds = DateTime.now().difference(lastUpdate).inSeconds.abs();
    if (seconds < 20) return 'Live GPS • Updated just now';
    if (seconds < 60) return 'Live GPS • ${seconds}s ago';
    final int mins = seconds ~/ 60;
    if (mins < 60) return 'Live GPS • ${mins}m ago';
    return 'Live GPS Active';
  }

  @override
  Widget build(BuildContext context) {
    final model = widget.model;
    final List<Marker> markers = [];

    // 1. MART / STORE PIN
    markers.add(
      Marker(
        point: model.storeLatLng,
        width: 80,
        height: 60,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                color: const Color(0xFF00875A),
                borderRadius: BorderRadius.circular(6),
                boxShadow: const [
                  BoxShadow(color: Colors.black26, blurRadius: 3),
                ],
              ),
              child: const Text(
                'MART',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 8.5,
                  fontWeight: FontWeight.w900,
                ),
              ),
            ),
            const SizedBox(height: 2),
            Container(
              width: 34,
              height: 34,
              decoration: BoxDecoration(
                color: Colors.white,
                shape: BoxShape.circle,
                border: Border.all(color: const Color(0xFF00875A), width: 2.2),
                boxShadow: const [
                  BoxShadow(color: Colors.black26, blurRadius: 4),
                ],
              ),
              child: const Icon(
                Icons.storefront_rounded,
                color: Color(0xFF00875A),
                size: 20,
              ),
            ),
          ],
        ),
      ),
    );

    // 2. CUSTOMER LOCATION PIN ("YOUR LOCATION" pin chey)
    markers.add(
      Marker(
        point: model.customerLatLng,
        width: 85,
        height: 60,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                color: const Color(0xFF2563EB),
                borderRadius: BorderRadius.circular(6),
                boxShadow: const [
                  BoxShadow(color: Colors.black26, blurRadius: 3),
                ],
              ),
              child: const Text(
                'YOUR LOCATION',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 8,
                  fontWeight: FontWeight.w900,
                ),
              ),
            ),
            const SizedBox(height: 2),
            Container(
              width: 34,
              height: 34,
              decoration: BoxDecoration(
                color: Colors.white,
                shape: BoxShape.circle,
                border: Border.all(color: const Color(0xFF2563EB), width: 2.2),
                boxShadow: const [
                  BoxShadow(color: Colors.black26, blurRadius: 4),
                ],
              ),
              child: const Icon(
                Icons.person_pin_circle_rounded,
                color: Color(0xFF2563EB),
                size: 22,
              ),
            ),
          ],
        ),
      ),
    );

    // 3. DELIVERY PARTNER BIKE + RIDER + BAG PIN (Real road bearing & radar pulse)
    markers.add(
      Marker(
        point: _animatedPartnerLatLng,
        width: 68,
        height: 68,
        child: Stack(
          alignment: Alignment.center,
          children: [
            AnimatedBuilder(
              animation: _pulseController,
              builder: (context, _) {
                final t = _pulseController.value;
                final double size = 34 + (24 * t);
                final double alpha = 0.28 * (1.0 - t);
                return Container(
                  width: size,
                  height: size,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: const Color(0xFF00875A).withValues(alpha: alpha),
                  ),
                );
              },
            ),
            Transform.rotate(
              angle: (_animatedHeading * math.pi) / 180.0,
              child: Image.asset(
                'assets/icon/delivery_rider_pin.png',
                width: 48,
                height: 48,
                fit: BoxFit.contain,
                filterQuality: FilterQuality.high,
                errorBuilder: (context, error, stackTrace) {
                  return Container(
                    width: 40,
                    height: 40,
                    decoration: BoxDecoration(
                      color: const Color(0xFF00875A),
                      shape: BoxShape.circle,
                      border: Border.all(color: Colors.white, width: 2),
                    ),
                    child: const Icon(
                      Icons.delivery_dining_rounded,
                      color: Colors.white,
                      size: 22,
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );

    final Widget fullScreenMap = FlutterMap(
      mapController: _mapController,
      options: MapOptions(
        initialCenter: model.partnerLatLng,
        initialZoom: _currentZoom,
        minZoom: 3.0,
        maxZoom: 19.0,
        onPositionChanged: (pos, hasGesture) {
          if (hasGesture && _autoFollow) {
            setState(() => _autoFollow = false);
          }
        },
      ),
      children: [
        TileLayer(
          urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
          fallbackUrl: 'https://basemaps.cartocdn.com/rastertiles/voyager/{z}/{x}/{y}.png',
          userAgentPackageName: 'com.flash2mart.customer',
          maxZoom: 19,
        ),
        if (_osrmRoutePoints.length >= 2)
          PolylineLayer(
            polylines: [
              Polyline(
                points: _osrmRoutePoints,
                color: const Color(0x2E2563EB),
                strokeWidth: 6.5,
              ),
              Polyline(
                points: _osrmRoutePoints,
                color: const Color(0xFF2563EB),
                strokeWidth: 3.5,
              ),
            ],
          )
        else if (_routeInitialLoadDone)
          PolylineLayer(
            polylines: [
              Polyline(
                points: model.fullRoutePolyline,
                color: const Color(0xFF2563EB),
                strokeWidth: 2.8,
              ),
            ],
          ),
        MarkerLayer(markers: markers),
      ],
    );

    if (widget.fullScreenMode) {
      return Stack(
        fit: StackFit.expand,
        children: [
          fullScreenMap,
          if (!_routeInitialLoadDone)
            Positioned.fill(
              child: IgnorePointer(
                child: Container(
                  color: const Color(0x99FFFFFF),
                  alignment: const Alignment(0, -0.18),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(14),
                      boxShadow: const [
                        BoxShadow(color: Color(0x1A000000), blurRadius: 12),
                      ],
                    ),
                    child: const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2.3,
                            color: Color(0xFF00875A),
                          ),
                        ),
                        SizedBox(width: 10),
                        Text(
                          'Loading live road route...',
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w700,
                            color: Color(0xFF0F172A),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          if (_routeInitialLoadDone && _osrmDurationMins != null && !model.isDelivered)
            Positioned(
              top: MediaQuery.of(context).padding.top + 66,
              right: 14,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
                decoration: BoxDecoration(
                  color: const Color(0xFF0F172A).withValues(alpha: 0.9),
                  borderRadius: BorderRadius.circular(999),
                  boxShadow: const [BoxShadow(color: Color(0x26000000), blurRadius: 8)],
                ),
                child: Text(
                  '~$_osrmDurationMins min • ${(_osrmDistanceKm ?? model.totalRouteDistanceKm).toStringAsFixed(1)} km',
                  style: const TextStyle(color: Colors.white, fontSize: 11.5, fontWeight: FontWeight.w700),
                ),
              ),
            ),
          // Floating Fit Route & Follow Rider buttons right above bottom sheet
          Positioned(
            right: 14,
            bottom: MediaQuery.of(context).size.height * 0.37,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                FloatingActionButton.small(
                  heroTag: 'track_fit_route_fab',
                  backgroundColor: Colors.white,
                  foregroundColor: const Color(0xFF2563EB),
                  elevation: 3,
                  tooltip: 'Fit Route',
                  onPressed: _fitAllRouteBounds,
                  child: const Icon(Icons.alt_route_rounded, size: 19),
                ),
                const SizedBox(height: 8),
                FloatingActionButton.small(
                  heroTag: 'track_recenter_fab',
                  backgroundColor: Colors.white,
                  foregroundColor: _autoFollow ? const Color(0xFF00875A) : const Color(0xFF475569),
                  elevation: 3,
                  tooltip: 'Follow Rider',
                  onPressed: _recenterPartner,
                  child: const Icon(Icons.my_location_rounded, size: 19),
                ),
              ],
            ),
          ),
        ],
      );
    }

    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFFE2E8F0)),
        boxShadow: const [
          BoxShadow(
            color: Color(0x0A000000),
            blurRadius: 8,
            offset: Offset(0, 2),
          ),
        ],
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          // Dynamic Real-Time Bike Delivery Estimate Header Bar
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: model.isDelivered
                  ? const Color(0xFFF0FDF4)
                  : const Color(0xFFEFF6FF),
              border: Border(
                bottom: BorderSide(
                  color: model.isDelivered
                      ? const Color(0xFFBBF7D0)
                      : const Color(0xFFBFDBFE),
                ),
              ),
            ),
            child: Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(7),
                  decoration: BoxDecoration(
                    color: model.isDelivered
                        ? const Color(0xFFDCFCE7)
                        : const Color(0xFFDBEAFE),
                    shape: BoxShape.circle,
                  ),
                  child: Icon(
                    model.isDelivered
                        ? Icons.check_circle_rounded
                        : Icons.two_wheeler_rounded,
                    color: model.isDelivered
                        ? const Color(0xFF16A34A)
                        : const Color(0xFF2563EB),
                    size: 20,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              model.isDelivered
                                  ? 'Order Delivered'
                                  : 'Arriving in ~${model.estimatedBikeMinutes} Mins by Bike',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 14.5,
                                fontWeight: FontWeight.w900,
                                color: model.isDelivered
                                    ? const Color(0xFF15803D)
                                    : const Color(0xFF1D4ED8),
                              ),
                            ),
                          ),
                          const SizedBox(width: 6),
                          if (!model.isDelivered)
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: const Color(0xFF2563EB),
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: Text(
                                '${model.totalRouteDistanceKm.toStringAsFixed(1)} km',
                                style: const TextStyle(
                                  fontSize: 9.5,
                                  fontWeight: FontWeight.bold,
                                  color: Colors.white,
                                ),
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: 2),
                      Text(
                        model.etaSubtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11.5,
                          color: model.isDelivered
                              ? const Color(0xFF16A34A)
                              : const Color(0xFF3B82F6),
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),

          // Interactive Map: height 250 with CORS-free Web Tile Provider & Blue Route Line
          SizedBox(
            height: 250,
            width: double.infinity,
            child: Container(
              color: const Color(0xFFE2E8F0), // Clean placeholder background
              child: Stack(
                children: [
                  FlutterMap(
                    mapController: _mapController,
                    options: MapOptions(
                      initialCenter: model.partnerLatLng,
                      initialZoom: _currentZoom,
                      minZoom: 3.0,
                      maxZoom: 19.0,
                      onPositionChanged: (pos, hasGesture) {
                        if (hasGesture && _autoFollow) {
                          setState(() => _autoFollow = false);
                        }
                      },
                    ),
                    children: [
                      // Reliable, CORS-enabled TileLayer with native image loading
                      TileLayer(
                        urlTemplate:
                            'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                        fallbackUrl:
                            'https://basemaps.cartocdn.com/rastertiles/voyager/{z}/{x}/{y}.png',
                        userAgentPackageName: 'com.flash2mart.customer',
                        maxZoom: 19,
                      ),

                      // Slim Real-Street Blue Route Line (only shown once route is ready — no straight-line flash)
                      if (_osrmRoutePoints.length >= 2)
                        PolylineLayer(
                          polylines: [
                            // Subtle outer casing
                            Polyline(
                              points: _osrmRoutePoints,
                              color: const Color(0x2E2563EB),
                              strokeWidth: 6.5,
                            ),
                            // Crisp small blue street line
                            Polyline(
                              points: _osrmRoutePoints,
                              color: const Color(0xFF2563EB),
                              strokeWidth: 3.4,
                            ),
                          ],
                        )
                      else if (_routeInitialLoadDone)
                        PolylineLayer(
                          polylines: [
                            Polyline(
                              points: model.fullRoutePolyline,
                              color: const Color(0xFF2563EB),
                              strokeWidth: 2.8,
                            ),
                          ],
                        ),

                      // 3 Pins (Partner Bike + Mart + Customer Location Pin)
                      MarkerLayer(markers: markers),
                    ],
                  ),

                  // Clean circular loading overlay until real road route is ready
                  if (!_routeInitialLoadDone)
                    Positioned.fill(
                      child: Container(
                        color: const Color(0xCCFFFFFF),
                        alignment: Alignment.center,
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                          decoration: BoxDecoration(
                            color: Colors.white,
                            borderRadius: BorderRadius.circular(14),
                            boxShadow: const [
                              BoxShadow(color: Color(0x1A000000), blurRadius: 12),
                            ],
                          ),
                          child: const Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2.3,
                                  color: Color(0xFF00875A),
                                ),
                              ),
                              SizedBox(width: 10),
                              Text(
                                'Loading live road route...',
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w700,
                                  color: Color(0xFF0F172A),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),

                  // Top-Right live OSRM ETA & Distance pill when available
                  if (_routeInitialLoadDone && _osrmDurationMins != null && !model.isDelivered)
                    Positioned(
                      top: 10,
                      right: 10,
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
                        decoration: BoxDecoration(
                          color: const Color(0xFF0F172A).withValues(alpha: 0.88),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          '~$_osrmDurationMins min • ${(_osrmDistanceKm ?? model.totalRouteDistanceKm).toStringAsFixed(1)} km',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 10.5,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ),

                  // Top-Left Live Status Badge
                  Positioned(
                    top: 10,
                    left: 10,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 5),
                      decoration: BoxDecoration(
                        color: const Color(0xF0FFFFFF),
                        borderRadius: BorderRadius.circular(20),
                        boxShadow: const [
                          BoxShadow(color: Colors.black12, blurRadius: 4),
                        ],
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            width: 8,
                            height: 8,
                            decoration: BoxDecoration(
                              color: model.hasLivePartnerLocation
                                  ? const Color(0xFF16A34A)
                                  : const Color(0xFF2563EB),
                              shape: BoxShape.circle,
                            ),
                          ),
                          const SizedBox(width: 6),
                          Text(
                            _formatLastUpdateLabel(
                              model.lastLocationUpdate,
                              model.hasLivePartnerLocation,
                            ),
                            style: const TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                              color: Color(0xFF1E293B),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),

                  // Top-Right Zoom Controls (+ / -)
                  Positioned(
                    top: 10,
                    right: 10,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Material(
                          color: Colors.white,
                          shape: const CircleBorder(),
                          elevation: 2,
                          child: InkWell(
                            onTap: _zoomIn,
                            customBorder: const CircleBorder(),
                            child: const Padding(
                              padding: EdgeInsets.all(7),
                              child: Icon(Icons.add_rounded,
                                  size: 18, color: Color(0xFF1E293B)),
                            ),
                          ),
                        ),
                        const SizedBox(height: 6),
                        Material(
                          color: Colors.white,
                          shape: const CircleBorder(),
                          elevation: 2,
                          child: InkWell(
                            onTap: _zoomOut,
                            customBorder: const CircleBorder(),
                            child: const Padding(
                              padding: EdgeInsets.all(7),
                              child: Icon(Icons.remove_rounded,
                                  size: 18, color: Color(0xFF1E293B)),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),

                  // Bottom-Right Controls: "Fit Route" + "Re-center"
                  Positioned(
                    bottom: 10,
                    right: 10,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Material(
                          color: Colors.white,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10),
                            side: const BorderSide(color: Color(0xFFE2E8F0)),
                          ),
                          elevation: 2,
                          child: InkWell(
                            onTap: _fitAllRouteBounds,
                            borderRadius: BorderRadius.circular(10),
                            child: const Padding(
                              padding: EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 6,
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.route_rounded,
                                    size: 15,
                                    color: Color(0xFF2563EB),
                                  ),
                                  SizedBox(width: 4),
                                  Text(
                                    'Fit Route',
                                    style: TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.bold,
                                      color: Color(0xFF2563EB),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Material(
                          color: Colors.white,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10),
                            side: const BorderSide(color: Color(0xFFE2E8F0)),
                          ),
                          elevation: 2,
                          child: InkWell(
                            onTap: _recenterPartner,
                            borderRadius: BorderRadius.circular(10),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 6,
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.my_location_rounded,
                                    size: 16,
                                    color: _autoFollow
                                        ? const Color(0xFF16A34A)
                                        : const Color(0xFF475569),
                                  ),
                                  const SizedBox(width: 4),
                                  Text(
                                    _autoFollow ? 'Tracking' : 'Center',
                                    style: TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.bold,
                                      color: _autoFollow
                                          ? const Color(0xFF16A34A)
                                          : const Color(0xFF475569),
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
                ],
              ),
            ),
          ),

          // Delivery Partner Details Bar
          _DeliveryPartnerBar(
            model: model,
            onCallPartner: widget.onCallPartner,
          ),
        ],
      ),
    );
  }
}

class _DeliveryPartnerBar extends StatelessWidget {
  final OrderTrackingModel model;
  final Future<void> Function(String phoneNumber) onCallPartner;

  const _DeliveryPartnerBar({
    required this.model,
    required this.onCallPartner,
  });

  @override
  Widget build(BuildContext context) {
    if (model.deliveryPartnerId.isEmpty) {
      return _buildPartnerRow(
        name: model.fallbackPartnerName.isNotEmpty
            ? model.fallbackPartnerName
            : 'Assigning Delivery Partner...',
        subtitle: model.fallbackPartnerPhone.isNotEmpty
            ? '${model.fallbackPartnerRating} ★ • Verified Partner'
            : 'Partner will collect items from Mart then deliver to you',
        phone: model.fallbackPartnerPhone,
        photoUrl: model.fallbackPartnerPhoto,
      );
    }

    return StreamBuilder<DocumentSnapshot>(
      stream: FirebaseFirestore.instance
          .collection('delivery_partners')
          .doc(model.deliveryPartnerId)
          .snapshots(),
      builder: (context, snapshot) {
        final Map<String, dynamic> pData =
            (snapshot.data?.data() as Map<String, dynamic>?) ?? {};

        final String resolvedName = (pData['fullName'] ??
                pData['name'] ??
                (model.fallbackPartnerName.isNotEmpty
                    ? model.fallbackPartnerName
                    : 'Delivery Partner'))
            .toString()
            .trim();

        String resolvedPhone = '';
        for (final cand in [
          pData['phone'],
          pData['phoneNumber'],
          pData['mobile'],
          model.fallbackPartnerPhone,
        ]) {
          final v = (cand ?? '').toString().trim();
          if (v.isNotEmpty) {
            resolvedPhone = v;
            break;
          }
        }

        final String resolvedPhoto = (pData['photoUrl'] ??
                pData['profileImage'] ??
                model.fallbackPartnerPhoto)
            .toString()
            .trim();

        final String vehicleType =
            (pData['vehicleType'] ?? 'Bike').toString().trim();
        final String vehicleNo =
            (pData['vehicleNumber'] ?? model.fallbackVehicleNumber)
                .toString()
                .trim();
        final String vehicleBadge =
            vehicleNo.isNotEmpty ? '$vehicleType • $vehicleNo' : vehicleType;

        return _buildPartnerRow(
          name: resolvedName,
          subtitle: '${model.fallbackPartnerRating} ★ • $vehicleBadge',
          phone: resolvedPhone,
          photoUrl: resolvedPhoto,
        );
      },
    );
  }

  Widget _buildPartnerRow({
    required String name,
    required String subtitle,
    required String phone,
    required String photoUrl,
  }) {
    final bool hasValidPhone =
        phone.replaceAll(RegExp(r'[^\d+]'), '').isNotEmpty;

    return Padding(
      padding: const EdgeInsets.all(12),
      child: Row(
        children: [
          CircleAvatar(
            radius: 22,
            backgroundColor: const Color(0x1A00875A),
            backgroundImage:
                photoUrl.isNotEmpty ? NetworkImage(photoUrl) : null,
            child: photoUrl.isEmpty
                ? const Icon(
                    Icons.delivery_dining_rounded,
                    color: Color(0xFF00875A),
                    size: 24,
                  )
                : null,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  name,
                  style: const TextStyle(
                    fontWeight: FontWeight.bold,
                    fontSize: 14,
                    color: Color(0xFF1E293B),
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  style: const TextStyle(
                    fontSize: 11.5,
                    color: Color(0xFF64748B),
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
          if (hasValidPhone)
            InkWell(
              onTap: () => onCallPartner(phone),
              borderRadius: BorderRadius.circular(50),
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
                decoration: BoxDecoration(
                  color: const Color(0xFF16A34A),
                  borderRadius: BorderRadius.circular(24),
                ),
                child: const Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.phone_in_talk_rounded,
                      color: Colors.white,
                      size: 16,
                    ),
                    SizedBox(width: 6),
                    Text(
                      'Call',
                      style: TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.bold,
                        fontSize: 12.5,
                      ),
                    ),
                  ],
                ),
              ),
            )
          else
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: const Color(0xFFF1F5F9),
                borderRadius: BorderRadius.circular(20),
              ),
              child: const Text(
                'Assigning...',
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: Color(0xFF64748B),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
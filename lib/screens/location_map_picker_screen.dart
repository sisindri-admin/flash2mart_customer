import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';

import '../services/app_preload_cache.dart';

class LocationMapPickerResult {
  final double latitude;
  final double longitude;
  final String address;

  const LocationMapPickerResult({
    required this.latitude,
    required this.longitude,
    required this.address,
  });
}

/// Swiggy-style interactive Pin-Drop Map Picker using free OpenStreetMap
/// (`flutter_map`) + dual reverse-geocoding (Android Placemark + Nominatim).
class LocationMapPickerScreen extends StatefulWidget {
  final double initialLat;
  final double initialLng;
  final String? initialAddress;

  const LocationMapPickerScreen({
    super.key,
    required this.initialLat,
    required this.initialLng,
    this.initialAddress,
  });

  @override
  State<LocationMapPickerScreen> createState() =>
      _LocationMapPickerScreenState();
}

class _LocationMapPickerScreenState extends State<LocationMapPickerScreen> {
  final MapController _mapController = MapController();
  Timer? _debounce;

  late LatLng _selectedPoint;
  String _resolvedAddress = 'Move map to pin your exact doorstep...';
  bool _isResolving = false;
  bool _isDragging = false;
  bool _isLocatingGps = false;

  @override
  void initState() {
    super.initState();
    _selectedPoint = LatLng(widget.initialLat, widget.initialLng);
    if ((widget.initialAddress ?? '').trim().isNotEmpty) {
      _resolvedAddress = widget.initialAddress!.trim();
    }
    _resolvePoint(_selectedPoint);
  }

  @override
  void dispose() {
    _debounce?.cancel();
    super.dispose();
  }

  void _onMapPositionChanged(MapCamera camera, bool hasGesture) {
    final center = camera.center;
    _selectedPoint = center;
    if (hasGesture && !_isDragging) {
      setState(() => _isDragging = true);
    }
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 500), () {
      if (!mounted) return;
      setState(() => _isDragging = false);
      _resolvePoint(center);
    });
  }

  Future<void> _resolvePoint(LatLng point) async {
    if (mounted) {
      setState(() => _isResolving = true);
    }
    final addr = await AppPreloadCache.reverseGeocodeFullAddress(
      point.latitude,
      point.longitude,
    );
    if (!mounted) return;
    setState(() {
      _resolvedAddress = (addr != null && addr.trim().isNotEmpty)
          ? addr
          : '${point.latitude.toStringAsFixed(5)}, ${point.longitude.toStringAsFixed(5)}';
      _isResolving = false;
    });
  }

  Future<void> _moveToCurrentGps() async {
    if (_isLocatingGps) return;
    setState(() => _isLocatingGps = true);
    try {
      bool serviceOn = await Geolocator.isLocationServiceEnabled();
      if (!serviceOn) {
        await Geolocator.openLocationSettings();
        await Future.delayed(const Duration(milliseconds: 500));
        serviceOn = await Geolocator.isLocationServiceEnabled();
      }
      if (!serviceOn) {
        setState(() => _isLocatingGps = false);
        return;
      }

      LocationPermission perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.denied) {
        perm = await Geolocator.requestPermission();
      }
      if (perm == LocationPermission.denied ||
          perm == LocationPermission.deniedForever) {
        setState(() => _isLocatingGps = false);
        return;
      }

      final pos = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          timeLimit: Duration(seconds: 5),
        ),
      );
      final target = LatLng(pos.latitude, pos.longitude);
      _selectedPoint = target;
      _mapController.move(target, 17.5);
      await _resolvePoint(target);
    } catch (_) {}
    if (mounted) {
      setState(() => _isLocatingGps = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.white,
      appBar: AppBar(
        backgroundColor: Colors.white,
        elevation: 0.5,
        foregroundColor: const Color(0xFF0F172A),
        title: const Text(
          'Pin Delivery Location',
          style: TextStyle(fontSize: 16.5, fontWeight: FontWeight.w800),
        ),
      ),
      body: Stack(
        children: [
          // Free OpenStreetMap interactive canvas
          FlutterMap(
            mapController: _mapController,
            options: MapOptions(
              initialCenter: _selectedPoint,
              initialZoom: 17.0,
              minZoom: 12.0,
              maxZoom: 19.0,
              onPositionChanged: _onMapPositionChanged,
            ),
            children: [
              TileLayer(
                urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                userAgentPackageName: 'com.flash2mart.customer',
              ),
            ],
          ),

          // Center Swiggy-style Pin with animated lift when dragging
          IgnorePointer(
            child: Center(
              child: Padding(
                padding: const EdgeInsets.only(bottom: 42),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 5,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xFF0F172A),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: const Text(
                        'Your order will be delivered here',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 10.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    const SizedBox(height: 4),
                    AnimatedContainer(
                      duration: const Duration(milliseconds: 180),
                      transform: Matrix4.translationValues(
                        0,
                        _isDragging ? -12 : 0,
                        0,
                      ),
                      child: const Icon(
                        Icons.location_on_rounded,
                        color: Color(0xFF00875A),
                        size: 46,
                        shadows: [
                          Shadow(
                            color: Color(0x44000000),
                            blurRadius: 8,
                            offset: Offset(0, 4),
                          ),
                        ],
                      ),
                    ),
                    // Tiny dot shadow under pin
                    AnimatedContainer(
                      duration: const Duration(milliseconds: 180),
                      width: _isDragging ? 14 : 8,
                      height: _isDragging ? 5 : 4,
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.25),
                        borderRadius: BorderRadius.circular(999),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),

          // Floating "Use My GPS" button above bottom card
          Positioned(
            right: 16,
            bottom: 204,
            child: FloatingActionButton.extended(
              heroTag: 'map_picker_gps_fab',
              backgroundColor: Colors.white,
              foregroundColor: const Color(0xFF00875A),
              elevation: 4,
              onPressed: _moveToCurrentGps,
              icon: _isLocatingGps
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Color(0xFF00875A),
                      ),
                    )
                  : const Icon(Icons.my_location_rounded, size: 18),
              label: const Text(
                'Current GPS',
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800),
              ),
            ),
          ),

          // Bottom Address Confirmation Card
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: Container(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 20),
              decoration: const BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
                boxShadow: [
                  BoxShadow(
                    color: Color(0x22000000),
                    blurRadius: 16,
                    offset: Offset(0, -4),
                  ),
                ],
              ),
              child: SafeArea(
                top: false,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        const Icon(
                          Icons.near_me_rounded,
                          color: Color(0xFF00875A),
                          size: 18,
                        ),
                        const SizedBox(width: 6),
                        const Text(
                          'Deliver to',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w800,
                            color: Color(0xFF059669),
                          ),
                        ),
                        const Spacer(),
                        if (_isResolving)
                          const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Color(0xFF00875A),
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(
                      _resolvedAddress,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 13.5,
                        height: 1.35,
                        fontWeight: FontWeight.w700,
                        color: Color(0xFF0F172A),
                      ),
                    ),
                    const SizedBox(height: 14),
                    SizedBox(
                      width: double.infinity,
                      height: 48,
                      child: ElevatedButton(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: const Color(0xFF00875A),
                          foregroundColor: Colors.white,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                        onPressed: _isResolving
                            ? null
                            : () {
                                Navigator.pop(
                                  context,
                                  LocationMapPickerResult(
                                    latitude: _selectedPoint.latitude,
                                    longitude: _selectedPoint.longitude,
                                    address: _resolvedAddress,
                                  ),
                                );
                              },
                        child: const Text(
                          'CONFIRM PIN LOCATION',
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w800,
                            letterSpacing: 0.4,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

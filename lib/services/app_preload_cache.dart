import 'dart:convert';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:geocoding/geocoding.dart';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;

/// Shared in-memory preload cache populated during SplashScreen
/// so HomeScreen & Explore screens render products, categories,
/// banners & fresh live GPS full address on frame 1 with zero delay.
class AppPreloadCache {
  static List<QueryDocumentSnapshot> products = const [];
  static List<QueryDocumentSnapshot> categories = const [];
  static List<QueryDocumentSnapshot> banners = const [];
  static List<QueryDocumentSnapshot> offers = const [];

  static String? address;
  static double? lat;
  static double? lng;
  static bool catalogLoaded = false;

  static final RegExp _plusCodeRegex = RegExp(r'^[A-Z0-9]{4}\+[A-Z0-9]{2,}');

  static bool _isUsefulSegment(String value) {
    final s = value.trim();
    if (s.isEmpty) return false;
    if (_plusCodeRegex.hasMatch(s.toUpperCase())) return false;
    if (s.toLowerCase() == 'unnamed road') return false;
    return true;
  }

  static void _addUnique(List<String> list, String? raw) {
    if (raw == null) return;
    final cleaned = raw.trim();
    if (!_isUsefulSegment(cleaned)) return;
    final lower = cleaned.toLowerCase();
    final alreadyExists = list.any((item) {
      final il = item.toLowerCase();
      return il == lower || il.contains(lower) || lower.contains(il);
    });
    if (!alreadyExists) {
      list.add(cleaned);
    }
  }

  /// Combines Android Placemark (all fields: subThoroughfare, name, thoroughfare,
  /// street, subLocality, locality, postalCode) with free OpenStreetMap Nominatim
  /// reverse-geocoding for accurate Indian Door No / Colony / Nagar detection.
  static Future<String?> reverseGeocodeFullAddress(
    double latitude,
    double longitude,
  ) async {
    Future<List<String>> fetchAndroidGeocoderParts() async {
      final parts = <String>[];
      try {
        final placemarks = await placemarkFromCoordinates(latitude, longitude)
            .timeout(const Duration(seconds: 4));
        if (placemarks.isNotEmpty) {
          final p = placemarks.first;
          // Exact Door No / House No & Building Name first
          _addUnique(parts, p.subThoroughfare);
          _addUnique(parts, p.name);
          // Road / Colony Name
          _addUnique(parts, p.thoroughfare);
          _addUnique(parts, p.street);
          // Area / Nagar / City / Pincode
          _addUnique(parts, p.subLocality);
          _addUnique(parts, p.locality);
          _addUnique(parts, p.postalCode);
        }
      } catch (_) {}
      return parts;
    }

    Future<List<String>> fetchNominatimParts() async {
      final parts = <String>[];
      try {
        final uri = Uri.parse(
          'https://nominatim.openstreetmap.org/reverse?format=jsonv2&lat=$latitude&lon=$longitude&zoom=18&addressdetails=1',
        );
        final resp = await http.get(
          uri,
          headers: const {
            'User-Agent': 'Flash2MartCustomerApp/1.0 (flash2mart@app.local)',
            'Accept-Language': 'en',
          },
        ).timeout(const Duration(seconds: 4));

        if (resp.statusCode == 200) {
          final decoded = jsonDecode(resp.body);
          if (decoded is Map<String, dynamic>) {
            final addr = decoded['address'];
            if (addr is Map<String, dynamic>) {
              _addUnique(parts, addr['house_number']?.toString());
              _addUnique(parts, addr['building']?.toString());
              _addUnique(parts, addr['road']?.toString());
              _addUnique(parts, addr['residential']?.toString());
              _addUnique(parts, addr['neighbourhood']?.toString());
              _addUnique(parts, addr['suburb']?.toString());
              _addUnique(parts, addr['quarter']?.toString());
              _addUnique(
                parts,
                (addr['city'] ?? addr['town'] ?? addr['village'] ?? addr['county'])
                    ?.toString(),
              );
              _addUnique(parts, addr['postcode']?.toString());
            }
            if (parts.isEmpty && decoded['display_name'] != null) {
              final raw = decoded['display_name'].toString();
              for (final seg in raw.split(',').take(5)) {
                _addUnique(parts, seg);
              }
            }
          }
        }
      } catch (_) {}
      return parts;
    }

    final results = await Future.wait([
      fetchAndroidGeocoderParts(),
      fetchNominatimParts(),
    ]);

    final androidParts = results[0];
    final osmParts = results[1];

    // Smart merge: prefer richer OSM colony/road/door data and enrich with Android fields
    final merged = <String>[];
    if (osmParts.length >= androidParts.length) {
      for (final p in osmParts) {
        _addUnique(merged, p);
      }
      for (final p in androidParts) {
        _addUnique(merged, p);
      }
    } else {
      for (final p in androidParts) {
        _addUnique(merged, p);
      }
      for (final p in osmParts) {
        _addUnique(merged, p);
      }
    }

    if (merged.isEmpty) {
      return '${latitude.toStringAsFixed(4)}, ${longitude.toStringAsFixed(4)}';
    }
    return merged.join(', ');
  }

  /// Loads products, categories, banners & offers in parallel.
  /// Exits immediately as soon as Firestore responds (hard cap: [timeout]).
  static Future<void> preloadCatalog({
    Duration timeout = const Duration(seconds: 9),
  }) async {
    Future<List<QueryDocumentSnapshot>> safeGet(
      Future<QuerySnapshot> query,
    ) async {
      try {
        final snap = await query.timeout(timeout);
        return snap.docs;
      } catch (_) {
        return const [];
      }
    }

    try {
      final results = await Future.wait([
        safeGet(
          FirebaseFirestore.instance
              .collection('products')
              .where('isApproved', isEqualTo: true)
              .get(),
        ),
        safeGet(FirebaseFirestore.instance.collection('categories').get()),
        safeGet(FirebaseFirestore.instance.collection('banners').get()),
        safeGet(FirebaseFirestore.instance.collection('offers').get()),
      ]);

      if (results[0].isNotEmpty) products = results[0];
      if (results[1].isNotEmpty) categories = results[1];
      if (results[2].isNotEmpty) banners = results[2];
      if (results[3].isNotEmpty) offers = results[3];
      catalogLoaded = products.isNotEmpty || categories.isNotEmpty;
    } catch (_) {}
  }

  /// Always fetches a fresh live GPS position and full address
  /// (Door No, Colony, Area, City, Pincode) on every app open.
  static Future<String?> resolveLocation({
    bool promptServiceIfOff = false,
  }) async {
    try {
      bool serviceEnabled = await Geolocator.isLocationServiceEnabled();
      if (!serviceEnabled && promptServiceIfOff) {
        await Geolocator.openLocationSettings();
        await Future.delayed(const Duration(milliseconds: 500));
        serviceEnabled = await Geolocator.isLocationServiceEnabled();
      }
      if (!serviceEnabled) return null;

      LocationPermission perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.denied) {
        perm = await Geolocator.requestPermission();
      }
      if (perm == LocationPermission.denied ||
          perm == LocationPermission.deniedForever) {
        return null;
      }

      Position? pos;
      try {
        pos = await Geolocator.getCurrentPosition(
          locationSettings: const LocationSettings(
            accuracy: LocationAccuracy.high,
            timeLimit: Duration(seconds: 4),
          ),
        );
      } catch (_) {
        pos = await Geolocator.getLastKnownPosition();
      }

      if (pos == null) return null;

      lat = pos.latitude;
      lng = pos.longitude;

      final fullAddr = await reverseGeocodeFullAddress(
        pos.latitude,
        pos.longitude,
      );
      if (fullAddr != null && fullAddr.trim().isNotEmpty) {
        address = fullAddr;
      }
      return address;
    } catch (_) {
      return address;
    }
  }

  /// Pre-decodes the first [maxImages] product thumbnails into Flutter's
  /// ImageCache so HomeScreen opens with crisp visible photos on frame 1.
  static Future<void> prewarmProductImages(
    BuildContext context, {
    int maxImages = 8,
  }) async {
    if (products.isEmpty) return;
    final List<Future<void>> tasks = [];
    int count = 0;

    for (final doc in products) {
      if (count >= maxImages) break;
      final data = doc.data() as Map<String, dynamic>?;
      if (data == null) continue;

      String raw = (data['imageUrl'] ?? data['imageBase64'] ?? data['image'] ?? '')
          .toString()
          .trim();
      if (raw.isEmpty && data['images'] is List && (data['images'] as List).isNotEmpty) {
        raw = data['images'][0].toString().trim();
      }
      if (raw.isEmpty) continue;

      ImageProvider? provider;
      if (raw.startsWith('http://') || raw.startsWith('https://')) {
        provider = NetworkImage(raw);
      } else {
        try {
          final clean = raw.contains(',') ? raw.split(',').last : raw;
          final bytes = base64Decode(clean.trim());
          provider = MemoryImage(bytes);
        } catch (_) {}
      }

      if (provider != null) {
        count++;
        tasks.add(
          precacheImage(provider, context).catchError((_) {}),
        );
      }
    }

    if (tasks.isEmpty) return;
    try {
      await Future.wait(tasks).timeout(const Duration(milliseconds: 1600));
    } catch (_) {}
  }
}

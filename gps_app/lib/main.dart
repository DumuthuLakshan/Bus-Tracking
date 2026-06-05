import 'dart:async';
import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart';

void main() => runApp(const MyApp());

class MyApp extends StatefulWidget {
  const MyApp({Key? key}) : super(key: key);
  @override State<MyApp> createState() => _MyAppState();
}

class _MyAppState extends State<MyApp> {
  StreamSubscription<Position>? _sub;
  Position? _pos;
  String _status = 'Initializing...';

  @override
  void initState() {
    super.initState();
    _start();
  }

  Future<void> _start() async {
    final serviceEnabled = await Geolocator.isLocationServiceEnabled();
    if (!serviceEnabled) {
      setState(() => _status = 'Location services disabled');
      return;
    }
    LocationPermission permission = await Geolocator.checkPermission();
    if (permission == LocationPermission.denied) {
      permission = await Geolocator.requestPermission();
      if (permission == LocationPermission.denied) {
        setState(() => _status = 'Permission denied');
        return;
      }
    }
    if (permission == LocationPermission.deniedForever) {
      setState(() => _status = 'Permission denied forever');
      return;
    }

    setState(() => _status = 'Listening...');
    _sub = Geolocator.getPositionStream(
      locationSettings: const LocationSettings(
        accuracy: LocationAccuracy.best,
        distanceFilter: 5,
      ),
    ).listen((p) {
      setState(() {
        _pos = p;
        _status = 'Got update';
      });
      // optional: POST to backend here
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final lat = _pos?.latitude?.toStringAsFixed(6) ?? '—';
    final lon = _pos?.longitude?.toStringAsFixed(6) ?? '—';
    final acc = _pos != null ? '${_pos!.accuracy} m' : '—';
    final ts = _pos?.timestamp?.toIso8601String() ?? '—';

    return MaterialApp(
      home: Scaffold(
        appBar: AppBar(title: const Text('GPS Details')),
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('Status: $_status'),
              const SizedBox(height: 12),
              Text('Latitude: $lat'),
              Text('Longitude: $lon'),
              Text('Accuracy: $acc'),
              Text('Timestamp: $ts'),
            ],
          ),
        ),
      ),
    );
  }
}
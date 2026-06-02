import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart' as gmaps;
import 'package:geolocator/geolocator.dart';
import 'firebase_options.dart';
import 'package:intl/intl.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Firebase.initializeApp(
    options: DefaultFirebaseOptions.currentPlatform,
  );
  runApp(const BusTrackerApp());
}

class BusTrackerApp extends StatelessWidget {
  const BusTrackerApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Bus Location Tracker',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        brightness: Brightness.dark,
        primaryColor: const Color(0xFF2196F3),
        scaffoldBackgroundColor: const Color(0xFF0B1F3A),
        cardColor: const Color(0xFF102A52),
        colorScheme: const ColorScheme.dark(
          primary: Color(0xFF2196F3),
          secondary: Color(0xFF03A9F4),
          surface: Color(0xFF102A52),
        ),
      ),
      home: const TrackerDashboardScreen(),
    );
  }
}

/* ------------------- STOPS MODEL & DATA ------------------- */
class BusStop {
  final String id;
  final String name;
  final double latitude;
  final double longitude;
  final String nextstop;
  final String laststop;

  BusStop({
    required this.id,
    required this.name,
    required this.latitude,
    required this.longitude,
    required this.nextstop,
    required this.laststop,
  });

  factory BusStop.fromFirestore(String id, Map<String, dynamic> data) {
    return BusStop(
      id: id,
      name: data['Name'] ?? 'Unknown',
      latitude: (data['latitude'] as num?)?.toDouble() ?? 0.0,
      longitude: (data['longitude'] as num?)?.toDouble() ?? 0.0,
      nextstop: data['nextstop'] ?? 'No',
      laststop: data['laststop'] ?? 'No',
    );
  }
}

/* ------------------- MAIN DASHBOARD ------------------- */
class TrackerDashboardScreen extends StatefulWidget {
  const TrackerDashboardScreen({super.key});

  @override
  State<TrackerDashboardScreen> createState() => _TrackerDashboardScreenState();
}

class _TrackerDashboardScreenState extends State<TrackerDashboardScreen> {
  // Database states
  List<Map<String, dynamic>> _buses = [];
  String? _selectedBusId;
  String? _selectedBusNumber;
  String? _selectedBusRoute;
  bool _loadingBuses = true;

  List<BusStop> _stops = [];
  bool _loadingStops = true;

  // Tracking states
  bool _isSimulationMode = true;
  bool _isTrackingActive = false;
  Position? _currentGpsPosition;
  double _simulatedPercentage = 0.0; // 0.0 to 100.0 along the route path
  Timer? _simulationTimer;
  StreamSubscription<Position>? _gpsSubscription;

  // Current calculated coordinates
  double _currentLatitude = 8.3609;
  double _currentLongitude = 80.5034;

  // Geofencing states
  String? _lastTriggeredStopId;
  double _geofenceRadiusMeters = 150.0; // 150m proximity trigger
  List<String> _consoleLogs = [];

  // Map settings
  gmaps.GoogleMapController? _gmapsController;
  final Set<gmaps.Marker> _gmapsMarkers = {};
  final Set<gmaps.Polyline> _gmapsPolylines = {};

  @override
  void initState() {
    super.initState();
    _addLog("System initialized. Welcome to Bus Tracker Console.");
    _fetchBuses();
    _fetchAndSeedStops();
  }

  @override
  void dispose() {
    _simulationTimer?.cancel();
    _gpsSubscription?.cancel();
    super.dispose();
  }

  /* ------------------- DATABASE & SEEDING FUNCTIONS ------------------- */
  Future<void> _fetchBuses() async {
    try {
      final snap = await FirebaseFirestore.instance.collection('Buses').get();
      final fetched = snap.docs.map((doc) {
        final d = doc.data();
        return {
          'id': doc.id,
          'BusNumber': d['BusNumber'] ?? 'Unknown',
          'Route': d['Route'] ?? 'Unknown',
          'status': d['status'] ?? '',
        };
      }).toList();

      setState(() {
        _buses = fetched;
        if (fetched.isNotEmpty) {
          _selectedBusId = fetched.first['id'];
          _selectedBusNumber = fetched.first['BusNumber'];
          _selectedBusRoute = fetched.first['Route'];
        }
        _loadingBuses = false;
      });
      _addLog("Fetched ${_buses.length} buses from Firestore.");
    } catch (e) {
      _addLog("Error fetching buses: $e");
      setState(() => _loadingBuses = false);
    }
  }

  Future<void> _fetchAndSeedStops() async {
    try {
      final snap = await FirebaseFirestore.instance.collection('Stops').get();
      
      // Default coordinates for seeding
      final defaultCoords = {
        'Stop_001': {'lat': 8.3609, 'lng': 80.5034}, // Rajarata University
        'Stop_002': {'lat': 8.3375, 'lng': 80.4180}, // Matale Junction
        'Stop_003': {'lat': 8.3444, 'lng': 80.4093}, // Jaffna Junction
      };

      List<BusStop> fetchedStops = [];
      bool seededAny = false;

      for (var doc in snap.docs) {
        final data = doc.data();
        final stopId = doc.id;
        
        // If coordinate fields are missing, let's auto-seed them!
        if (data['latitude'] == null || data['longitude'] == null) {
          final seeds = defaultCoords[stopId];
          if (seeds != null) {
            _addLog("Missing coordinates for $stopId. Auto-seeding coordinates...");
            await FirebaseFirestore.instance.collection('Stops').doc(stopId).update({
              'latitude': seeds['lat'],
              'longitude': seeds['lng'],
            });
            data['latitude'] = seeds['lat'];
            data['longitude'] = seeds['lng'];
            seededAny = true;
          }
        }
        fetchedStops.add(BusStop.fromFirestore(stopId, data));
      }

      // Sort stops based on chain order (Stop_001 -> Stop_002 -> Stop_003)
      fetchedStops.sort((a, b) {
        if (a.id == 'Stop_001' || b.id == 'Stop_003') return -1;
        if (a.id == 'Stop_003' || b.id == 'Stop_001') return 1;
        return a.id.compareTo(b.id);
      });

      setState(() {
        _stops = fetchedStops;
        _loadingStops = false;
        if (_stops.isNotEmpty && _isSimulationMode) {
          _currentLatitude = _stops.first.latitude;
          _currentLongitude = _stops.first.longitude;
        }
      });

      if (seededAny) {
        _addLog("Stop coordinates database update successful!");
      }
      _addLog("Fetched ${_stops.length} route stops.");
      _buildGmapsData();
    } catch (e) {
      _addLog("Error seeding/fetching stops: $e");
      setState(() => _loadingStops = false);
    }
  }

  void _buildGmapsData() {
    if (_stops.isEmpty) return;

    setState(() {
      _gmapsMarkers.clear();
      _gmapsPolylines.clear();

      // Add stop markers
      for (var stop in _stops) {
        _gmapsMarkers.add(
          gmaps.Marker(
            markerId: gmaps.MarkerId(stop.id),
            position: gmaps.LatLng(stop.latitude, stop.longitude),
            infoWindow: gmaps.InfoWindow(title: stop.name, snippet: stop.id),
            icon: gmaps.BitmapDescriptor.defaultMarkerWithHue(gmaps.BitmapDescriptor.hueAzure),
          ),
        );
      }

      // Add Polyline connecting stops in order
      List<gmaps.LatLng> points = _stops.map((s) => gmaps.LatLng(s.latitude, s.longitude)).toList();
      _gmapsPolylines.add(
        gmaps.Polyline(
          polylineId: const gmaps.PolylineId('route_path'),
          points: points,
          color: Colors.blueAccent,
          width: 6,
        ),
      );
    });
  }

  void _addLog(String msg) {
    final time = DateFormat('HH:mm:ss').format(DateTime.now());
    setState(() {
      _consoleLogs.insert(0, "[$time] $msg");
      if (_consoleLogs.length > 50) _consoleLogs.removeLast();
    });
  }

  /* ------------------- TRACKING & SIMULATION ENGINES ------------------- */
  void _toggleTracking() {
    if (_isTrackingActive) {
      // STOP TRACKING
      _simulationTimer?.cancel();
      _gpsSubscription?.cancel();
      setState(() {
        _isTrackingActive = false;
      });
      _addLog("Tracking stopped.");
      _updateBusStatus("disconnected");
    } else {
      // START TRACKING
      setState(() {
        _isTrackingActive = true;
      });
      _updateBusStatus("connected");
      _addLog("Tracking started in ${_isSimulationMode ? "Simulation" : "GPS"} Mode.");

      if (_isSimulationMode) {
        _startSimulation();
      } else {
        _startGpsTracking();
      }
    }
  }

  Future<void> _updateBusStatus(String status) async {
    if (_selectedBusId == null) return;
    try {
      await FirebaseFirestore.instance.collection('Buses').doc(_selectedBusId).set(
        {'status': status},
        merge: true,
      );
      _addLog("Buses/$_selectedBusId.status set to '$status'");
    } catch (e) {
      _addLog("Failed to update status in DB: $e");
    }
  }

  Future<void> _updateLiveCoordinates(double lat, double lng) async {
    if (_selectedBusId == null) return;
    try {
      await FirebaseFirestore.instance.collection('arrivals').doc(_selectedBusId).set(
        {
          'latitude': lat,
          'longitude': lng,
        },
        merge: true,
      );
    } catch (_) {}
  }

  void _startSimulation() {
    _simulationTimer?.cancel();
    // Simulate progression step every 200ms
    _simulationTimer = Timer.periodic(const Duration(milliseconds: 250), (timer) {
      setState(() {
        _simulatedPercentage += 1.0; // increments along route
        if (_simulatedPercentage > 100.0) {
          _simulatedPercentage = 0.0; // loop back
          _lastTriggeredStopId = null;
          _addLog("Simulation completed route loop. Resetting to Stop_001.");
        }
      });
      _calculateSimulatedPosition();
      _checkGeofencing();
    });
  }

  void _calculateSimulatedPosition() {
    if (_stops.length < 2) return;

    // Distribute percentage across segments
    int segmentCount = _stops.length - 1;
    double percentPerSegment = 100.0 / segmentCount;

    int segmentIndex = (_simulatedPercentage / percentPerSegment).floor();
    segmentIndex = segmentIndex.clamp(0, segmentCount - 1);

    double segmentPercent = (_simulatedPercentage - (segmentIndex * percentPerSegment)) / percentPerSegment;

    BusStop startStop = _stops[segmentIndex];
    BusStop endStop = _stops[segmentIndex + 1];

    // Linear interpolation of coordinates
    double lat = startStop.latitude + (endStop.latitude - startStop.latitude) * segmentPercent;
    double lng = startStop.longitude + (endStop.longitude - startStop.longitude) * segmentPercent;

    setState(() {
      _currentLatitude = lat;
      _currentLongitude = lng;
    });

    _updateGmapsBusMarker();
    _updateLiveCoordinates(lat, lng);
  }

  void _updateGmapsBusMarker() {
    if (_selectedBusNumber == null) return;

    gmaps.LatLng pos = gmaps.LatLng(_currentLatitude, _currentLongitude);
    
    // Update camera to center on simulated bus
    if (_gmapsController != null) {
      _gmapsController!.animateCamera(gmaps.CameraUpdate.newLatLng(pos));
    }

    setState(() {
      // Remove old bus marker and insert new one
      _gmapsMarkers.removeWhere((m) => m.markerId.value == 'bus_pos');
      _gmapsMarkers.add(
        gmaps.Marker(
          markerId: const gmaps.MarkerId('bus_pos'),
          position: pos,
          infoWindow: gmaps.InfoWindow(title: "Bus $_selectedBusNumber"),
          icon: gmaps.BitmapDescriptor.defaultMarkerWithHue(gmaps.BitmapDescriptor.hueRed),
        ),
      );
    });
  }

  Future<void> _startGpsTracking() async {
    _gpsSubscription?.cancel();
    
    // Check GPS permissions
    LocationPermission permission = await Geolocator.checkPermission();
    if (permission == LocationPermission.denied) {
      permission = await Geolocator.requestPermission();
      if (permission == LocationPermission.denied) {
        _addLog("GPS Permission Denied. Falling back to Simulation.");
        setState(() {
          _isSimulationMode = true;
        });
        _startSimulation();
        return;
      }
    }

    bool isGpsEnabled = await Geolocator.isLocationServiceEnabled();
    if (!isGpsEnabled) {
      _addLog("GPS Service is disabled. Please enable it or use Simulation.");
      setState(() {
        _isSimulationMode = true;
      });
      _startSimulation();
      return;
    }

    // Subscribe to live GPS coordinates
    _gpsSubscription = Geolocator.getPositionStream(
      locationSettings: const LocationSettings(
        accuracy: LocationAccuracy.high,
        distanceFilter: 10,
      ),
    ).listen((Position position) {
      setState(() {
        _currentGpsPosition = position;
        _currentLatitude = position.latitude;
        _currentLongitude = position.longitude;
      });
      _addLog("GPS update: Lat: ${position.latitude.toStringAsFixed(5)}, Lng: ${position.longitude.toStringAsFixed(5)}");
      _updateGmapsBusMarker();
      _updateLiveCoordinates(position.latitude, position.longitude);
      _checkGeofencing();
    });
  }

  /* ------------------- GEOFENCING & ARRIVAL PUSHES ------------------- */
  void _checkGeofencing() {
    if (_stops.isEmpty || _selectedBusId == null) return;

    bool nearAnyStop = false;

    for (var stop in _stops) {
      double dist = _calculateDistance(
        _currentLatitude,
        _currentLongitude,
        stop.latitude,
        stop.longitude,
      );

      if (dist <= _geofenceRadiusMeters) {
        nearAnyStop = true;
        
        // If we haven't triggered this stop during this approach
        if (_lastTriggeredStopId != stop.id) {
          _lastTriggeredStopId = stop.id;
          _triggerStopArrival(stop);
        }
      }
    }

    // Reset lock once we move away from all stops
    if (!nearAnyStop && _lastTriggeredStopId != null) {
      _addLog("Left stop zone. Clearing geofence lock.");
      _lastTriggeredStopId = null;
    }
  }

  Future<void> _triggerStopArrival(BusStop stop) async {
    if (_selectedBusId == null) return;
    _addLog("🎯 Geofence Hit: Approaching '${stop.name}' (${stop.id})! Distance < ${_geofenceRadiusMeters.round()}m.");

    try {
      // Write directly to Firestore busArrivals collection!
      await FirebaseFirestore.instance.collection('busArrivals').add({
        'busId': _selectedBusId,
        'stopId': stop.id,
        'timestamp': FieldValue.serverTimestamp(),
      });
      _addLog("🔥 Pushed arrival document to Firestore collection 'busArrivals'!");
      
      // Beautiful local Snackbar feedback
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Row(
            children: [
              const Icon(Icons.check_circle, color: Colors.greenAccent),
              const SizedBox(width: 10),
              Expanded(child: Text("Bus $_selectedBusNumber registered at ${stop.name}!")),
            ],
          ),
          backgroundColor: const Color(0xFF102A52),
          duration: const Duration(seconds: 3),
        ),
      );
    } catch (e) {
      _addLog("❌ Failed to push arrival to Firestore: $e");
    }
  }

  // Force trigger an arrival for custom manual testing
  void _manualForceArrival(BusStop stop) {
    _triggerStopArrival(stop);
  }

  double _calculateDistance(double lat1, double lon1, double lat2, double lon2) {
    // Haversine distance formula in meters
    var p = 0.017453292519943295;
    var c = math.cos;
    var a = 0.5 -
        c((lat2 - lat1) * p) / 2 +
        c(lat1 * p) * c(lat2 * p) * (1 - c((lon2 - lon1) * p)) / 2;
    return 12742 *000 * math.asin(math.sqrt(a)); // returns meters
  }

  /* ------------------- WIDGET BUILD PARTS ------------------- */
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text("🚍 Bus Tracker Dashboard"),
        backgroundColor: const Color(0xFF102A52),
        elevation: 6,
        actions: [
          Container(
            margin: const EdgeInsets.only(right: 16, top: 12, bottom: 12),
            padding: const EdgeInsets.symmetric(horizontal: 10),
            decoration: BoxDecoration(
              color: _isTrackingActive ? Colors.green.withOpacity(0.2) : Colors.red.withOpacity(0.2),
              borderRadius: BorderRadius.circular(20),
              border: Border.all(
                color: _isTrackingActive ? Colors.green : Colors.red,
                width: 1.5,
              ),
            ),
            child: Center(
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.circle,
                    size: 10,
                    color: _isTrackingActive ? Colors.green : Colors.red,
                  ),
                  const SizedBox(width: 6),
                  Text(
                    _isTrackingActive ? "ONLINE" : "OFFLINE",
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.bold,
                      color: _isTrackingActive ? Colors.green : Colors.red,
                    ),
                  ),
                ],
              ),
            ),
          )
        ],
      ),
      body: SafeArea(
        child: _loadingBuses || _loadingStops
            ? const Center(child: CircularProgressIndicator(color: Colors.blueAccent))
            : Column(
                children: [
                  // Upper Control Cards
                  _buildControlPanel(),

                  // Map Container
                  Expanded(
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        // Left Column: Custom Interactive Vector Map / Visualizer
                        Expanded(
                          flex: 11,
                          child: _buildVisualizerMap(),
                        ),

                        // Vertical Divider
                        const VerticalDivider(width: 1, color: Colors.white10),

                        // Right Column: Terminal Console Logs
                        Expanded(
                          flex: 9,
                          child: _buildConsoleLogs(),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
      ),
    );
  }

  Widget _buildControlPanel() {
    return Container(
      color: const Color(0xFF102A52),
      padding: const EdgeInsets.all(12.0),
      child: Column(
        children: [
          Row(
            children: [
              // Bus selector dropdown
              Expanded(
                flex: 3,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  decoration: BoxDecoration(
                    color: const Color(0xFF0B1F3A),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: Colors.white12),
                  ),
                  child: DropdownButtonHideUnderline(
                    child: DropdownButton<String>(
                      value: _selectedBusId,
                      isExpanded: true,
                      dropdownColor: const Color(0xFF0B1F3A),
                      onChanged: _isTrackingActive
                          ? null // disable selection while online
                          : (val) {
                              final bus = _buses.firstWhere((b) => b['id'] == val);
                              setState(() {
                                _selectedBusId = val;
                                _selectedBusNumber = bus['BusNumber'];
                                _selectedBusRoute = bus['Route'];
                              });
                              _addLog("Selected active bus: $_selectedBusNumber.");
                            },
                      items: _buses.map((bus) {
                        return DropdownMenuItem<String>(
                          value: bus['id'],
                          child: Text("🚌 ${bus['BusNumber']} (${bus['Route']})"),
                        );
                      }).toList(),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 10),

              // Simulation vs GPS Toggle
              Expanded(
                flex: 2,
                child: Container(
                  height: 48,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  decoration: BoxDecoration(
                    color: const Color(0xFF0B1F3A),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: Colors.white12),
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text("Simulation Mode", style: TextStyle(fontSize: 12.5)),
                      Switch(
                        value: _isSimulationMode,
                        activeColor: Colors.blueAccent,
                        onChanged: _isTrackingActive
                            ? null // lock switches when online
                            : (val) {
                                setState(() {
                                  _isSimulationMode = val;
                                });
                                _addLog("Mode switched to: ${val ? "Simulation" : "GPS"}.");
                              },
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 10),

              // Tracking Action Button
              ElevatedButton.icon(
                onPressed: _toggleTracking,
                style: ElevatedButton.styleFrom(
                  backgroundColor: _isTrackingActive ? Colors.redAccent : Colors.green,
                  foregroundColor: Colors.white,
                  minimumSize: const Size(120, 48),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                ),
                icon: Icon(_isTrackingActive ? Icons.stop : Icons.play_arrow),
                label: Text(_isTrackingActive ? "STOP" : "START"),
              )
            ],
          ),

          // Simulation Slider (Visible in Simulation Mode)
          if (_isSimulationMode && _isTrackingActive) ...[
            const SizedBox(height: 10),
            Row(
              children: [
                const Icon(Icons.linear_scale, color: Colors.blueAccent, size: 20),
                const SizedBox(width: 8),
                const Text("Sim progress:", style: TextStyle(fontSize: 12.5)),
                Expanded(
                  child: Slider(
                    value: _simulatedPercentage,
                    min: 0.0,
                    max: 100.0,
                    divisions: 100,
                    activeColor: Colors.blueAccent,
                    onChanged: (val) {
                      setState(() {
                        _simulatedPercentage = val;
                      });
                      _calculateSimulatedPosition();
                      _checkGeofencing();
                    },
                  ),
                ),
                Text(
                  "${_simulatedPercentage.round()}%",
                  style: const TextStyle(fontWeight: FontWeight.bold, color: Colors.blueAccent),
                )
              ],
            ),
          ]
        ],
      ),
    );
  }

  Widget _buildVisualizerMap() {
    return Container(
      margin: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFF0B1F3A),
        border: Border.all(color: Colors.white10),
        borderRadius: BorderRadius.circular(16),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(16),
        child: Stack(
          children: [
            // Standard Google Map
            gmaps.GoogleMap(
              initialCameraPosition: gmaps.CameraPosition(
                target: gmaps.LatLng(_currentLatitude, _currentLongitude),
                zoom: 12,
              ),
              mapType: gmaps.MapType.normal,
              markers: _gmapsMarkers,
              polylines: _gmapsPolylines,
              onMapCreated: (c) {
                _gmapsController = c;
                _updateGmapsBusMarker();
              },
            ),

            // Google Maps Fallback - Animated Interactive Vector Map Canvas Overlay!
            // Renders on top as a premium visualizer when Google Maps is disabled or has no key!
            IgnorePointer(
              ignoring: _isTrackingActive,
              child: Container(
                color: const Color(0xFF0B1F3A).withOpacity(0.96),
                child: CustomPaint(
                  painter: VectorRoutePainter(
                    stops: _stops,
                    busLat: _currentLatitude,
                    busLng: _currentLongitude,
                    busName: _selectedBusNumber ?? '',
                  ),
                  child: Container(),
                ),
              ),
            ),

            // Top Status Panel on the Map
            Positioned(
              top: 12,
              left: 12,
              right: 12,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    decoration: BoxDecoration(
                      color: Colors.black85,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      "📍 Bus Coordinates: ${_currentLatitude.toStringAsFixed(5)}, ${_currentLongitude.toStringAsFixed(5)}",
                      style: const TextStyle(fontSize: 12, fontFamily: 'monospace'),
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    decoration: BoxDecoration(
                      color: Colors.black85,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: const Text(
                      "🎨 Canvas Map Fallback Active",
                      style: TextStyle(fontSize: 12, color: Colors.blueAccent, fontWeight: FontWeight.bold),
                    ),
                  ),
                ],
              ),
            ),

            // Manual Force Stop Arrival Test Buttons in Simulation
            if (_isSimulationMode)
              Positioned(
                bottom: 12,
                left: 12,
                right: 12,
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: _stops.map((stop) {
                      return Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 4.0),
                        child: ElevatedButton.icon(
                          onPressed: () => _manualForceArrival(stop),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: Colors.blueAccent.withOpacity(0.15),
                            foregroundColor: Colors.white,
                            side: const BorderSide(color: Colors.blueAccent, width: 1),
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
                          ),
                          icon: const Icon(Icons.gps_fixed, size: 14, color: Colors.blueAccent),
                          label: Text(
                            "Arrive at ${stop.name.split(' ').first}",
                            style: const TextStyle(fontSize: 11.5),
                          ),
                        ),
                      );
                    }).toList(),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildConsoleLogs() {
    return Container(
      margin: const EdgeInsets.fromLTRB(0, 12, 12, 12),
      decoration: BoxDecoration(
        color: const Color(0xFF081426),
        border: Border.all(color: Colors.white10),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Header of Console
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            decoration: const BoxDecoration(
              color: Color(0xFF102A52),
              borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
            ),
            child: Row(
              children: const [
                Icon(Icons.terminal, color: Colors.blueAccent, size: 20),
                SizedBox(width: 8),
                Text(
                  "TRACKING CONSOLE LOGS",
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                    letterSpacing: 0.5,
                  ),
                ),
              ],
            ),
          ),

          // Scrollable list of logs
          Expanded(
            child: ListView.builder(
              padding: const EdgeInsets.all(12),
              reverse: false,
              itemCount: _consoleLogs.length,
              itemBuilder: (context, i) {
                final log = _consoleLogs[i];
                final isHighlight = log.contains("🎯") || log.contains("🔥");
                final isWarning = log.contains("❌");

                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4.0),
                  child: Text(
                    log,
                    style: TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 12,
                      color: isHighlight
                          ? Colors.greenAccent
                          : isWarning
                              ? Colors.redAccent
                              : Colors.white70,
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

/* ------------------- INTERACTIVE VECTOR ROUTE PAINTER ------------------- */
class VectorRoutePainter extends CustomPainter {
  final List<BusStop> stops;
  final double busLat;
  final double busLng;
  final String busName;

  VectorRoutePainter({
    required this.stops,
    required this.busLat,
    required this.busLng,
    required this.busName,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (stops.isEmpty) return;

    // Define coordinate boundaries to fit them into the canvas size
    double minLat = stops.map((s) => s.latitude).reduce(math.min);
    double maxLat = stops.map((s) => s.latitude).reduce(math.max);
    double minLng = stops.map((s) => s.longitude).reduce(math.min);
    double maxLng = stops.map((s) => s.longitude).reduce(math.max);

    // Padding inside canvas
    double padX = size.width * 0.15;
    double padY = size.height * 0.15;

    Offset toCanvasCoords(double lat, double lng) {
      // Linear scaling of GPS coordinate bounding box to Canvas Size coordinates
      double xRatio = (lng - minLng) / (maxLng - minLng);
      double yRatio = (lat - minLat) / (maxLat - minLat);

      // Invert Y axis because canvas starts at top-left, while latitude increases upwards
      double cx = padX + (size.width - 2 * padX) * xRatio;
      double cy = size.height - (padY + (size.height - 2 * padY) * yRatio);

      return Offset(cx, cy);
    }

    // 1. Draw connecting polyline path
    final pathPaint = Paint()
      ..color = const Color(0xFF2196F3).withOpacity(0.4)
      ..strokeWidth = 5
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;

    final path = Path();
    Offset start = toCanvasCoords(stops.first.latitude, stops.first.longitude);
    path.moveTo(start.dx, start.dy);

    for (int i = 1; i < stops.length; i++) {
      Offset current = toCanvasCoords(stops[i].latitude, stops[i].longitude);
      path.lineTo(current.dx, current.dy);
    }
    canvas.drawPath(path, pathPaint);

    // 2. Draw Stop circles and text labels
    for (var stop in stops) {
      Offset pos = toCanvasCoords(stop.latitude, stop.longitude);

      // Pulse rings
      final pulsePaint = Paint()
        ..color = const Color(0xFF03A9F4).withOpacity(0.2)
        ..style = PaintingStyle.fill;
      canvas.drawCircle(pos, 16, pulsePaint);

      // Central core stop
      final stopPaint = Paint()
        ..color = const Color(0xFF2196F3)
        ..style = PaintingStyle.fill;
      canvas.drawCircle(pos, 8, stopPaint);

      // Stop Label Text
      final textSpan = TextSpan(
        text: "${stop.name}\n(${stop.id})",
        style: const TextStyle(
          color: Colors.white,
          fontSize: 10,
          fontWeight: FontWeight.bold,
          backgroundColor: Colors.black45,
        ),
      );
      final textPainter = TextPainter(
        text: textSpan,
        textAlign: TextAlign.center,
        textDirection: TextDirection.ltr,
      );
      textPainter.layout();
      textPainter.paint(canvas, Offset(pos.dx - textPainter.width / 2, pos.dy + 12));
    }

    // 3. Draw Bus marker
    Offset busPos = toCanvasCoords(busLat, busLng);

    // Bus halo ring
    final busHalo = Paint()
      ..color = Colors.redAccent.withOpacity(0.25)
      ..style = PaintingStyle.fill;
    canvas.drawCircle(busPos, 18, busHalo);

    // Bus dot
    final busCore = Paint()
      ..color = Colors.redAccent
      ..style = PaintingStyle.fill;
    canvas.drawCircle(busPos, 9, busCore);

    // Bus name label
    final busSpan = TextSpan(
      text: busName.isNotEmpty ? "🚌 $busName" : "🚌 Tracker Active",
      style: const TextStyle(
        color: Colors.white,
        fontSize: 11,
        fontWeight: FontWeight.bold,
        backgroundColor: Colors.red,
      ),
    );
    final busPainter = TextPainter(
      text: busSpan,
      textAlign: TextAlign.center,
      textDirection: TextDirection.ltr,
    );
    busPainter.layout();
    busPainter.paint(canvas, Offset(busPos.dx - busPainter.width / 2, busPos.dy - 28));
  }

  @override
  bool shouldRepaint(covariant VectorRoutePainter oldDelegate) {
    return oldDelegate.busLat != busLat ||
        oldDelegate.busLng != busLng ||
        oldDelegate.stops.length != stops.length;
  }
}

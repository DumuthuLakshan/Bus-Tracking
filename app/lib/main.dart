import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:firebase_core/firebase_core.dart';
import 'firebase_options.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:intl/intl.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart' as gmaps;

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Firebase.initializeApp(
    options: DefaultFirebaseOptions.currentPlatform,
  );
  runApp(const MyApp());
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});
  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Smart Bus Tracker',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        primarySwatch: Colors.blue,
        useMaterial3: false,
      ),
      home: const BusSearchHomeScreen(),
    );
  }
}

/* ---------- small helpers ---------- */
DateTime? _toDateTime(dynamic ts) {
  if (ts == null) return null;
  if (ts is int) return DateTime.fromMillisecondsSinceEpoch(ts);
  if (ts is Timestamp) return ts.toDate();
  return null;
}

int? _toMillis(dynamic ts) {
  if (ts == null) return null;
  if (ts is int) return ts;
  if (ts is Timestamp) return ts.millisecondsSinceEpoch;
  return null;
}

/* ---------- HOME: search + results with blue background ---------- */
class BusSearchHomeScreen extends StatefulWidget {
  const BusSearchHomeScreen({super.key});
  @override
  State<BusSearchHomeScreen> createState() => _BusSearchHomeScreenState();
}

class _BusSearchHomeScreenState extends State<BusSearchHomeScreen> {
  final TextEditingController _searchController = TextEditingController();
  String _selectedRoute = '';
  List<String> _suggestions = [];
  bool _loadingSuggest = false;
  Timer? _debounce;

  @override
  void dispose() {
    _debounce?.cancel();
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _fetchSuggestions(String input) async {
    final query = input.trim().toLowerCase();
    if (query.isEmpty) {
      setState(() => _suggestions = []);
      return;
    }
    setState(() => _loadingSuggest = true);

    // Pull route names once; filter locally (case-insensitive).
    final snap = await FirebaseFirestore.instance.collection('route').get();
    final names = snap.docs
        .map((d) => (d.data()['Name'] ?? '').toString())
        .where((name) => name.toLowerCase().contains(query))
        .toSet()
        .toList()
      ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));

    setState(() {
      _suggestions = names.take(8).toList();
      _loadingSuggest = false;
    });
  }

  void _onSearchChanged(String val) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 250), () {
      _fetchSuggestions(val);
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            colors: [Color(0xFF2196F3), Color(0xFF64B5F6)],
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
          ),
        ),
        child: SafeArea(
          child: Column(
            children: [
              // Header
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 10),
                child: Row(
                  children: const [
                    Icon(Icons.directions_bus, color: Colors.white, size: 30),
                    SizedBox(width: 10),
                    Text(
                      "Smart Bus Tracker",
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 22,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
              ),

              // Search
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: TextField(
                  controller: _searchController,
                  onChanged: _onSearchChanged,
                  decoration: InputDecoration(
                    hintText: "Search route (e.g. Anuradhapura–Mihintale)",
                    prefixIcon: const Icon(Icons.search, color: Colors.blue),
                    filled: true,
                    fillColor: Colors.white,
                    contentPadding: const EdgeInsets.symmetric(vertical: 12),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: BorderSide.none,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 8),

              // Suggestions (auto-complete)
              if (_loadingSuggest)
                const Padding(
                  padding: EdgeInsets.all(8),
                  child: CircularProgressIndicator(color: Colors.white),
                )
              else if (_suggestions.isNotEmpty)
                Container(
                  margin: const EdgeInsets.symmetric(horizontal: 16),
                  decoration: BoxDecoration(
                    color: Colors.white.withOpacity(0.95),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  constraints: const BoxConstraints(maxHeight: 220),
                  child: ListView.builder(
                    shrinkWrap: true,
                    itemCount: _suggestions.length,
                    itemBuilder: (context, i) {
                      final route = _suggestions[i];
                      return ListTile(
                        dense: true,
                        title: Text(route),
                        onTap: () {
                          setState(() {
                            _selectedRoute = route; // exact match
                            _searchController.text = route;
                            _suggestions = [];
                          });
                        },
                      );
                    },
                  ),
                ),

              const SizedBox(height: 10),

              // Content panel
              Expanded(
                child: Container(
                  decoration: const BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
                  ),
                  child: _selectedRoute.isEmpty
                      ? const Center(
                    child: Text(
                      "Type a route name to view buses 🚍",
                      style: TextStyle(color: Colors.grey, fontSize: 16),
                    ),
                  )
                      : BusListView(routeName: _selectedRoute),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/* ---------- BUS LIST (for a selected route) ----------
   FINISH RULE: show Finished only if Buses/{busId}.status == "disconnected".
   Destination text is read ONLY from arrivals/{busId}.To (capital T). */
class BusListView extends StatelessWidget {
  final String routeName;
  const BusListView({super.key, required this.routeName});

  @override
  Widget build(BuildContext context) {
    // Exact filter on routeName. Sort client-side by timestamp (newest first).
    final stream = FirebaseFirestore.instance
        .collection('arrivals')
        .where('routeName', isEqualTo: routeName)
        .snapshots();

    return StreamBuilder<QuerySnapshot>(
      stream: stream,
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const Center(child: CircularProgressIndicator());
        }
        if (snapshot.hasError) {
          return Center(child: Text("Error: ${snapshot.error}"));
        }
        var docs = snapshot.data?.docs ?? [];
        if (docs.isEmpty) {
          return const Center(child: Text("No active buses found for this route."));
        }

        docs.sort((a, b) {
          final am = _toMillis((a.data() as Map<String, dynamic>)['timestamp']) ?? 0;
          final bm = _toMillis((b.data() as Map<String, dynamic>)['timestamp']) ?? 0;
          return bm.compareTo(am);
        });

        return ListView.builder(
          padding: const EdgeInsets.all(12),
          itemCount: docs.length,
          itemBuilder: (context, index) {
            final data   = docs[index].data() as Map<String, dynamic>;
            final busId  = docs[index].id;
            final busNum = (data['busNumber'] ?? 'Unknown').toString();
            final stopId = (data['stopId'] ?? '').toString();
            final stop   = (data['stopName'] ?? 'Unknown').toString();

            // ✅ Destination is ONLY from arrivals/{busId}.To (capital T)
            final destText = (data['To'] ?? 'Unknown').toString();

            final tsDt = _toDateTime(data['timestamp']);
            final tsStr = tsDt != null
                ? DateFormat('yyyy-MM-dd HH:mm:ss').format(tsDt)
                : 'Unknown';

            // Also listen to Buses/{busId} for status = "disconnected"
            return StreamBuilder<DocumentSnapshot>(
              stream: FirebaseFirestore.instance
                  .collection('Buses')
                  .doc(busId)
                  .snapshots(),
              builder: (context, busSnap) {
                String status = 'moving';
                if (busSnap.hasData && busSnap.data!.exists) {
                  final bd = busSnap.data!.data() as Map<String, dynamic>? ?? {};
                  status = (bd['status'] ?? 'moving').toString();
                }
                final isFinished = status.toLowerCase() == 'disconnected';

                return Card(
                  color: isFinished ? Colors.green.shade50 : Colors.blue.shade50,
                  elevation: 4,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                  margin: const EdgeInsets.symmetric(vertical: 8),
                  child: ListTile(
                    leading: CircleAvatar(
                      backgroundColor:
                      isFinished ? Colors.green : Colors.blueAccent,
                      child: Icon(
                        isFinished ? Icons.flag : Icons.directions_bus,
                        color: Colors.white,
                      ),
                    ),
                    title: Text(
                      "Bus $busNum",
                      style: const TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 16,
                      ),
                    ),
                    subtitle: Text(
                      isFinished
                          ? "✅ Finished (status: disconnected)\nDestination: $destText"
                          : "🕓 Last Stop: $stop ($stopId)\n➡ Destination: $destText\n⏰ $tsStr",
                      style: const TextStyle(fontSize: 13.5),
                    ),
                    isThreeLine: true,
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          icon: const Icon(Icons.map, color: Colors.blueAccent),
                          onPressed: () {
                            Navigator.push(
                              context,
                              MaterialPageRoute(
                                builder: (_) => PassengerBusMapScreen(
                                  busId: busId,
                                  busNumber: busNum,
                                ),
                              ),
                            );
                          },
                        ),
                        IconButton(
                          icon: const Icon(Icons.info_outline, color: Colors.blueAccent),
                          onPressed: () {
                            showDialog(
                              context: context,
                              builder: (_) => AlertDialog(
                                title: Text("Bus $busNum"),
                                content: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text("Route: $routeName"),
                                    Text("Bus ID: $busId"),
                                    Text("Last Stop: $stop ($stopId)"),
                                    Text("Destination: $destText"),
                                    Text("Status: $status"),
                                    Text("Updated: $tsStr"),
                                  ],
                                ),
                                actions: [
                                  TextButton(
                                    onPressed: () => Navigator.pop(context),
                                    child: const Text("Close"),
                                  )
                                ],
                              ),
                            );
                          },
                        ),
                      ],
                    ),
                  ),
                );
              },
            );
          },
        );
      },
    );
  }
}

/* ------------------- STOPS MODEL FOR PASSENGER ------------------- */
class PassengerBusStop {
  final String id;
  final String name;
  final double latitude;
  final double longitude;

  PassengerBusStop({
    required this.id,
    required this.name,
    required this.latitude,
    required this.longitude,
  });

  factory PassengerBusStop.fromFirestore(String id, Map<String, dynamic> data) {
    return PassengerBusStop(
      id: id,
      name: data['Name'] ?? 'Unknown',
      latitude: (data['latitude'] as num?)?.toDouble() ?? 0.0,
      longitude: (data['longitude'] as num?)?.toDouble() ?? 0.0,
    );
  }
}

/* ------------------- PASSENGER LIVE BUS MAP SCREEN ------------------- */
class PassengerBusMapScreen extends StatefulWidget {
  final String busId;
  final String busNumber;

  const PassengerBusMapScreen({
    super.key,
    required this.busId,
    required this.busNumber,
  });

  @override
  State<PassengerBusMapScreen> createState() => _PassengerBusMapScreenState();
}

class _PassengerBusMapScreenState extends State<PassengerBusMapScreen> {
  List<PassengerBusStop> _stops = [];
  bool _loadingStops = true;

  double _busLat = 8.3609;
  double _busLng = 80.5034;
  String _lastStopName = 'Unknown';
  String _destination = 'Unknown';
  String _busStatus = 'moving';
  DateTime? _updatedTime;

  gmaps.GoogleMapController? _gmapsController;
  final Set<gmaps.Marker> _gmapsMarkers = {};
  final Set<gmaps.Polyline> _gmapsPolylines = {};

  @override
  void initState() {
    super.initState();
    _fetchStops();
  }

  Future<void> _fetchStops() async {
    try {
      final snap = await FirebaseFirestore.instance.collection('Stops').get();
      List<PassengerBusStop> fetchedStops = [];

      for (var doc in snap.docs) {
        fetchedStops.add(PassengerBusStop.fromFirestore(doc.id, doc.data()));
      }

      // Sort stops Stop_001 -> Stop_002 -> Stop_003
      fetchedStops.sort((a, b) {
        if (a.id == 'Stop_001' || b.id == 'Stop_003') return -1;
        if (a.id == 'Stop_003' || b.id == 'Stop_001') return 1;
        return a.id.compareTo(b.id);
      });

      setState(() {
        _stops = fetchedStops;
        _loadingStops = false;
      });
      _buildGmapsData();
    } catch (e) {
      setState(() => _loadingStops = false);
    }
  }

  void _buildGmapsData() {
    if (_stops.isEmpty) return;

    setState(() {
      _gmapsMarkers.clear();
      _gmapsPolylines.clear();

      for (var stop in _stops) {
        _gmapsMarkers.add(
          gmaps.Marker(
            markerId: gmaps.MarkerId(stop.id),
            position: gmaps.LatLng(stop.latitude, stop.longitude),
            infoWindow: gmaps.InfoWindow(title: stop.name),
            icon: gmaps.BitmapDescriptor.defaultMarkerWithHue(gmaps.BitmapDescriptor.hueAzure),
          ),
        );
      }

      List<gmaps.LatLng> points = _stops.map((s) => gmaps.LatLng(s.latitude, s.longitude)).toList();
      _gmapsPolylines.add(
        gmaps.Polyline(
          polylineId: const gmaps.PolylineId('route_path'),
          points: points,
          color: Colors.blueAccent,
          width: 5,
        ),
      );
    });
  }

  void _updateGmapsBusMarker() {
    gmaps.LatLng pos = gmaps.LatLng(_busLat, _busLng);
    if (_gmapsController != null) {
      _gmapsController!.animateCamera(gmaps.CameraUpdate.newLatLng(pos));
    }

    setState(() {
      _gmapsMarkers.removeWhere((m) => m.markerId.value == 'bus_pos');
      _gmapsMarkers.add(
        gmaps.Marker(
          markerId: const gmaps.MarkerId('bus_pos'),
          position: pos,
          infoWindow: gmaps.InfoWindow(title: "Bus ${widget.busNumber}"),
          icon: gmaps.BitmapDescriptor.defaultMarkerWithHue(gmaps.BitmapDescriptor.hueRed),
        ),
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    // Stream live coordinates and details of the selected bus from arrivals collection
    final arrivalStream = FirebaseFirestore.instance
        .collection('arrivals')
        .doc(widget.busId)
        .snapshots();

    // Stream status of selected bus
    final busStream = FirebaseFirestore.instance
        .collection('Buses')
        .doc(widget.busId)
        .snapshots();

    return Scaffold(
      backgroundColor: const Color(0xFF0B1F3A),
      appBar: AppBar(
        title: Text("🚌 Tracking Bus ${widget.busNumber}"),
        backgroundColor: const Color(0xFF102A52),
      ),
      body: _loadingStops
          ? const Center(child: CircularProgressIndicator(color: Colors.blueAccent))
          : StreamBuilder<DocumentSnapshot>(
              stream: arrivalStream,
              builder: (context, arrivalSnap) {
                if (arrivalSnap.hasData && arrivalSnap.data!.exists) {
                  final data = arrivalSnap.data!.data() as Map<String, dynamic>;
                  _busLat = (data['latitude'] as num?)?.toDouble() ?? _busLat;
                  _busLng = (data['longitude'] as num?)?.toDouble() ?? _busLng;
                  _lastStopName = data['stopName'] ?? _lastStopName;
                  _destination = data['To'] ?? _destination;
                  _updatedTime = _toDateTime(data['timestamp']);
                  _updateGmapsBusMarker();
                }

                return StreamBuilder<DocumentSnapshot>(
                  stream: busStream,
                  builder: (context, busSnap) {
                    if (busSnap.hasData && busSnap.data!.exists) {
                      final data = busSnap.data!.data() as Map<String, dynamic>;
                      _busStatus = data['status'] ?? _busStatus;
                    }

                    final isFinished = _busStatus.toLowerCase() == 'disconnected';
                    final tsStr = _updatedTime != null
                        ? DateFormat('HH:mm:ss').format(_updatedTime!)
                        : 'Unknown';

                    return Column(
                      children: [
                        // Live details header
                        Container(
                          padding: const EdgeInsets.all(16),
                          color: const Color(0xFF102A52),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    "Last Stop: $_lastStopName",
                                    style: const TextStyle(
                                      fontWeight: FontWeight.bold,
                                      fontSize: 16,
                                      color: Colors.white,
                                    ),
                                  ),
                                  const SizedBox(height: 4),
                                  Text(
                                    "🎯 Destination: $_destination",
                                    style: const TextStyle(
                                      color: Colors.white70,
                                      fontSize: 13.5,
                                    ),
                                  ),
                                ],
                              ),
                              Column(
                                crossAxisAlignment: CrossAxisAlignment.end,
                                children: [
                                  Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                                    decoration: BoxDecoration(
                                      color: isFinished
                                          ? Colors.green.withOpacity(0.2)
                                          : Colors.blue.withOpacity(0.2),
                                      borderRadius: BorderRadius.circular(12),
                                      border: Border.all(
                                        color: isFinished ? Colors.green : Colors.blueAccent,
                                      ),
                                    ),
                                    child: Text(
                                      isFinished ? "FINISHED" : "LIVE",
                                      style: TextStyle(
                                        color: isFinished ? Colors.green : Colors.blueAccent,
                                        fontWeight: FontWeight.bold,
                                        fontSize: 12,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(height: 6),
                                  Text(
                                    "Updated: $tsStr",
                                    style: const TextStyle(
                                      fontSize: 11.5,
                                      color: Colors.white54,
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),

                        // Map View area
                        Expanded(
                          child: Stack(
                            children: [
                              // Google Map
                              gmaps.GoogleMap(
                                initialCameraPosition: gmaps.CameraPosition(
                                  target: gmaps.LatLng(_busLat, _busLng),
                                  zoom: 12,
                                ),
                                markers: _gmapsMarkers,
                                polylines: _gmapsPolylines,
                                onMapCreated: (c) {
                                  _gmapsController = c;
                                  _updateGmapsBusMarker();
                                },
                              ),

                              // Interactive Vector Canvas Map Fallback Overlay
                              IgnorePointer(
                                ignoring: true,
                                child: Container(
                                  color: const Color(0xFF0B1F3A).withOpacity(0.96),
                                  child: CustomPaint(
                                    painter: PassengerVectorRoutePainter(
                                      stops: _stops,
                                      busLat: _busLat,
                                      busLng: _busLng,
                                      busName: widget.busNumber,
                                    ),
                                    child: Container(),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    );
                  },
                );
              },
            ),
    );
  }
}

/* ------------------- INTERACTIVE VECTOR ROUTE PAINTER FOR PASSENGER ------------------- */
class PassengerVectorRoutePainter extends CustomPainter {
  final List<PassengerBusStop> stops;
  final double busLat;
  final double busLng;
  final String busName;

  PassengerVectorRoutePainter({
    required this.stops,
    required this.busLat,
    required this.busLng,
    required this.busName,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (stops.isEmpty) return;

    double minLat = stops.map((s) => s.latitude).reduce(math.min);
    double maxLat = stops.map((s) => s.latitude).reduce(math.max);
    double minLng = stops.map((s) => s.longitude).reduce(math.min);
    double maxLng = stops.map((s) => s.longitude).reduce(math.max);

    double padX = size.width * 0.15;
    double padY = size.height * 0.15;

    Offset toCanvasCoords(double lat, double lng) {
      double xRatio = (lng - minLng) / (maxLng - minLng);
      double yRatio = (lat - minLat) / (maxLat - minLat);
      double cx = padX + (size.width - 2 * padX) * xRatio;
      double cy = size.height - (padY + (size.height - 2 * padY) * yRatio);
      return Offset(cx, cy);
    }

    // 1. Draw route path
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

    // 2. Draw Stops
    for (var stop in stops) {
      Offset pos = toCanvasCoords(stop.latitude, stop.longitude);

      final pulsePaint = Paint()
        ..color = const Color(0xFF03A9F4).withOpacity(0.2)
        ..style = PaintingStyle.fill;
      canvas.drawCircle(pos, 16, pulsePaint);

      final stopPaint = Paint()
        ..color = const Color(0xFF2196F3)
        ..style = PaintingStyle.fill;
      canvas.drawCircle(pos, 8, stopPaint);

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

    // 3. Draw Bus position
    Offset busPos = toCanvasCoords(busLat, busLng);

    final busHalo = Paint()
      ..color = Colors.redAccent.withOpacity(0.25)
      ..style = PaintingStyle.fill;
    canvas.drawCircle(busPos, 18, busHalo);

    final busCore = Paint()
      ..color = Colors.redAccent
      ..style = PaintingStyle.fill;
    canvas.drawCircle(busPos, 9, busCore);

    final busSpan = TextSpan(
      text: "🚌 Bus $busName",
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
  bool shouldRepaint(covariant PassengerVectorRoutePainter oldDelegate) {
    return oldDelegate.busLat != busLat ||
        oldDelegate.busLng != busLng ||
        oldDelegate.stops.length != stops.length;
  }
}


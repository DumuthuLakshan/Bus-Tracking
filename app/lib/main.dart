import 'dart:async';
import 'package:flutter/material.dart';
import 'package:firebase_core/firebase_core.dart';
import 'firebase_options.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:intl/intl.dart';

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
                    trailing: IconButton(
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

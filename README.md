# Smart Bus Tracking (Firebase + Flutter + ESP32)

Real-time bus tracking with:
- **Cloud Functions** (Node.js): process arrivals, compute destinations, propagate live predictions
- **Firestore + RTDB**: data storage and locks
- **Flutter app**: live route search, bus status, completion logic
- **Arduino/ESP32**: reads RFID at stops, pushes `busArrivals` to RTDB
- **Hosting**: live arrival boards for Stop_001/002/003

## Structure

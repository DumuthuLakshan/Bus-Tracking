# Smart Bus Tracking (Firebase + Flutter + ESP32)

Real-time bus tracking with:
- **Cloud Functions** (Node.js): process arrivals, compute destinations, propagate live predictions
- **Firestore + RTDB**: data storage and locks
- **Flutter app**: live route search, bus status, completion logic
- **Hosting**: live arrival boards for Stop_001/002/003

## Structure

Remove Arduino references

Description:

Summary: Remove leftover Arduino/ESP32 references from the repository documentation and ignore rules.
Changes: Removed the Arduino/ESP32 bullet from README and removed the Arduino file-type entries from .gitignore.
Reason: The Arduino/ESP32 code is no longer included in this repo; these references were outdated.
Impact: Documentation/ignore cleanup only — no runtime code changes. Safe to merge.
Notes: Verified repository no longer contains “arduino” references. After merging you may delete the branch remove-arduino-references.
#include <WiFi.h>
#include <SPI.h>
#include <MFRC522.h>
#include <Firebase_ESP_Client.h>
#include <time.h>

// Firebase helpers
#include <addons/TokenHelper.h>
#include <addons/RTDBHelper.h>

// ====== Wi-Fi ======
#define WIFI_SSID "Dumuthu's A06"
#define WIFI_PASSWORD "12345678"

// ====== Firebase ======
#define API_KEY "AIzaSyCfGTuJGKjoZyd2vRTta7APPL8Z9l4Py0w"
#define DATABASE_URL "https://fuuu-b4362-default-rtdb.asia-southeast1.firebasedatabase.app"
#define USER_EMAIL "lakshandumuthu@gmail.com"
#define USER_PASSWORD "Dumlak@3"

// ====== RFID pins (CS moved off GPIO5) ======
#define RST_PIN 22
#define SS_PIN  27   // <— was 5; 27 is safe on ESP32

MFRC522 rfid(SS_PIN, RST_PIN);

FirebaseData fbdo;
FirebaseAuth auth;
FirebaseConfig config;

// Sri Lanka UTC+5:30
const long gmtOffset_sec = 5 * 3600 + 1800;
const int daylightOffset_sec = 0;

// ---- Change per device ----
String stopId = "Stop_003";   // Stop_002 / Stop_003 on others

// ---------- Time-sliced antenna (no interference) ----------
const uint32_t CYCLE_MS = 750;   // full cycle time
const uint32_t SLOT_MS  = 220;   // my active window
int MY_SLOT = 0;                 // 0,1,2 based on Stop_00X
bool antennaOn = false;
uint32_t lastCycleMark = 0;

void antennaEnable(bool on) {
  if (on && !antennaOn) { rfid.PCD_AntennaOn();  antennaOn = true; }
  if (!on && antennaOn) { rfid.PCD_AntennaOff(); antennaOn = false; }
}

int slotIndexFromStopId(const String& id) {
  int n = 0;
  for (int i = id.length()-1; i>=0 && isdigit(id[i]); --i)
    n = (id[i]-'0') + 10*n;
  return (max(1,n) - 1) % 3; // Stop_001->0, _002->1, _003->2
}

void timeSlicedScanTick() {
  uint32_t t = millis();
  if (t - lastCycleMark >= CYCLE_MS) lastCycleMark = t; // start of cycle
  uint32_t pos = t - lastCycleMark;
  uint32_t slotStart = MY_SLOT * SLOT_MS;
  uint32_t slotEnd   = slotStart + SLOT_MS;
  antennaEnable(pos >= slotStart && pos < slotEnd);
}

// ---------- Reader watchdog ----------
uint32_t lastActivity = 0;
void resetReader() {
  rfid.PCD_Reset();
  rfid.PCD_AntennaOff(); delay(5);
  rfid.PCD_Init();
  // optional: max RX gain
  rfid.PCD_SetRegisterBitMask(MFRC522::RFCfgReg, (0x07 << 4));
  rfid.PCD_AntennaOn();
  Serial.println("🔁 RC522 reinitialized");
}

// ---------- Time sync ----------
static void syncTimeAccurate() {
  configTime(gmtOffset_sec, daylightOffset_sec, "pool.ntp.org", "time.google.com", "time.nist.gov");
  Serial.print("⏳ Syncing time");
  time_t now = time(nullptr);
  while (now < 1700000000) { // >= ~2023
    Serial.print(".");
    delay(250);
    now = time(nullptr);
  }
  Serial.printf("\n✅ Time synced: %s", ctime(&now));
}

// ---------- RFID helpers ----------
String lastUID = "";
uint32_t lastSeenMs = 0;
const uint32_t DEBOUNCE_MS = 1500;

bool readUIDOnce(String &uid) {
  if (!rfid.PICC_IsNewCardPresent()) return false;
  if (!rfid.PICC_ReadCardSerial())   return false;

  uid = "";
  for (byte i = 0; i < rfid.uid.size; i++) {
    if (rfid.uid.uidByte[i] < 0x10) uid += "0";
    uid += String(rfid.uid.uidByte[i], HEX);
  }
  uid.toUpperCase();

  rfid.PICC_HaltA();
  rfid.PCD_StopCrypto1();
  return true;
}

// ---------- Firebase send ----------
void sendBusArrival(const String& busId, const String& stop) {
  FirebaseJson json;
  json.set("busId", busId);
  json.set("stopId", stop);
  json.set("timestamp/.sv", "timestamp"); // server time

  if (Firebase.RTDB.pushJSON(&fbdo, "/busArrivals", &json)) {
    Serial.println("✅ Push OK: " + fbdo.dataPath() + " -> " + fbdo.pushName());
  } else {
    Serial.printf("❌ Push failed. HTTP:%d  Reason:%s\n",
                  fbdo.httpCode(), fbdo.errorReason().c_str());
  }
}

// ===================== Setup =====================
void setup() {
  Serial.begin(115200);

  // Wi-Fi
  WiFi.begin(WIFI_SSID, WIFI_PASSWORD);
  Serial.print("Connecting to Wi-Fi");
  while (WiFi.status() != WL_CONNECTED) { delay(300); Serial.print("."); }
  Serial.printf("\n✅ Wi-Fi OK. IP: %s\n", WiFi.localIP().toString().c_str());

  // Time (before TLS)
  syncTimeAccurate();

  // SPI + RC522 (explicit pins; safer clock)
  SPI.begin(18, 19, 23, SS_PIN);
  SPI.setFrequency(2000000);   // 2 MHz robust over dupont wires
  rfid.PCD_Init();
  rfid.PCD_SetRegisterBitMask(MFRC522::RFCfgReg, (0x07 << 4)); // max gain

  // Firebase
  config.api_key = API_KEY;
  config.database_url = DATABASE_URL;
  config.token_status_callback = tokenStatusCallback;
  auth.user.email = USER_EMAIL;
  auth.user.password = USER_PASSWORD;

  Firebase.begin(&config, &auth);
  Firebase.reconnectWiFi(true);

  Serial.print("⏳ Waiting for auth token");
  while (auth.token.uid == "") { Serial.print("."); delay(150); }
  Serial.printf("\n✅ Firebase authenticated. UID: %s\n", auth.token.uid.c_str());

  // Time-slice slot for this stop
  MY_SLOT = slotIndexFromStopId(stopId);
  lastActivity = millis();
  Serial.printf("🕒 Time-slice slot: %d (of 3)\n", MY_SLOT);
}

// ====================== Loop =====================
void loop() {
  // Control when my antenna is ON/OFF
  timeSlicedScanTick();

  // Only try to read when antenna is ON (my slot)
  if (antennaOn) {
    String uid;
    if (readUIDOnce(uid)) {
      uint32_t now = millis();
      if (uid != lastUID || (now - lastSeenMs) > DEBOUNCE_MS) {
        lastUID = uid; lastSeenMs = now; lastActivity = now;
        Serial.println("🚍 Bus detected: " + uid);
        sendBusArrival(uid, stopId);
      }
    }
  }

  // Self-heal if reader goes quiet too long
  if (millis() - lastActivity > 30000) {
    resetReader();
    lastActivity = millis();
  }

  delay(30); // keep loop responsive
}

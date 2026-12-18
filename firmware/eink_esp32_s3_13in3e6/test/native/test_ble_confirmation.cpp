#include <ArduinoJson.h>
#include "Arduino.h"
#include <cassert>
#include <cstdio>
#include <cstring>
#include <map>
#include <string>
#include <vector>
#include <atomic>
#include <chrono>
#include <thread>
#include <functional>

struct String : std::string {
  using std::string::string;
  String(std::string value) : std::string(value) {}
  bool isEmpty() const { return empty(); }
};
using portMUX_TYPE = int;
constexpr int portMUX_INITIALIZER_UNLOCKED = 0;
void portENTER_CRITICAL(int* locked) { assert(!*locked); *locked = 1; }
void portEXIT_CRITICAL(int* locked) { assert(*locked); *locked = 0; }
#include "ble_provisioning.h"
#include "device_audio.h"
#include "device_lifecycle.h"

NativeSerial Serial;
void NativeSerial::println(const char*) {}
void NativeSerial::printf(const char*, ...) {}
std::atomic<uint32_t> clockMs{100};
bool bootHeld = false;
bool powerOffPending = false;
std::vector<photowall::DeviceSound> sounds;
uint32_t millis() { return clockMs; }
void delay(uint32_t duration) { clockMs += duration; std::this_thread::yield(); }
int digitalRead(uint8_t pin) { assert(pin == 0); return bootHeld ? LOW : HIGH; }
std::atomic<unsigned> advertisingStarts{0}, advertisingStops{0}, deinitializations{0};
std::atomic<bool> blockAdvertising{false}, inAdvertising{false};
bool runRecoveryWorker = false, failWorkerCreation = false;
std::thread recoveryWorker;
constexpr int pdPASS = 1;
uint32_t pdMS_TO_TICKS(uint32_t ms) { return ms; }
void vTaskDelay(uint32_t) { std::this_thread::sleep_for(std::chrono::milliseconds(1)); }
void vTaskDelete(void*) {}
int xTaskCreate(void (*body)(void*), const char*, unsigned, void* context, unsigned, void*) {
  if (failWorkerCreation) return 0;
  recoveryWorker = std::thread(body, context);
  return pdPASS;
}
struct BLEDevice {
  static void startAdvertising() {
    inAdvertising = true;
    while (blockAdvertising) std::this_thread::yield();
    ++advertisingStarts;
    inAdvertising = false;
  }
  static void stopAdvertising() { ++advertisingStops; }
  static void deinit(bool) { assert(!inAdvertising); ++deinitializations; }
};
unsigned disconnects = 0;
using wl_status_t = int;
constexpr int WIFI_OFF = 0, WIFI_STA = 1, WL_CONNECTED = 3, WL_CONNECT_FAILED = 4, WL_NO_SSID_AVAIL = 5;
constexpr int WIFI_REASON_ASSOC_LEAVE = 8, WIFI_REASON_AUTH_FAIL = 202, WIFI_REASON_NO_AP_FOUND = 201;
int wifiStatus = 0;
bool driverConnecting = false;
bool autoReconnect = true;
unsigned scans = 0;
unsigned forcedScanFailures = 0;
int scanResult = 1;
int passiveScanResult = 1;
constexpr int WIFI_AUTH_OPEN = 0;
struct {
  void scanDelete() {}
  void disconnect(bool powerOff, bool erase) {
    assert(!powerOff && !erase); ++disconnects;
    // Match Arduino 3.2: its wrapper cannot cancel a not-yet-connected driver.
    if (wifiStatus == WL_CONNECTED) { wifiStatus = 0; driverConnecting = false; }
  }
  int status() { return wifiStatus; }
  int getMode() { return WIFI_STA; }
  void mode(int mode) { assert(mode == WIFI_STA); }
  void persistent(bool enabled) { assert(!enabled); }
  void setAutoReconnect(bool enabled) { autoReconnect = enabled; }
  int begin(const char*, const char*) {
    assert(!driverConnecting); // Replacing credentials requires driver cancellation.
    driverConnecting = true; return wifiStatus;
  }
  int scanNetworks(bool async, bool hidden, bool passive = false, uint32_t dwell = 300) {
    assert(!async && hidden);
    if (passive) assert(dwell == 400);
    ++scans;
    if (driverConnecting) return -2;
    if (forcedScanFailures) { --forcedScanFailures; return -2; }
    return passive ? passiveScanResult : scanResult;
  }
  String SSID(int index) { assert(index == 0); return "fixture-network"; }
  int RSSI(int) { return -50; }
  int encryptionType(int) { return 1; }
} WiFi;
int esp_wifi_disconnect() { driverConnecting = false; wifiStatus = 0; return 0; }
int esp_wifi_scan_stop() { return 0; }
std::map<std::string, std::string> stored;
struct Preferences {
  void begin(const char*, bool) {}
  void end() {}
  String getString(const char* key, const char* fallback) { return stored.count(key) ? String(stored[key]) : String(fallback); }
  void putString(const char* key, const String& value) { stored[key] = value; }
  void putBool(const char* key, bool value) { stored[key] = value ? "1" : "0"; }
  void putUChar(const char* key, uint8_t value) { stored[key] = std::to_string(value); }
  void remove(const char* key) { stored.erase(key); }
};
class BLECharacteristic {
 public:
  String value;
  void setValue(const String& next) { value = next; }
  std::vector<uint8_t> bytes;
  const uint8_t* getData() const { return bytes.data(); }
  size_t getLength() const { return bytes.size(); }
};
BLECharacteristic infoFixture;
String latestStatus, authorization;
namespace photowall {
BleProvisioningService* activeService = nullptr;
bool devicePowerOffPending() { return powerOffPending; }
bool playDeviceSound(DeviceSound sound) {
  if (!deviceSoundEnabled(sound)) return false;
  sounds.push_back(sound);
  return true;
}
String jsonString(const JsonDocument& document) { std::string out; serializeJson(document, out); return out; }
String createReconnectToken() { return "0123456789abcdef0123456789abcdef"; }
String normalizeApiBase(String input) { return input; }
void BleProvisioningService::begin(const String& id, const String&, const String& token, bool preserve) {
  infoCharacteristic_ = &infoFixture; advertisedName_ = "fixture";
  deviceId_ = id; setupToken_ = token; reconnectToken_ = stored["ble_auth"]; active_ = true; preserveDeviceToken_ = preserve;
  if (runRecoveryWorker) startAdvertisingRecovery();
}
void BleProvisioningService::setStatus(const char* status, const String&, const String&) { latestStatus = status; }
void BleProvisioningService::sendEvent(const String& event) { authorization = event; }
// PHOTOWALL_BLE_BODIES
}

int main() {
  photowall::BleProvisioningService service;
  service.begin("fixture-device", "fixture-version", "fixture-proof", false);
  uint8_t sequence = 0;
  const auto queue = [&](const char* json) {
    BLECharacteristic characteristic;
    characteristic.bytes = {1, ++sequence, 0, 1};
    characteristic.bytes.insert(characteristic.bytes.end(), json, json + std::strlen(json));
    service.handleCommandWrite(&characteristic);
  };
  const auto send = [&](const char* json) { authorization.clear(); queue(json); service.loop(); };
  constexpr auto authorize = "{\"op\":\"authorize\"}";
  constexpr auto scan = "{\"op\":\"scan\",\"setupToken\":\"fixture-proof\"}";
  service.confirmExternalClick(50, 80);
  service.handleClientConnected(); assert(latestStatus == "linked" && !service.busyForControls()); send(authorize);
  assert(latestStatus == "awaiting_confirmation" && authorization.empty());
  clockMs = 180; service.confirmExternalClick(90, 140); send(authorize);
  assert(latestStatus == "awaiting_confirmation" && authorization.empty());
  service.confirmExternalClick(120, 160); send(authorize);
  JsonDocument event;
  assert(!deserializeJson(event, authorization.c_str()));
  assert(event["type"] == "authorization" && event["deviceId"] == "fixture-device" && event["setupToken"] == "fixture-proof");
  assert(service.busyForControls()); // Startup and routine reconnect yield to setup.
  send("{\"op\":\"scan\"}"); assert(!scans && latestStatus == "error");
  send(authorize); assert(latestStatus == "idle" && !authorization.empty()); // Retry is idempotent.
  send("{\"op\":\"cancel\",\"setupToken\":\"fixture-proof\"}");
  assert(disconnects == 0); // Cancelling a link/scan must retain existing Wi-Fi.
  driverConnecting = true; autoReconnect = true;
  send(scan); assert(scans == 1 && latestStatus == "awaiting_credentials");
  assert(!driverConnecting && !autoReconnect); // Missing old AP cannot starve scan.
  assert(service.busyForControls()); // Keep ownership while choosing credentials.
  service.handleClientDisconnected(); assert(!service.busyForControls());
  ++clockMs; service.handleClientConnected(); send(scan);
  assert(scans == 1 && latestStatus == "error");
  clockMs += 100; service.confirmExternalClick(clockMs-50, clockMs-10);
  queue(authorize); service.handleClientDisconnected(); ++clockMs; service.handleClientConnected(); service.loop();
  send(authorize); assert(latestStatus == "awaiting_confirmation" && authorization.empty());
  clockMs += 100; service.confirmExternalClick(clockMs-50, clockMs-10); clockMs += 29990;
  send(authorize); assert(latestStatus == "awaiting_confirmation" && authorization.empty());
  bootHeld = true; send(authorize); bootHeld = false;
  assert(latestStatus == "idle" && !authorization.empty()); send(scan); assert(scans == 2);
  assert(stored["ble_auth"] == "0123456789abcdef0123456789abcdef");
  service.handleClientDisconnected(); ++clockMs; service.handleClientConnected();
  send("{\"op\":\"authorize\",\"reconnectToken\":\"wrong\"}");
  assert(latestStatus == "awaiting_confirmation" && authorization.empty());
  send("{\"op\":\"authorize\",\"reconnectToken\":\"0123456789abcdef0123456789abcdef\"}");
  assert(latestStatus == "idle" && !authorization.empty());
  assert(!deserializeJson(event, authorization.c_str()) && event["reconnectToken"] == "0123456789abcdef0123456789abcdef");
  wifiStatus = WL_CONNECTED;
  const auto previousDisconnects = disconnects;
  send(scan); assert(scans == 3 && wifiStatus == WL_CONNECTED);
  assert(disconnects == previousDisconnects); // An online frame stays online during scan.
  forcedScanFailures = 1; send(scan);
  assert(scans == 5 && latestStatus == "awaiting_credentials" && disconnects == previousDisconnects);
  forcedScanFailures = 2; send(scan);
  assert(scans == 7 && latestStatus == "error"); // Genuine driver failure is not an empty list.
  scanResult = 0; send(scan);
  assert(scans == 9 && latestStatus == "awaiting_credentials");
  assert(!deserializeJson(event, authorization.c_str()) && event["networks"].size() == 1);
  passiveScanResult = 0; send(scan);
  assert(scans == 11 && latestStatus == "awaiting_credentials");
  assert(!deserializeJson(event, authorization.c_str()) && event["networks"].size() == 0);
  scanResult = 1;
  assert(sounds.empty()); // BLE link, authorize retries, scans and cancel are not binding/Wi-Fi success.

  constexpr auto provision = "{\"op\":\"provision\",\"setupToken\":\"fixture-proof\",\"ssid\":\"fixture-network\",\"password\":\"fixture-password\",\"apiBase\":\"http://localhost\"}";
  driverConnecting = true; wifiStatus = WL_NO_SSID_AVAIL; // Stale status from old attempt.
  send(provision); assert(latestStatus == "connecting" && sounds.empty());
  service.handleWifiFailure(reinterpret_cast<const uint8_t*>("previous-network"), 16, WIFI_REASON_NO_AP_FOUND);
  service.loop(); assert(latestStatus == "connecting");
  service.loop(); assert(latestStatus == "connecting"); // Ignore stale NO_SSID.
  send(provision); assert(sounds.empty()); // Duplicate while connecting.
  // Even a real first failure of this network may recover in the driver's retry.
  service.handleWifiFailure(reinterpret_cast<const uint8_t*>("fixture-network"), 15, WIFI_REASON_NO_AP_FOUND);
  service.loop(); assert(latestStatus == "connecting");
  wifiStatus = WL_CONNECTED; service.loop();
  assert(sounds.empty());
  assert(stored.at("ssid") == "fixture-network");
  service.loop(); send(provision); assert(sounds.empty()); // Connected and waiting for cloud.
  service.completeCloudBootstrap(false, "fixture-unreachable");
  assert(latestStatus == "cloud_unreachable" && sounds.empty()); // No cloud-binding melody.
  // Network failures and cancellation must be silent and allow an explicit retry.
  for (auto status : {WL_CONNECT_FAILED, WL_NO_SSID_AVAIL, 0}) {
    send(provision); wifiStatus = status;
    if (status != 0) service.handleWifiFailure(reinterpret_cast<const uint8_t*>("fixture-network"), 15, status == WL_CONNECT_FAILED ? WIFI_REASON_AUTH_FAIL : WIFI_REASON_NO_AP_FOUND);
    service.loop(); assert(latestStatus == "connecting"); // Driver may retry first failure.
    clockMs += 30001;
    service.loop(); service.loop(); assert(sounds.empty());
    assert(!driverConnecting); // Every terminal failure releases the driver.
    assert(latestStatus == (status == WL_CONNECT_FAILED ? "wrong_password" : status == WL_NO_SSID_AVAIL ? "network_not_found" : "timeout"));
  }
  send(provision); wifiStatus = WL_NO_SSID_AVAIL;
  service.handleWifiFailure(reinterpret_cast<const uint8_t*>("previous-network"), 16, WIFI_REASON_NO_AP_FOUND);
  service.handleWifiFailure(reinterpret_cast<const uint8_t*>("fixture-network"), 15, WIFI_REASON_ASSOC_LEAVE);
  clockMs += 30001; service.loop(); assert(latestStatus == "timeout");
  send(provision); send("{\"op\":\"cancel\",\"setupToken\":\"fixture-proof\"}");
  assert(!driverConnecting); // Explicit cancel stops an unfinished association.
  service.handleWifiFailure(reinterpret_cast<const uint8_t*>("fixture-network"), 15, WIFI_REASON_NO_AP_FOUND);
  service.completeCloudBootstrap(true, "late-success");
  assert(latestStatus == "idle"); // Cancelled tasks cannot be completed by a late callback.
  wifiStatus = WL_CONNECTED; service.loop(); assert(sounds.empty());
  send(provision); powerOffPending = true; wifiStatus = WL_CONNECTED; service.loop();
  assert(sounds.empty()); // Shutdown wins; no misleading late success audio.
  powerOffPending = false; service.completeCloudBootstrap(false, "fixture-unreachable");
  send(provision); wifiStatus = WL_CONNECTED; service.loop();
  assert(sounds.empty());
  service.completeCloudBootstrap(true, "fixture-ready");
  service.completeCloudBootstrap(true, "fixture-ready");
  service.completeCloudBootstrap(false, "late-failure");
  assert(latestStatus == "connected"); // Confirmed success is terminal.
  send(provision); assert(sounds.empty()); // No duplicate before provisioning restart.
  service.handleClientDisconnected(); service.handleClientConnected(); service.loop();
  assert(sounds.empty()); // Automatic BLE reconnection stays silent.
  service.refreshInfo();
  assert(!deserializeJson(event, infoFixture.value.c_str()));
  assert(event["wifiConnected"] == true && event["cloudConnected"] == false);
  service.noteCloudContact(); service.refreshInfo();
  assert(!deserializeJson(event, infoFixture.value.c_str()) && event["cloudConnected"] == true);
  clockMs += 30001; service.refreshInfo();
  assert(!deserializeJson(event, infoFixture.value.c_str()) && event["wifiConnected"] == true && event["cloudConnected"] == false);
  service.noteCloudContact(); service.noteWifiDisconnected(); service.refreshInfo();
  assert(!deserializeJson(event, infoFixture.value.c_str()) && event["cloudConnected"] == false);
  wifiStatus = 0; service.refreshInfo();
  assert(!deserializeJson(event, infoFixture.value.c_str()) && event["wifiConnected"] == false);
  const char* proof = "{\"op\":\"authorize\",\"reconnectToken\":\"0123456789abcdef0123456789abcdef\"}";
  const auto reconnectAttempt = [&](photowall::BleProvisioningService& target) {
    target.handleClientConnected(); authorization.clear();
    BLECharacteristic c; c.bytes = {1,1,0,1}; c.bytes.insert(c.bytes.end(),proof,proof+std::strlen(proof));
    target.handleCommandWrite(&c); target.loop();
  };
  photowall::BleProvisioningService rebooted;
  rebooted.begin("fixture-device","fixture-version","new-setup",true);
  reconnectAttempt(rebooted); assert(!authorization.empty() && latestStatus == "idle");
  stored.erase("ble_auth");
  photowall::BleProvisioningService revoked;
  revoked.begin("fixture-device","fixture-version","newer-setup",false);
  reconnectAttempt(revoked); assert(authorization.empty() && latestStatus == "awaiting_confirmation");
  // Exercise the production recovery task while never calling Arduino loop().
  const auto until = [](const std::function<bool()>& done) {
    for (unsigned n = 0; n < 1000 && !done(); ++n) vTaskDelay(1);
    assert(done());
  };
  runRecoveryWorker = true;
  photowall::BleProvisioningService independent;
  independent.begin("fixture-device", "fixture-version", "fixture-proof", true);
  independent.handleClientConnected();
  const auto starts = advertisingStarts.load();
  independent.handleClientDisconnected();
  clockMs += 499; vTaskDelay(1); assert(advertisingStarts == starts);
  ++clockMs; until([&] { return advertisingStarts == starts + 1; });
  // A newer connection cancels a pending recovery; stale work cannot reopen it.
  independent.handleClientDisconnected(); independent.handleClientConnected();
  clockMs += 1000; vTaskDelay(1); assert(advertisingStarts == starts + 1);
  clockMs = UINT32_MAX - 499;
  independent.handleClientDisconnected(); clockMs += 499;
  vTaskDelay(1); assert(advertisingStarts == starts + 1);
  clockMs += 2; until([&] { return advertisingStarts == starts + 2; });
  // A failed/slow BLE API must finish before the stack can be destroyed.
  blockAdvertising = true; independent.handleClientDisconnected(); clockMs += 500;
  until([] { return inAdvertising.load(); });
  const auto deinitBefore = deinitializations.load();
  std::thread shutdown([&] { independent.stop(); });
  vTaskDelay(1); assert(deinitializations == deinitBefore);
  blockAdvertising = false; shutdown.join(); recoveryWorker.join();
  assert(deinitializations == deinitBefore + 1);
  const auto stoppedStarts = advertisingStarts.load();
  independent.handleClientDisconnected(); clockMs += 1000; independent.loop();
  assert(advertisingStarts == stoppedStarts);
  // Memory pressure retains the original cooperative fallback.
  failWorkerCreation = true;
  photowall::BleProvisioningService fallback;
  fallback.begin("fixture-device", "fixture-version", "fixture-proof", true);
  fallback.handleClientConnected(); fallback.handleClientDisconnected(); clockMs += 500;
  fallback.loop(); assert(advertisingStarts == stoppedStarts + 1); fallback.stop();
  std::puts("PASS: advertising recovers without the main loop, cancels stale work, drains on shutdown and handles worker failure");
  std::puts("PASS: physical BLE confirmation, silent Wi-Fi success/failure/cancel/retry, cloud separation, shutdown priority and silent reconnect");
}

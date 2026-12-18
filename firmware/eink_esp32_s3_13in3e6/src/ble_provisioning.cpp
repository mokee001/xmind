#include "ble_provisioning.h"
#include "device_lifecycle.h"
#include "device_audio.h"
#include "device_buttons.h"

#include <ArduinoJson.h>
#include <BLE2902.h>
#include <BLEDevice.h>
#include <BLESecurity.h>
#include <Preferences.h>
#include <WiFi.h>
#include <esp_wifi.h>
#include <esp_random.h>
#include <esp_gap_ble_api.h>
#include <esp_gatt_defs.h>

namespace photowall {
namespace {

constexpr char kServiceUuid[] = "7d2e0001-6f7a-4f2b-9d3a-54d7f1b0a001";
constexpr char kInfoUuid[] = "7d2e0002-6f7a-4f2b-9d3a-54d7f1b0a001";
constexpr char kCommandUuid[] = "7d2e0003-6f7a-4f2b-9d3a-54d7f1b0a001";
constexpr char kEventUuid[] = "7d2e0004-6f7a-4f2b-9d3a-54d7f1b0a001";
constexpr uint8_t kFrameVersion = 1;
constexpr size_t kEventChunkBytes = 140;
constexpr uint32_t kWifiConnectTimeoutMs = 30000;
constexpr uint32_t kRestartDelayMs = 5000;
constexpr uint32_t kAdvertisingRestartDelayMs = 500;
constexpr size_t kMaximumNetworks = 20;
constexpr size_t kMaximumApiBaseBytes = 192;
constexpr uint8_t kProofButton = 0;

BleProvisioningService* activeService = nullptr;

class InfoCallbacks : public BLECharacteristicCallbacks {
 public:
  void onRead(BLECharacteristic*) override {
    if (activeService) activeService->refreshInfo();
  }
};

class CommandCallbacks : public BLECharacteristicCallbacks {
 public:
  void onWrite(BLECharacteristic* characteristic) override {
    if (activeService) activeService->handleCommandWrite(characteristic);
  }
};

class ServerCallbacks : public BLEServerCallbacks {
 public:
  void onConnect(BLEServer*, esp_ble_gatts_cb_param_t* event) override {
    if (event) Serial.printf("BLE link peer suffix: %02x%02x\n",
        event->connect.remote_bda[4], event->connect.remote_bda[5]);
    if (activeService) activeService->handleClientConnected();
  }

  void onDisconnect(BLEServer*, esp_ble_gatts_cb_param_t* event) override {
    Serial.printf("BLE link closed: reason=0x%02x\n", event ? event->disconnect.reason : 0);
    if (activeService) activeService->handleClientDisconnected();
  }
};

class SecurityCallbacks : public BLESecurityCallbacks {
 public:
  uint32_t onPassKeyRequest() override { return 0; }
  void onPassKeyNotify(uint32_t) override {}
  bool onSecurityRequest() override { return true; }
  void onAuthenticationComplete(esp_ble_auth_cmpl_t result) override {
    if (!result.success) Serial.println("BLE secure session authentication failed");
  }
  bool onConfirmPIN(uint32_t) override { return true; }
};

InfoCallbacks infoCallbacks;
CommandCallbacks commandCallbacks;
ServerCallbacks serverCallbacks;
SecurityCallbacks securityCallbacks;

String createReconnectToken() {
  char token[33];
  for (size_t i = 0; i < 4; ++i)
    snprintf(token + i * 8, 9, "%08lx", static_cast<unsigned long>(esp_random()));
  return String(token);
}

String jsonString(const JsonDocument& document) {
  String output;
  serializeJson(document, output);
  return output;
}

String normalizeApiBase(String value) {
  value.trim();
  while (value.endsWith("/")) value.remove(value.length() - 1);
  if (value.length() > kMaximumApiBaseBytes ||
      (!value.startsWith("http://") && !value.startsWith("https://"))) {
    return "";
  }
  return value;
}

}  // namespace

BleProvisioningService bleProvisioning;

void BleProvisioningService::begin(
    const String& deviceId, const String& firmwareVersion, const String& setupToken,
    bool preserveDeviceToken) {
  if (active_) return;
  deviceId_ = deviceId;
  firmwareVersion_ = firmwareVersion;
  setupToken_ = setupToken;
  preserveDeviceToken_ = preserveDeviceToken;
  Preferences trusted;
  trusted.begin("photowall", true);
  reconnectToken_ = trusted.getString("ble_auth", "");
  trusted.end();
  status_ = "idle";
  advertisingRestartAt_ = 0;
  activeService = this;
  static bool scanDiagnosticsRegistered = false;
  if (!scanDiagnosticsRegistered) {
    WiFi.onEvent([](arduino_event_id_t, arduino_event_info_t info) {
      Serial.printf("BLE Wi-Fi driver scan done: status=%lu count=%u id=%u\n",
          static_cast<unsigned long>(info.wifi_scan_done.status),
          info.wifi_scan_done.number, info.wifi_scan_done.scan_id);
    }, ARDUINO_EVENT_WIFI_SCAN_DONE);
    WiFi.onEvent([](arduino_event_id_t event, arduino_event_info_t info) {
      if (event == ARDUINO_EVENT_WIFI_STA_DISCONNECTED) {
        if (activeService) activeService->noteWifiDisconnected();
        // A deliberate cancellation is not a new association failure.
        if (info.wifi_sta_disconnected.reason != WIFI_REASON_ASSOC_LEAVE && activeService)
          activeService->handleWifiFailure(info.wifi_sta_disconnected.ssid, info.wifi_sta_disconnected.ssid_len, info.wifi_sta_disconnected.reason);
        Serial.printf("BLE Wi-Fi disconnected: reason=%u rssi=%d\n",
            info.wifi_sta_disconnected.reason, info.wifi_sta_disconnected.rssi);
      } else if (event == ARDUINO_EVENT_WIFI_STA_CONNECTED) {
        Serial.printf("BLE Wi-Fi associated: channel=%u auth=%u\n",
            info.wifi_sta_connected.channel, info.wifi_sta_connected.authmode);
      } else if (event == ARDUINO_EVENT_WIFI_STA_GOT_IP) {
        Serial.println("BLE Wi-Fi DHCP address acquired");
      } else if (event == ARDUINO_EVENT_WIFI_STA_LOST_IP) {
        Serial.println("BLE Wi-Fi DHCP address lost");
      }
    });
    scanDiagnosticsRegistered = true;
  }
  pinMode(kProofButton, INPUT_PULLUP);
  // Advertising/GATT reconnection must not interrupt the current Wi-Fi link.
  // Network changes happen only after a physically authorized provision command.

  String advertisedName = "PhotoWall-" + deviceId.substring(deviceId.length() - 4);
  advertisedName.toUpperCase();
  BLEDevice::init(advertisedName);
  BLEDevice::setMTU(185);
  BLEDevice::setEncryptionLevel(ESP_BLE_SEC_ENCRYPT);
  BLEDevice::setSecurityCallbacks(&securityCallbacks);

  BLESecurity security;
  security.setAuthenticationMode(ESP_LE_AUTH_REQ_SC_BOND);
  security.setCapability(ESP_IO_CAP_NONE);
  security.setKeySize(16);
  security.setInitEncryptionKey(ESP_BLE_ENC_KEY_MASK | ESP_BLE_ID_KEY_MASK);
  security.setRespEncryptionKey(ESP_BLE_ENC_KEY_MASK | ESP_BLE_ID_KEY_MASK);

  BLEServer* server = BLEDevice::createServer();
  server->setCallbacks(&serverCallbacks);
  BLEService* service = server->createService(BLEUUID(String(kServiceUuid)), 16);

  infoCharacteristic_ = service->createCharacteristic(kInfoUuid, BLECharacteristic::PROPERTY_READ);
  infoCharacteristic_->setAccessPermissions(ESP_GATT_PERM_READ_ENCRYPTED);
  advertisedName_ = advertisedName;
  infoCharacteristic_->setCallbacks(&infoCallbacks);
  refreshInfo();

  BLECharacteristic* commandCharacteristic = service->createCharacteristic(
      kCommandUuid, BLECharacteristic::PROPERTY_WRITE | BLECharacteristic::PROPERTY_WRITE_NR);
  commandCharacteristic->setAccessPermissions(ESP_GATT_PERM_WRITE_ENCRYPTED);
  commandCharacteristic->setCallbacks(&commandCallbacks);

  eventCharacteristic_ = service->createCharacteristic(
      kEventUuid, BLECharacteristic::PROPERTY_READ | BLECharacteristic::PROPERTY_NOTIFY);
  eventCharacteristic_->setAccessPermissions(ESP_GATT_PERM_READ_ENCRYPTED);
  BLE2902* notifications = new BLE2902();
  notifications->setNotifications(true);
  notifications->setAccessPermissions(ESP_GATT_PERM_READ_ENCRYPTED | ESP_GATT_PERM_WRITE_ENCRYPTED);
  eventCharacteristic_->addDescriptor(notifications);
  service->start();

  BLEAdvertising* advertising = BLEDevice::getAdvertising();
  advertising->addServiceUUID(kServiceUuid);
  advertising->setScanResponse(true);
  advertising->setMinPreferred(0x06);
  advertising->setMaxPreferred(0x12);
  advertising->start();
  active_ = true;
  startAdvertisingRecovery();
  Serial.printf("BLE advertising ready: %s\n", advertisedName.c_str());
}

void BleProvisioningService::startAdvertisingRecovery() {
  advertisingWorkerRunning_ = true;
  if (xTaskCreate(advertisingRecoveryTask, "pw-ble-advert", 4096, this, 1, nullptr) != pdPASS) {
    advertisingWorkerRunning_ = false;
    Serial.println("BLE advertising worker unavailable: cooperative recovery only");
  }
}

void BleProvisioningService::advertisingRecoveryTask(void* context) {
  auto* service = static_cast<BleProvisioningService*>(context);
  // The Arduino loop may spend minutes downloading or refreshing an E Ink frame.
  // Only advertising recovery runs here; privileged provisioning stays in loop().
  while (service->active_.load()) {
    service->recoverAdvertising();
    vTaskDelay(pdMS_TO_TICKS(25));
  }
  service->advertisingWorkerRunning_ = false;
  vTaskDelete(nullptr);
}

void BleProvisioningService::recoverAdvertising() {
  uint32_t due = advertisingRestartAt_.load();
  if (!due || static_cast<int32_t>(millis() - due) < 0 ||
      !advertisingRestartAt_.compare_exchange_strong(due, 0)) return;
  if (!active_ || clientConnected_ || restartAt_ != 0) return;
  BLEDevice::startAdvertising();
  // A connection or shutdown can arrive while the BLE API is executing.
  // stop() waits for this worker before deinitializing the Bluetooth stack.
  if (!active_ || clientConnected_ || restartAt_ != 0) {
    BLEDevice::stopAdvertising();
    return;
  }
  Serial.printf("BLE advertising recovered: uptime_ms=%lu\n", static_cast<unsigned long>(millis()));
}

void BleProvisioningService::loop() {
  if (!active_) return;

  char command[kCommandBufferBytes] = {};
  bool hasCommand = false;
  uint32_t session = 0;
  portENTER_CRITICAL(&commandMux_);
  if (commandReady_) {
    session = session_;
    memcpy(command, pendingCommand_, sizeof(command));
    commandReady_ = false;
    hasCommand = true;
  }
  portEXIT_CRITICAL(&commandMux_);
  if (hasCommand) processCommand(command, session);

  if (scanRequested_) {
    scanNetworks();
    scanRequested_ = false;
  }
  if (wifiConnecting_) processWifiConnection();
  if (!advertisingWorkerRunning_) recoverAdvertising();
}

bool BleProvisioningService::readyToRestart() const {
  return active_ && restartAt_ != 0 && static_cast<int32_t>(millis() - restartAt_) >= 0;
}

void BleProvisioningService::refreshInfo() {
  if (!infoCharacteristic_) return;
  const bool wifi = WiFi.status() == WL_CONNECTED;
  JsonDocument info;
  info["deviceId"] = deviceId_;
  info["deviceName"] = advertisedName_;
  info["firmwareVersion"] = firmwareVersion_;
  info["requiresPhysicalConfirmation"] = true;
  info["physicalConfirmationMode"] = "shortPress";
  info["supportsLinkReconnect"] = true;
  info["supportsProvisioningReconnect"] = true;
  info["wifiConnected"] = wifi;
  info["cloudConnected"] = wifi && cloudContactSeen_ && millis() - cloudContactAt_ <= 30000;
  infoCharacteristic_->setValue(jsonString(info));
}

void BleProvisioningService::noteWifiDisconnected() { cloudContactSeen_ = false; }

void BleProvisioningService::noteCloudContact() {
  cloudContactAt_ = millis(); cloudContactSeen_ = true;
}

bool BleProvisioningService::busyForControls() const {
  // A physically authorized setup session owns Wi-Fi until the phone leaves.
  // In particular, startup/normal reconnect must not restart the old AP while
  // the user is scanning or choosing a new network.
  return (clientConnected_ && clientAuthorized_) || scanRequested_ ||
      wifiConnecting_ || cloudBootstrapPending_ || restartAt_ != 0;
}

void BleProvisioningService::stop() {
  if (!active_.exchange(false)) return;
  advertisingRestartAt_ = 0;
  // Drain an in-flight advertising API call before freeing BLE resources.
  while (advertisingWorkerRunning_) delay(1);
  BLEDevice::stopAdvertising();
  BLEDevice::deinit(true);
  portENTER_CRITICAL(&commandMux_);
  clientConnected_ = false;
  clientAuthorized_ = false;
  commandReady_ = false;
  externalProof_.clear();
  portEXIT_CRITICAL(&commandMux_);
  advertisingRestartAt_ = 0;
  activeService = nullptr;
}

bool BleProvisioningService::active() const { return active_; }

bool BleProvisioningService::cloudBootstrapPending() const {
  return cloudBootstrapPending_;
}

void BleProvisioningService::completeCloudBootstrap(bool success, const String& message) {
  if (!cloudBootstrapPending_) return;
  cloudBootstrapPending_ = false;
  if (success) {
    setStatus("connected", message.isEmpty() ? "设备已连接云端" : message);
    restartAt_ = millis() + kRestartDelayMs;
  } else {
    setStatus("cloud_unreachable",
              message.isEmpty() ? "无法连接 PhotoWall 云端，请检查网络后重试" : message,
              "cloud_unreachable");
  }
}

void BleProvisioningService::handleClientConnected() {
  resetCommandFrame();
  portENTER_CRITICAL(&commandMux_);
  ++session_;
  connectedAt_ = millis();
  externalProof_.clear();
  commandReady_ = false;
  clientConnected_ = true;
  clientAuthorized_ = false;
  portEXIT_CRITICAL(&commandMux_);
  advertisingRestartAt_ = 0;
  // A known phone may reconnect for a link only. Do not ask it to reconfigure
  // Wi-Fi; authorization is still required before any privileged command.
  setStatus("linked", "蓝牙已连接");
  Serial.printf("BLE link connected: session=%lu uptime_ms=%lu\n",
      static_cast<unsigned long>(session_), static_cast<unsigned long>(millis()));
}

void BleProvisioningService::handleClientDisconnected() {
  resetCommandFrame();
  portENTER_CRITICAL(&commandMux_);
  ++session_;
  externalProof_.clear();
  commandReady_ = false;
  clientConnected_ = false;
  clientAuthorized_ = false;
  portEXIT_CRITICAL(&commandMux_);
  if (active_ && restartAt_ == 0) {
    const uint32_t due = millis() + kAdvertisingRestartDelayMs;
    advertisingRestartAt_ = due ? due : 1; // Zero is the idle sentinel, even at timer rollover.
  }
  Serial.printf("BLE link disconnected: session=%lu uptime_ms=%lu\n",
      static_cast<unsigned long>(session_), static_cast<unsigned long>(millis()));
}

void BleProvisioningService::confirmExternalClick(uint32_t pressedAt, uint32_t releasedAt) {
  portENTER_CRITICAL(&commandMux_);
  const bool granted = clientConnected_ && !clientAuthorized_ &&
      externalProof_.grantForConnection(millis(), connectedAt_, pressedAt, releasedAt);
  portEXIT_CRITICAL(&commandMux_);
  if (granted) Serial.println("GPIO40: physical confirmation available for current BLE connection");
}

void BleProvisioningService::resetCommandFrame() {
  commandFrameLength_ = 0;
  commandMessageId_ = 0;
  commandNextSequence_ = 0;
  commandTotalChunks_ = 0;
}

void BleProvisioningService::handleCommandWrite(BLECharacteristic* characteristic) {
  const uint8_t* data = characteristic->getData();
  const size_t length = characteristic->getLength();
  if (!data || length < 5 || data[0] != kFrameVersion) {
    resetCommandFrame();
    return;
  }

  const uint8_t messageId = data[1];
  const uint8_t sequence = data[2];
  const uint8_t total = data[3];
  if (total == 0 || sequence >= total) {
    resetCommandFrame();
    return;
  }
  if (sequence == 0) {
    resetCommandFrame();
    commandMessageId_ = messageId;
    commandTotalChunks_ = total;
  }
  if (messageId != commandMessageId_ || total != commandTotalChunks_ ||
      sequence != commandNextSequence_) {
    resetCommandFrame();
    return;
  }

  const size_t payloadLength = length - 4;
  if (commandFrameLength_ + payloadLength >= sizeof(commandFrame_)) {
    resetCommandFrame();
    return;
  }
  memcpy(commandFrame_ + commandFrameLength_, data + 4, payloadLength);
  commandFrameLength_ += payloadLength;
  commandNextSequence_++;
  if (commandNextSequence_ != commandTotalChunks_) return;

  commandFrame_[commandFrameLength_] = '\0';
  portENTER_CRITICAL(&commandMux_);
  if (!commandReady_) {
    memcpy(pendingCommand_, commandFrame_, commandFrameLength_ + 1);
    commandReady_ = true;
  }
  portEXIT_CRITICAL(&commandMux_);
  resetCommandFrame();
}

void BleProvisioningService::processCommand(const char* command, uint32_t session) {
  JsonDocument document;
  if (deserializeJson(document, command)) {
    setStatus("error", "蓝牙命令格式无效", "invalid_command");
    return;
  }
  const String operation = document["op"] | "";
  if (operation == "authorize") {
    const bool bootHeld = digitalRead(kProofButton) == LOW;
    const String reconnectProof = document["reconnectToken"] | "";
    const bool trustedReconnect = !reconnectToken_.isEmpty() && reconnectProof == reconnectToken_;
    portENTER_CRITICAL(&commandMux_);
    const bool confirmed = clientConnected_ && session == session_ &&
        (clientAuthorized_ || trustedReconnect || externalProof_.consume(millis()) || bootHeld);
    if (confirmed) clientAuthorized_ = true;
    portEXIT_CRITICAL(&commandMux_);
    if (!confirmed) {
      setStatus("awaiting_confirmation", "请短按设备侧键确认连接");
      return;
    }
    // The reusable capability is issued only after physical confirmation.
    // It travels only over encrypted GATT, is never advertised, and is revoked
    // with the binding/reset. A Bluetooth UUID alone grants no setup access.
    if (reconnectToken_.isEmpty()) {
      reconnectToken_ = createReconnectToken();
      Preferences trusted; trusted.begin("photowall", false);
      trusted.putString("ble_auth", reconnectToken_); trusted.end();
    }
    JsonDocument event;
    event["type"] = "authorization";
    event["status"] = "authorized";
    event["deviceId"] = deviceId_;
    event["setupToken"] = setupToken_;
    event["reconnectToken"] = reconnectToken_;
    sendEvent(jsonString(event));
    setStatus("idle", "设备物理确认已通过");
    return;
  }

  const String suppliedToken = document["setupToken"] | "";
  portENTER_CRITICAL(&commandMux_);
  const bool authorized = clientConnected_ && session == session_ && clientAuthorized_;
  portEXIT_CRITICAL(&commandMux_);
  if (!authorized || suppliedToken.isEmpty() || suppliedToken != setupToken_) {
    setStatus("error", "设备凭证校验失败", "invalid_setup_token");
    return;
  }

  if (operation == "scan") {
    if (wifiConnecting_ || cloudBootstrapPending_ || restartAt_ != 0) {
      setStatus("error", "设备正在连接 Wi-Fi", "busy");
      return;
    }
    if (scanRequested_) {
      setStatus("scanning", "正在扫描附近 Wi-Fi");
      return;
    }
    scanRequested_ = true;
    setStatus("scanning", "正在扫描附近 Wi-Fi");
    return;
  }
  if (operation == "provision") {
    const String ssid = document["ssid"] | "";
    const String password = document["password"] | "";
    const String requestedApiBase = normalizeApiBase(String(document["apiBase"] | ""));
    if (ssid.isEmpty() || ssid.length() > 32 || password.length() > 64) {
      setStatus("error", "Wi-Fi 凭据格式无效", "invalid_credentials");
      return;
    }
    if (requestedApiBase.isEmpty()) {
      setStatus("error", "PhotoWall 服务地址无效", "invalid_api_base");
      return;
    }
    if (wifiConnecting_ || cloudBootstrapPending_ || restartAt_ != 0) {
      setStatus("connecting", "正在连接家庭 Wi-Fi");
      return;
    }
    startWifiConnection(ssid, password, requestedApiBase);
    return;
  }
  if (operation == "cancel") {
    scanRequested_ = false;
    WiFi.scanDelete();
    armWifiAttempt(false);
    if (wifiConnecting_) esp_wifi_disconnect();
    wifiConnecting_ = false;
    cloudBootstrapPending_ = false;
    pendingSsid_ = "";
    pendingPassword_ = "";
    pendingApiBase_ = "";
    setStatus("idle", "已取消配网");
    return;
  }
  setStatus("error", "不支持的蓝牙命令", "unsupported_command");
}

void BleProvisioningService::scanNetworks() {
  // Arduino's scan cache deletion does not cancel an in-progress connection.
  // Stop retrying a missing old AP before scanning, without dropping a working
  // connection or erasing stored credentials. Normal reconnect resumes through
  // connectWifi() after this authorized BLE session has disconnected.
  WiFi.setAutoReconnect(false);
  if (WiFi.getMode() == WIFI_OFF) WiFi.mode(WIFI_STA);
  // Arduino 3.2 STA.disconnect() returns early when connected()==false,
  // including the still-connecting state. Cancel at the driver level instead.
  if (WiFi.status() != WL_CONNECTED) {
    const auto result = esp_wifi_disconnect();
    Serial.printf("BLE Wi-Fi connection attempt cancelled: %d\n", result);
  }
  WiFi.scanDelete();
  delay(150);
  Serial.printf("BLE Wi-Fi scan begin: mode=%d status=%d\n", WiFi.getMode(), WiFi.status());
  int count = WiFi.scanNetworks(false, true);
  Serial.printf("BLE Wi-Fi scan result: %d\n", count);
  // An empty active scan is not conclusive: listen for beacon frames once.
  // This also retries driver errors, within the phone's 20-second scan deadline.
  if (count <= 0) {
    esp_wifi_scan_stop();
    if (WiFi.status() != WL_CONNECTED) esp_wifi_disconnect();
    WiFi.scanDelete();
    delay(250);
    count = WiFi.scanNetworks(false, true, true, 400);
    Serial.printf("BLE Wi-Fi scan retry result: %d\n", count);
  }
  if (count < 0) {
    WiFi.scanDelete();
    setStatus("error", "Wi-Fi 扫描失败", "scan_failed");
    return;
  }

  JsonDocument event;
  event["type"] = "wifi_networks";
  JsonArray networks = event["networks"].to<JsonArray>();
  size_t added = 0;
  for (int index = 0; index < count && added < kMaximumNetworks; ++index) {
    const String ssid = WiFi.SSID(index);
    if (ssid.isEmpty()) continue;
    bool duplicate = false;
    for (JsonObject existing : networks) {
      if (String(existing["ssid"] | "") == ssid) {
        duplicate = true;
        break;
      }
    }
    if (duplicate) continue;
    JsonObject network = networks.add<JsonObject>();
    network["ssid"] = ssid;
    network["signalStrength"] = WiFi.RSSI(index);
    network["secure"] = WiFi.encryptionType(index) != WIFI_AUTH_OPEN;
    added++;
  }
  WiFi.scanDelete();
  sendEvent(jsonString(event));
  setStatus("awaiting_credentials", "请选择家庭 Wi-Fi");
}

void BleProvisioningService::startWifiConnection(
    const String& ssid, const String& password, const String& apiBase) {
  pendingSsid_ = ssid;
  pendingPassword_ = password;
  pendingApiBase_ = apiBase;
  scanRequested_ = false;
  cloudBootstrapPending_ = false;
  WiFi.scanDelete();
  WiFi.persistent(false);
  WiFi.setAutoReconnect(false);
  if (WiFi.getMode() == WIFI_OFF) WiFi.mode(WIFI_STA);
  // Cancel the driver even if association/DHCP has not completed. Arduino's
  // disconnect wrapper returns early in those states, leaving the old attempt.
  armWifiAttempt(false);
  const auto disconnectResult = esp_wifi_disconnect();
  delay(150);
  // begin() can return the previous attempt's NO_SSID/CONNECT_FAILED status.
  // Only a fresh driver failure may terminate this new attempt early.
  armWifiAttempt(true);
  const auto beginStatus = WiFi.begin(pendingSsid_.c_str(), pendingPassword_.c_str());
  Serial.printf("BLE Wi-Fi connect begin: cancel=%d status=%d mode=%d\n",
      disconnectResult, beginStatus, WiFi.getMode());
  wifiConnectStartedAt_ = millis();
  wifiConnecting_ = true;
  setStatus("connecting", "正在连接家庭 Wi-Fi");
  Serial.printf("BLE provisioning connecting to Wi-Fi %s\n", pendingSsid_.c_str());
}

void BleProvisioningService::armWifiAttempt(bool active) {
  portENTER_CRITICAL(&commandMux_);
  wifiAttemptActive_ = active;
  wifiFailureReason_ = 0;
  wifiAttemptSsidLength_ = active ? pendingSsid_.length() : 0;
  if (active) memcpy(wifiAttemptSsid_, pendingSsid_.c_str(), wifiAttemptSsidLength_);
  portEXIT_CRITICAL(&commandMux_);
}

void BleProvisioningService::handleWifiFailure(const uint8_t* ssid, size_t length, uint8_t reason) {
  portENTER_CRITICAL(&commandMux_);
  if (wifiAttemptActive_ && reason != WIFI_REASON_ASSOC_LEAVE && length == wifiAttemptSsidLength_ &&
      memcmp(ssid, wifiAttemptSsid_, length) == 0) wifiFailureReason_ = reason;
  portEXIT_CRITICAL(&commandMux_);
}

void BleProvisioningService::processWifiConnection() {
  if (!wifiConnecting_) return;
  const wl_status_t wifiStatus = WiFi.status();
  if (wifiStatus == WL_CONNECTED) {
    armWifiAttempt(false);
    Preferences preferences;
    preferences.begin("photowall", false);
    preferences.putString("ssid", pendingSsid_);
    preferences.putString("pass", pendingPassword_);
    preferences.putString("api", pendingApiBase_);
    preferences.putString("setup", setupToken_);
    preferences.putBool("force_setup", true);
    preferences.putUChar(kClaimCueKey, static_cast<uint8_t>(ClaimCue::Submitted));
    preferences.remove(kWifiSetupCueKey);
    if (!preserveDeviceToken_) preferences.remove("token");
    preferences.remove("revision");
    preferences.end();
    pendingPassword_ = "";
    pendingApiBase_ = "";
    wifiConnecting_ = false;
    cloudBootstrapPending_ = true;
    setStatus("connecting", "Wi-Fi 已连接，正在连接 PhotoWall 服务");
    // Network success is separate from cloud availability and account binding.
    // wifiConnecting_ was cleared before playback, so subsequent loops are silent.
    if (!devicePowerOffPending()) playDeviceSound(DeviceSound::WifiConnected);
    return;
  }
  // Arduino retries its first failed association even with auto-reconnect off.
  // Keep the attempt alive for that retry; a transient failure is not terminal.
  if (millis() - wifiConnectStartedAt_ < kWifiConnectTimeoutMs) return;
  portENTER_CRITICAL(&commandMux_);
  const uint8_t failureReason = wifiFailureReason_;
  portEXIT_CRITICAL(&commandMux_);
  armWifiAttempt(false);
  Serial.printf("BLE Wi-Fi connect deadline: status=%d reason=%u elapsed=%lu\n",
      wifiStatus, failureReason, static_cast<unsigned long>(millis() - wifiConnectStartedAt_));
  esp_wifi_disconnect();
  pendingPassword_ = "";
  pendingApiBase_ = "";
  wifiConnecting_ = false;
  if (failureReason == WIFI_REASON_AUTH_FAIL) {
    setStatus("wrong_password", "Wi-Fi 密码错误，请重试", "wrong_password");
  } else if (failureReason == WIFI_REASON_NO_AP_FOUND) {
    setStatus("network_not_found", "没有找到该 Wi-Fi", "network_not_found");
  } else {
    setStatus("timeout", "连接 Wi-Fi 超时，请重试", "timeout");
  }
}

void BleProvisioningService::setStatus(
    const char* status, const String& message, const String& errorCode) {
  status_ = status;
  Serial.printf("BLE Wi-Fi provisioning status: %s error=%s\n", status, errorCode.c_str());
  JsonDocument event;
  event["type"] = "status";
  event["status"] = status_;
  event["message"] = message;
  event["deviceId"] = deviceId_;
  event["localUrl"] = status_ == "connected" ? localUrl() : "";
  event["errorCode"] = errorCode;
  sendEvent(jsonString(event));
}

void BleProvisioningService::sendEvent(const String& json) {
  if (!eventCharacteristic_) return;
  eventCharacteristic_->setValue(json);
  if (!clientConnected_) return;

  static uint8_t messageId = 0;
  messageId++;
  const size_t totalChunks = (json.length() + kEventChunkBytes - 1) / kEventChunkBytes;
  for (size_t sequence = 0; sequence < totalChunks; ++sequence) {
    const size_t offset = sequence * kEventChunkBytes;
    const size_t payloadLength = min(kEventChunkBytes, json.length() - offset);
    uint8_t frame[kEventChunkBytes + 4];
    frame[0] = kFrameVersion;
    frame[1] = messageId;
    frame[2] = static_cast<uint8_t>(sequence);
    frame[3] = static_cast<uint8_t>(totalChunks);
    memcpy(frame + 4, json.c_str() + offset, payloadLength);
    eventCharacteristic_->setValue(frame, payloadLength + 4);
    eventCharacteristic_->notify();
    delay(20);
  }
}

String BleProvisioningService::localUrl() const {
  String suffix = deviceId_.substring(deviceId_.length() - 4);
  suffix.toLowerCase();
  return "http://photowall-" + suffix + ".local";
}

}  // namespace photowall

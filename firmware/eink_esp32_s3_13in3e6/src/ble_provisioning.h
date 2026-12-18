#pragma once

#include <Arduino.h>
#include <atomic>
#include "physical_confirmation.h"

class BLECharacteristic;

namespace photowall {

class BleProvisioningService {
 public:
  void begin(const String& deviceId, const String& firmwareVersion, const String& setupToken,
             bool preserveDeviceToken = false);
  void loop();
  void stop();
  bool active() const;
  void confirmExternalClick(uint32_t pressedAt, uint32_t releasedAt);
  bool busyForControls() const;
  bool readyToRestart() const;
  bool cloudBootstrapPending() const;
  void completeCloudBootstrap(bool success, const String& message = "");

  void refreshInfo();
  void noteCloudContact();
  void noteWifiDisconnected();
  void handleCommandWrite(BLECharacteristic* characteristic);
  void handleClientConnected();
  void handleClientDisconnected();
  void handleWifiFailure(const uint8_t* ssid, size_t length, uint8_t reason);

 private:
  static constexpr size_t kCommandBufferBytes = 768;

  void processCommand(const char* command, uint32_t session);
  void scanNetworks();
  void startWifiConnection(
      const String& ssid, const String& password, const String& apiBase);
  void processWifiConnection();
  void armWifiAttempt(bool active);
  void setStatus(const char* status, const String& message = "", const String& errorCode = "");
  void sendEvent(const String& json);
  String localUrl() const;
  void resetCommandFrame();
  void startAdvertisingRecovery();
  void recoverAdvertising();
  static void advertisingRecoveryTask(void* context);

  BLECharacteristic* infoCharacteristic_ = nullptr;
  BLECharacteristic* eventCharacteristic_ = nullptr;
  String deviceId_;
  String firmwareVersion_;
  String setupToken_;
  String advertisedName_;
  String reconnectToken_;
  uint32_t cloudContactAt_ = 0;
  bool cloudContactSeen_ = false;
  String pendingSsid_;
  String pendingPassword_;
  String pendingApiBase_;
  String status_ = "idle";
  char commandFrame_[kCommandBufferBytes] = {};
  char pendingCommand_[kCommandBufferBytes] = {};
  size_t commandFrameLength_ = 0;
  uint8_t commandMessageId_ = 0;
  uint8_t commandNextSequence_ = 0;
  uint8_t commandTotalChunks_ = 0;
  volatile bool commandReady_ = false;
  std::atomic<bool> active_{false};
  std::atomic<bool> clientConnected_{false};
  std::atomic<bool> advertisingWorkerRunning_{false};
  bool clientAuthorized_ = false;
  uint32_t session_ = 0;
  uint32_t connectedAt_ = 0;
  PhysicalConfirmationWindow externalProof_;
  bool scanRequested_ = false;
  bool wifiConnecting_ = false;
  uint8_t wifiFailureReason_ = 0;
  bool wifiAttemptActive_ = false;
  uint8_t wifiAttemptSsid_[32] = {};
  size_t wifiAttemptSsidLength_ = 0;
  bool cloudBootstrapPending_ = false;
  bool preserveDeviceToken_ = false;
  uint32_t wifiConnectStartedAt_ = 0;
  std::atomic<uint32_t> restartAt_{0};
  std::atomic<uint32_t> advertisingRestartAt_{0};
  portMUX_TYPE commandMux_ = portMUX_INITIALIZER_UNLOCKED;
};

extern BleProvisioningService bleProvisioning;

}  // namespace photowall

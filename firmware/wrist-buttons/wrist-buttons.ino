// wrist-buttons: the wristband. 3 buttons -> Bluetooth -> iPhone app.
//
//   A: play / pause      | hold = Mark (flag this moment)
//   B: repeat section    | hold = previous section
//   C: next section      | hold = restart song
//
// Each button: one leg to its pin, the other leg to GND. No resistors (the pin's own pull-up is used).
// Runs on the ESP32-S3 dev board for testing, and on a small ESP32-C3 board for the real wristband.
// Arduino IDE: ESP32 core 3.3.13. Board "ESP32S3 Dev Module" or "ESP32C3 Dev Module".

#include <BLEDevice.h>
#include <BLEServer.h>
#include <BLEUtils.h>
#include <BLE2902.h>

#if CONFIG_IDF_TARGET_ESP32C3
const int BUTTON_PINS[3] = {3, 4, 5};   // ESP32-C3 SuperMini
#else
const int BUTTON_PINS[3] = {5, 6, 7};   // ESP32-S3 dev board
#endif

const unsigned long DEBOUNCE_MS = 30;     // ignore the contact bouncing
const unsigned long LONG_PRESS_MS = 600;  // held this long = long press

#define SERVICE_UUID "6E400020-5A7E-4B1E-9C1D-000000000001"
#define BUTTON_UUID  "6E400021-5A7E-4B1E-9C1D-000000000001"

BLECharacteristic* buttonChar;
volatile bool connected = false;
uint8_t sequence = 0;

struct Button {
  bool reading = HIGH;
  bool down = false;
  bool longSent = false;
  unsigned long changedAt = 0;
  unsigned long downAt = 0;
};
Button buttons[3];

class ServerCallbacks : public BLEServerCallbacks {
  void onConnect(BLEServer* server) override { connected = true; }
  void onDisconnect(BLEServer* server) override {
    connected = false;
    BLEDevice::startAdvertising();
  }
};

// Each press goes out as 3 bytes: button (0-2), long (0/1), a counter.
// The counter lets the app ignore a press that arrives twice.
void sendPress(uint8_t button, bool longPress) {
  sequence++;
  uint8_t packet[3] = {button, (uint8_t)(longPress ? 1 : 0), sequence};
  buttonChar->setValue(packet, 3);
  if (connected) buttonChar->notify();
  Serial.printf("button %c %s%s\n", 'A' + button, longPress ? "hold" : "press",
                connected ? "" : " (app not connected)");
}

void setup() {
  Serial.begin(115200);
  for (int i = 0; i < 3; i++) pinMode(BUTTON_PINS[i], INPUT_PULLUP);

  BLEDevice::init("SmartSkate-Wrist");
  BLEServer* server = BLEDevice::createServer();
  server->setCallbacks(new ServerCallbacks());
  BLEService* service = server->createService(SERVICE_UUID);
  buttonChar = service->createCharacteristic(
      BUTTON_UUID, BLECharacteristic::PROPERTY_READ | BLECharacteristic::PROPERTY_NOTIFY);
  buttonChar->addDescriptor(new BLE2902());
  service->start();

  BLEAdvertising* adv = BLEDevice::getAdvertising();
  adv->addServiceUUID(SERVICE_UUID);
  adv->setScanResponse(true);
  BLEDevice::startAdvertising();
  Serial.println("wrist ready, advertising as SmartSkate-Wrist");
}

void loop() {
  unsigned long now = millis();
  for (int i = 0; i < 3; i++) {
    Button& b = buttons[i];
    bool r = digitalRead(BUTTON_PINS[i]);
    if (r != b.reading) { b.reading = r; b.changedAt = now; }
    if (now - b.changedAt < DEBOUNCE_MS) continue;

    bool pressed = (b.reading == LOW);
    if (pressed && !b.down) {                 // just pressed
      b.down = true;
      b.longSent = false;
      b.downAt = now;
    } else if (pressed && b.down && !b.longSent && now - b.downAt >= LONG_PRESS_MS) {
      b.longSent = true;                      // held long enough: send right away, don't wait for release
      sendPress(i, true);
    } else if (!pressed && b.down) {          // released
      b.down = false;
      if (!b.longSent) sendPress(i, false);
    }
  }
  delay(5);
}

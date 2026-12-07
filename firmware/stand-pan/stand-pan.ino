// stand-pan: the stand's ESP32-S3.
// The app sends a pan speed over Bluetooth about 20 times a second.
// If nothing arrives for 300 ms (app closed, phone out of range), the motor stops by itself.
//
// Works with either motor:
//   MOTOR_SERVO   = MG90S / SG90 (or any normal hobby servo)
//   MOTOR_STEPPER = 28BYJ-48 + ULN2003 board
//
// Bench test without the app: open Serial Monitor (115200) and type
//   l = turn left, r = turn right, s = stop, c = go back to centre
// Test without a laptop: press the BOOT button. It turns left, right, then back to the middle.
//
// Light on the board: blue blinking = waiting for the app, green = app connected,
// white = self-test running.
//
// Arduino IDE: ESP32 core 3.3.13 (not 4.0), board "ESP32S3 Dev Module",
// Partition Scheme "Huge APP (3MB No OTA/1MB SPIFFS)".

#include <BLEDevice.h>
#include <BLEServer.h>
#include <BLEUtils.h>

// ---------- pick the motor ----------
#define MOTOR_SERVO 1
#define MOTOR_STEPPER 2
#define MOTOR MOTOR_SERVO   // change to MOTOR_STEPPER for the 28BYJ-48

// ---------- pins ----------
const int SERVO_PIN = 4;                    // servo signal (orange wire)
const int STEP_PINS[4] = {15, 16, 17, 18};  // ULN2003 IN1..IN4

// ---------- motion limits ----------
#if MOTOR == MOTOR_SERVO
const float MAX_SPEED = 60;    // deg/s at full speed
#else
const float MAX_SPEED = 40;    // 28BYJ-48 is slow, it skips steps above ~50 deg/s
#endif
const float MAX_ACCEL = 150;   // deg/s^2, so the phone doesn't get jerked
const float LIMIT = 80;        // max degrees left or right of centre
const unsigned long TIMEOUT_MS = 300;

// ---------- bluetooth ----------
#define SERVICE_UUID "6E400010-5A7E-4B1E-9C1D-000000000001"
#define PAN_UUID     "6E400011-5A7E-4B1E-9C1D-000000000001"

volatile int appSpeed = 0;          // -100..100 from the app, + = turn right
volatile unsigned long lastCommand = 0;
volatile bool connected = false;

int manualSpeed = 0;                // from serial monitor
bool centering = false;

// self-test (BOOT button): go to each of these angles in turn
const int BOOT_PIN = 0;
const float TEST_STOPS[3] = {-40, 40, 0};
int testStep = -1;                  // -1 = not testing

float angle = 0;                    // degrees, 0 = centre
float velocity = 0;                 // deg/s
unsigned long lastUpdate = 0;

class ServerCallbacks : public BLEServerCallbacks {
  void onConnect(BLEServer* server) override {
    connected = true;
  }
  void onDisconnect(BLEServer* server) override {
    connected = false;
    appSpeed = 0;
    BLEDevice::startAdvertising();  // so the app can reconnect
  }
};

class PanCallbacks : public BLECharacteristicCallbacks {
  void onWrite(BLECharacteristic* c) override {
    if (c->getLength() < 1) return;
    int v = (int8_t)c->getData()[0];
    appSpeed = constrain(v, -100, 100);
    lastCommand = millis();
  }
};

// ---------- servo ----------
#if MOTOR == MOTOR_SERVO
void motorSetup() {
  ledcAttach(SERVO_PIN, 50, 14);   // 50 Hz, 14-bit
}
void motorWrite(float deg) {
  // -90..90 deg -> 500..2500 us pulse
  float us = 1500 + deg * (1000.0 / 90.0);
  ledcWrite(SERVO_PIN, (uint32_t)(us * 16384.0 / 20000.0));
}
void motorRun() {}
#endif

// ---------- stepper ----------
#if MOTOR == MOTOR_STEPPER
const float STEPS_PER_DEG = 4096.0 / 360.0;  // half steps
const uint8_t SEQ[8][4] = {
  {1,0,0,0},{1,1,0,0},{0,1,0,0},{0,1,1,0},
  {0,0,1,0},{0,0,1,1},{0,0,0,1},{1,0,0,1}};
long stepPos = 0;
long stepTarget = 0;
unsigned long lastStepUs = 0;
unsigned long lastMoveMs = 0;
bool coilsOn = false;

void coils(int phase) {
  for (int i = 0; i < 4; i++) digitalWrite(STEP_PINS[i], SEQ[phase][i]);
  coilsOn = true;
}
void coilsOff() {
  for (int i = 0; i < 4; i++) digitalWrite(STEP_PINS[i], LOW);
  coilsOn = false;
}
void motorSetup() {
  for (int i = 0; i < 4; i++) pinMode(STEP_PINS[i], OUTPUT);
  coilsOff();
}
void motorWrite(float deg) {
  stepTarget = lround(deg * STEPS_PER_DEG);
}
// called as often as possible from loop()
void motorRun() {
  unsigned long nowUs = micros();
  if (stepPos != stepTarget && nowUs - lastStepUs >= 1200) {   // max ~830 half steps/s
    stepPos += (stepTarget > stepPos) ? 1 : -1;
    coils(((stepPos % 8) + 8) % 8);
    lastStepUs = nowUs;
    lastMoveMs = millis();
  }
  // switch the coils off after 2 s still, so the motor doesn't get hot
  if (coilsOn && stepPos == stepTarget && millis() - lastMoveMs > 2000) coilsOff();
}
#endif

void readBootButton() {
  static bool wasDown = false;
  bool down = digitalRead(BOOT_PIN) == LOW;
  if (down && !wasDown && testStep < 0) {
    testStep = 0;
    centering = false;
    manualSpeed = 0;
    Serial.println("self-test: left, right, centre");
  }
  wasDown = down;
}

void showStatus(unsigned long now) {
#ifdef RGB_BUILTIN
  static int last = -1;
  int state;
  if (testStep >= 0) state = 3;                  // white
  else if (connected) state = 2;                  // green
  else state = ((now / 500) % 2) ? 1 : 0;         // blue blink
  if (state == last) return;
  last = state;
  if (state == 3) rgbLedWrite(RGB_BUILTIN, 20, 20, 20);
  if (state == 2) rgbLedWrite(RGB_BUILTIN, 0, 20, 0);
  if (state == 1) rgbLedWrite(RGB_BUILTIN, 0, 0, 20);
  if (state == 0) rgbLedWrite(RGB_BUILTIN, 0, 0, 0);
#endif
}

void readSerial() {
  while (Serial.available()) {
    char ch = Serial.read();
    if (ch == 'l') { manualSpeed = -40; centering = false; }
    if (ch == 'r') { manualSpeed = 40; centering = false; }
    if (ch == 's') { manualSpeed = 0; centering = false; }
    if (ch == 'c') { manualSpeed = 0; centering = true; }
  }
}

void setup() {
  Serial.begin(115200);
  pinMode(BOOT_PIN, INPUT_PULLUP);
  motorSetup();
  motorWrite(0);

  BLEDevice::init("SmartSkate-Stand");
  BLEServer* server = BLEDevice::createServer();
  server->setCallbacks(new ServerCallbacks());
  BLEService* service = server->createService(SERVICE_UUID);
  BLECharacteristic* pan = service->createCharacteristic(
      PAN_UUID, BLECharacteristic::PROPERTY_WRITE | BLECharacteristic::PROPERTY_WRITE_NR);
  pan->setCallbacks(new PanCallbacks());
  service->start();

  BLEAdvertising* adv = BLEDevice::getAdvertising();
  adv->addServiceUUID(SERVICE_UUID);
  adv->setScanResponse(true);
  BLEDevice::startAdvertising();

  Serial.println("stand ready, advertising as SmartSkate-Stand");
  Serial.println("type l / r / s / c to test the motor, or press BOOT for a self-test");
  lastUpdate = millis();
}

void loop() {
  readSerial();
  readBootButton();
  motorRun();

  unsigned long now = millis();
  if (now - lastUpdate < 10) return;   // update motion 100x a second
  float dt = (now - lastUpdate) / 1000.0;
  lastUpdate = now;

  showStatus(now);

  // which speed wins: self-test > centering > serial > app
  bool timedOut = (now - lastCommand) > TIMEOUT_MS;
  float speed = timedOut ? 0 : appSpeed;     // watchdog
  if (manualSpeed != 0) speed = manualSpeed;
  if (centering) {
    if (fabs(angle) < 1) { centering = false; speed = 0; }
    else speed = angle > 0 ? -30 : 30;
  }
  if (testStep >= 0) {
    float target = TEST_STOPS[testStep];
    if (fabs(angle - target) < 1) {
      speed = 0;
      testStep++;
      if (testStep >= 3) { testStep = -1; Serial.println("self-test done"); }
    } else {
      speed = angle > target ? -40 : 40;
    }
  }

  // ramp the velocity so starts and stops are smooth
  float wanted = speed / 100.0 * MAX_SPEED;
  float maxChange = MAX_ACCEL * dt;
  velocity += constrain(wanted - velocity, -maxChange, maxChange);
  angle += velocity * dt;
  if (angle > LIMIT)  { angle = LIMIT;  velocity = 0; }
  if (angle < -LIMIT) { angle = -LIMIT; velocity = 0; }
  motorWrite(angle);

  static unsigned long lastPrint = 0;
  if (now - lastPrint > 250) {
    lastPrint = now;
    Serial.printf("connected=%d app=%d timeout=%d angle=%.1f%s\n",
                  connected, (int)appSpeed, timedOut, angle,
                  fabs(angle) >= LIMIT ? "  (at limit)" : "");
  }
}

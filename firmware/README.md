# Firmware

ESP32-S3 sketches. Arduino IDE.

## Arduino IDE setup (once)

1. Arduino IDE > Settings > Additional boards manager URLs, add:
   `https://espressif.github.io/arduino-esp32/package_esp32_index.json`
2. Boards Manager, search "esp32" (by Espressif), install version **3.3.13**. Not 4.0, it changed the Bluetooth library.
3. Tools menu:
   - Board: **ESP32S3 Dev Module**
   - Partition Scheme: **Huge APP (3MB No OTA/1MB SPIFFS)** (the Bluetooth library is too big for the default)
   - Port: the ESP32 (shows up after plugging it in)
4. The board has two USB-C ports. Use the one labeled **COM** or **UART**. If you use the one labeled **USB**, set Tools > USB CDC On Boot > Enabled, or the Serial Monitor stays empty.

If upload gets stuck at "Connecting...": hold the **BOOT** button, press and let go of **RST**, then let go of BOOT and upload again.

## stand-pan (week 4)

The stand's ESP32. The app sends a pan speed over Bluetooth 20 times a second, from the tracking box. If nothing arrives for 300 ms, it stops by itself.

Works with the MG90S / SG90 servo (default) or the 28BYJ-48 stepper. To use the stepper, change one line at the top:
`#define MOTOR MOTOR_STEPPER`

### Wiring: SG90 servo

| Servo wire | ESP32-S3 |
| --- | --- |
| brown | GND |
| red | 5V (or a separate 5V supply, see below) |
| orange | GPIO 4 |

### Wiring: 28BYJ-48 + ULN2003

| ULN2003 | ESP32-S3 |
| --- | --- |
| IN1 / IN2 / IN3 / IN4 | GPIO 15 / 16 / 17 / 18 |
| + | 5V |
| - | GND |

The motor plugs into the white socket on the ULN2003 board.

### Power

The servo can't run off the ESP32's 5V pin: every time it moves, the ESP32 restarts (found this on 3 Dec). Final setup: 4xAA pack for the servo, power bank for the ESP32, shared GND, 1000 uF capacitor across the servo power. Full wiring in `docs/hardware.md`.

### Phone safety

The motor should only turn the phone, not hold it up. Put the phone clamp on a turntable or bearing (a small lazy susan works) and let the motor turn that. Never hang the phone off the SG90 horn up high. Keep the stand low and on the table for testing.

### Test without the app

Upload, open Serial Monitor at 115200, and type:
- `l` turn left, `r` turn right, `s` stop, `c` back to centre

It stops at 80° each side. The monitor prints the angle 4 times a second.

### Test without a laptop

Press the **BOOT** button on the ESP32: it turns left, right, then back to the middle.

Board light: blue blinking = waiting for the app, green = app connected, white = self-test.

## wrist-buttons (week 5)

The wristband: 3 buttons → Bluetooth → app. Wiring and button meanings in `docs/hardware.md`.

Test: upload, open Serial Monitor, press each button. It prints `button A press`, `button A hold`, etc. Then open the app's record screen: the bottom should say "Wrist connected" and the buttons control the music.

One ESP32 can run either stand-pan or wrist-buttons, not both. For both at once, the wristband needs its own board (ESP32-C3 SuperMini).

# Hardware

Two devices talk to the iPhone over Bluetooth. Nothing is wired to the phone or a laptop at the rink.

```
iPhone app  --BLE-->  stand (ESP32-S3 + MG90S servo)     pan speed, 20x a second
iPhone app  <--BLE--  wristband (3 buttons)              button presses
```

## 1. Stand

### Parts
- ESP32-S3 dev board (runs `firmware/stand-pan`)
- MG90S servo
- 4xAA battery pack with switch (servo power)
- USB power bank + short USB-C cable (ESP32 power)
- 1000 uF capacitor
- mini breadboard (used as a junction for + and GND) + jumper wires
- turntable bearing, 12 cm platform, phone clamp, box ~15 x 11 x 6 cm

### Wiring

Use the two long rails on the side of the mini breadboard: one is **+** (servo power), the other is **-** (ground).

| From | To |
| --- | --- |
| battery pack red | + rail |
| battery pack black | - rail |
| capacitor long leg (+) | + rail |
| capacitor striped leg (-) | - rail |
| servo red | + rail |
| servo brown | - rail |
| ESP32 GND | - rail |
| servo orange | ESP32 pin 4 |
| power bank | ESP32 USB-C port (COM / UART) |

Nothing goes to the ESP32's 5V pin. The battery pack only powers the servo, the power bank only powers the ESP32, and they share ground through the - rail.

Rules:
- Capacitor the right way round. The striped side is -. Backwards it can pop.
- Never connect battery + to anything on the ESP32.
- Switch the battery pack off when not using the stand.

### Turn on at the rink
1. Battery pack switch on, power bank on.
2. Light on the ESP32 blinks blue = waiting for the app.
3. Open the app, Start practice. Light goes green = connected.
4. No laptop needed. To check the motor without the app: press BOOT, it turns left, right, then back to the middle (light white).

### Mechanical (side view, top to bottom)
- phone clamp, fixed to the middle of the platform
- platform (12 cm disc), taped to the bearing's top plate, glued to the servo arm (with a spacer if needed)
- bearing (10 cm, centre hole >= 4.5 cm), bottom plate taped to the box lid
- box lid with a 3.5 cm centre hole
- servo under the lid, shaft up through the hole (centre it with `c` before putting the arm on)
- inside the box: breadboard, ESP32, power bank, battery pack
- holes in the box wall for: power bank button + port, ESP32 USB-C, battery pack switch

The servo only turns the platform. The bearing holds the weight.

## 2. Wristband

### Test version (on the ESP32-S3 dev board)
Upload `firmware/wrist-buttons` instead of `stand-pan`. (One board can only run one of them. Re-upload `stand-pan` afterwards.)

| Button | One leg to | Other leg to |
| --- | --- | --- |
| A | ESP32 pin 5 | GND |
| B | ESP32 pin 6 | GND |
| C | ESP32 pin 7 | GND |

On a breadboard: put each button across the middle gap. Connect one ESP32 GND to the - rail and the second leg of every button to that rail. No resistors.

| Button | Press | Hold (0.6 s) |
| --- | --- | --- |
| A | play / pause | Mark |
| B | repeat section | previous section |
| C | next section | restart song |

### Real wristband (needs a second board)
To use the stand and the wristband at the same time, the wristband needs its own board: an **ESP32-C3 SuperMini** (small, cheap). Same sketch; on the C3 the buttons go to pins **3, 4, 5**. Power: a small LiPo battery with a charger board, or a tiny power bank. Pick the board "ESP32C3 Dev Module" in Arduino IDE.

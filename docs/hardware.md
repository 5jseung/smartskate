# Hardware

One ESP32, in the stand. Nothing is wired to the phone or a laptop at the rink.

```
IR remote  --infrared-->  stand (ESP32-S3 + MG90S servo + IR receiver)
iPhone app --BLE------->  stand    pan speed, 20x a second
iPhone app <--BLE-------  stand    remote button presses
```

## 1. Stand

### Parts
- ESP32-S3 dev board (runs `firmware/stand-pan`)
- MG90S servo
- 4xAA battery pack with switch (servo power)
- USB power bank + short USB-C cable (ESP32 power)
- 1000 uF capacitor
- IR receiver + the "Car MP3" IR remote
- mini breadboard (used as a junction for + and GND) + jumper wires
- turntable bearing, 12 cm platform, phone clamp, box ~15 x 11 x 6 cm

### Wiring

Use the two long rails along one edge of the breadboard: one is **+** (servo power), the other is **-** (ground). On a half-size breadboard the rails on the top and bottom edges are NOT connected to each other, so keep everything on the same edge.

| From | To |
| --- | --- |
| battery pack red | + rail |
| battery pack black | - rail |
| capacitor long leg (+) | + rail |
| capacitor striped leg (-) | - rail |
| servo red | + rail |
| servo brown | - rail |
| ESP32 GND | - rail |
| servo orange | ESP32 pin 14 |
| power bank | ESP32 USB-C port (COM / UART) |
| IR receiver OUT (S / DAT) | ESP32 pin 10 |
| IR receiver VCC (+) | ESP32 **3V3** pin (not 5V, not the + rail) |
| IR receiver GND (-) | any ESP32 GND pin (the diagram uses the one in the corner on the other side) |

Nothing goes to the ESP32's 5V pin. The battery pack only powers the servo, the power bank only powers the ESP32, and they share ground through the - rail.

Rules:
- Capacitor the right way round. The striped side is -. Backwards it can pop.
- Never connect battery + to anything on the ESP32.
- The IR receiver gets 3V3 from the ESP32. On 5V or the battery its output would be too high for the ESP32 pin.
- Switch the battery pack off when not using the stand.

### Turn on at the rink
1. Battery pack switch on, power bank on.
2. Light on the ESP32 blinks blue = waiting for the app.
3. Open the app, Start practice. Light goes green = connected.
4. No laptop needed. To check the motor without the app: press BOOT, it turns left, right, then back to the middle (light white).

### Mechanical (side view, top to bottom)
- phone clamp, fixed to the middle of the platform. Phone upright (portrait), camera lens as close to the middle as possible. Upright is taller, so keep the clamp low and the box wide so it does not tip
- platform (12 cm disc), taped to the bearing's top plate, glued to the servo arm (with a spacer if needed)
- bearing (10 cm, centre hole >= 4.5 cm), bottom plate taped to the box lid
- box lid with a 3.5 cm centre hole
- servo under the lid, shaft up through the hole (centre it with `c` before putting the arm on)
- IR receiver on the platform next to the phone, dome facing the same way as the camera, so it always faces me. Leave some slack in its 3 wires for the turning.
- inside the box: breadboard, ESP32, power bank, battery pack
- holes in the box wall for: power bank button + port, ESP32 USB-C, battery pack switch

The servo only turns the platform. The bearing holds the weight.

## 2. IR remote

The "Car MP3" remote from the kit. Pull out the plastic tab by the battery first.

The IR receiver has 3 pins. On a small board they're labeled (S or OUT, + or VCC, - or GND). A bare receiver (just the dark dome, 3 legs): hold it with the dome facing you, legs down: left = OUT, middle = GND, right = VCC.

| Button | Does |
| --- | --- |
| >\|\| | play / pause music |
| CH | Mark this moment |
| CH- | repeat section |
| CH+ | restart song |
| \|<< / >>\| | previous / next section |
| 1 - 7 | play section 1-7 (in order of where they start in the song) |
| 8 / 9 | turn the stand left / right (tap = small step, hold = keeps turning). Works without the app |
| 0 | follow me (the person nearest the middle of the picture) |
| 100+ | the next music button waits 3 s, with "3, 2, 1" in the AirPods (press 100+ again to cancel) |
| 200+ | stop following |
| - / + (hold) | turn the stand by hand |
| EQ | stand back to the middle |

Infrared needs a straight line to the receiver and works up to roughly 5-10 m. Test the range at the rink. Since the receiver turns with the camera, it always faces me, but from far away the buttons may not reach. Auto-marking still works then, and I can use the music buttons when I'm back near the boards.

Serial Monitor shows every button (`remote: next section`). If it says `remote: unknown button 0x..`, the remote has different codes: send me the codes and I'll change the table in stand-pan.

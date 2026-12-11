# Rink checklist (no laptop)

## The night before
- [ ] Power bank charged, AA batteries good
- [ ] iPhone charged, AirPods charged
- [ ] App opens (free Apple ID = reinstall from Xcode every 7 days)
- [ ] Song added in the app, sections set
- [ ] Remote has its battery (plastic tab out)

## Start up
1. Put the stand on a flat, steady spot at the boards, FRONT mark facing the ice. No phone yet.
2. Battery pack switch ON (servo power).
3. Power bank ON / cable into the ESP32's COM port. Board light blinks blue, servo goes to the middle.
4. Quick check: press `8` / `9` on the remote, the platform turns left / right. `EQ` brings it back to the middle.
5. Phone into the clamp, upright, back camera facing the ice.
6. AirPods on and connected.
7. Open SmartSkate > Start practice. Board light turns green, picture says "Stand connected".
8. ⚙︎: Selfie camera OFF, song picked, Follow me ON. Done.
9. Hold ▶ on the screen: the stand should turn right. If not, ⚙︎ > Reverse motor.

## Practice
1. Press the big red Record button. Skate out.
2. Skate into the middle of the picture, press `0` on the remote: the stand starts following the person nearest the middle (me).
3. Music: `>||` play/pause, `|<<` `>>|` sections, `1`-`7` jump to a section, `CH-` repeat, `CH+` restart song.
4. `CH` = Mark after an element (jumps, spins, falls are also marked automatically).
5. If it follows someone else: `100+` stops following, then `0` again when I'm in the middle.
6. Back at the stand: press Stop. Review opens.

## Shut down
- Battery pack switch OFF, unplug the power bank.
- Log how it went in `logs/` (what worked, what didn't, remote range).

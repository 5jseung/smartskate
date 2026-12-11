# Rink checklist (no laptop)

## The night before
- [ ] Power bank charged, AA batteries good
- [ ] Pick a top that isn't the colour of the boards or the ice: the app finds me again by my
      colours, so a red or blue jacket beats a white one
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
10. Stand in the picture and tap yourself on the screen, once. Green box, a dot on my hips, and
    "got you" in the AirPods. This is the important step: it's what lets `0` find me from the ice.

## Practice
1. Press the big red Record button. Skate out.
2. Skate out, press `0` on the remote: it looks for my colours anywhere in the picture and says
   "got you" when it has me. If it can't see me it turns the stand slowly to look around.
3. Music: `>||` play/pause, `|<<` `>>|` sections, `1`-`7` jump to a section, `CH-` repeat, `CH+` restart song.
   `100+` first = the next of these waits 3 s with "3, 2, 1" in the AirPods (time to get into position).
4. `CH` = Mark after an element (jumps, spins, falls are also marked automatically).
5. If it grabs another skater it should notice within a couple of seconds and say "wrong person,
   looking again" by itself. If it stays on them anyway: `200+`, then `0`.
6. Everything it says out loud is also on the screen, for when I'm back at the stand.
7. Back at the stand: press Stop. Review opens.

## Shut down
- Battery pack switch OFF, unplug the power bank.
- Log how it went in `logs/` (what worked, what didn't, remote range, did it ever follow the
  wrong skater).
- If auto-marking was off (missed elements, or moments about nothing): copy Files > On My iPhone >
  SmartSkate to the Mac and run `./tools/tune.sh ~/Downloads/SmartSkate --list --sweep`. The
  thresholds can be fixed from that, without coming back here.

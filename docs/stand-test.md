# Stand test (week 4): does the stand follow me?

Do these in order. Each one only adds one new thing, so if something breaks I know which part it is.

## 1. Motor alone (10 min)
- Upload `firmware/stand-pan` (see firmware/README.md).
- Serial Monitor: type `r`, `l`, `s`, `c`.
- Pass: it turns both ways, stops on `s`, goes back to the middle on `c`, stops at the 80° limit.

## 2. App talks to the stand (10 min)
- Run the app, Start practice. Bottom of the camera view should say "Stand connected" (Serial Monitor: `connected=1`).
- Hold the ◀ ▶ buttons. The stand turns while held and stops when let go.
- If ▶ turns it left, switch on "Reverse motor".
- Close the app while holding ▶: the stand should stop within half a second (`timeout=1` in the monitor).

## 3. Tracking without the phone moving (10 min)
- Phone on a tripod or propped up, NOT on the stand. Put a paper arrow on the motor so I can see where it points.
- Tap myself in the preview. Green box = following.
- Walk to the right side of the picture: the arrow keeps turning right (it will hit the limit, because the phone isn't turning, that's expected). Walk back to the middle: it stops.
- Pass: it turns the right way and stops in the middle, the box stays on me.

## 4. Phone on the stand (the real one)
- Only with the phone on a turntable / bearing and clamped, stand low on the table.
- Turn speed 40% to start.
- Tap myself, walk slowly left and right across the room, then faster.
- Record while doing it, then look at the review: "in the middle 40% for X%". The goal is 80%.
- If it overshoots and wobbles back and forth: lower Turn speed. If it's too slow to keep up: raise it.

## 5. Crossing test
- Get someone to walk past between me and the camera.
- Pass: it stays on me, or it stops ("Lost you") instead of following them.

Log everything in `logs/` with the template, including what failed.

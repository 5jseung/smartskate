# iOS app

## What it does so far

- Pick your program music and set sections (A, B, C...) at the points you want to jump to.
- Record one continuous video. Play, pause, repeat or jump to a section while recording; every change is logged.
- Press Mark right after an element. Each mark becomes a short clip (5 s before to 1 s after).
- After practice: watch the session with the music rebuilt from the log.

- Tap yourself in the preview once, at the stand: it starts following you and remembers your
  jacket colours. Out on the ice, `0` on the remote finds you again by those colours, so you never
  have to touch a screen you can't see. Hold ◀ ▶ to aim the stand by hand.
- Tracking runs Apple Vision body pose on a crop of each frame, 30 times a second, and matches a
  person to where you were predicted to be rather than following the picture from one seed. If it
  loses you it says so in your AirPods and turns the stand slowly to look around; if it ends up on
  another skater it notices from the colours and lets go. Details in `PersonTracker.swift`.
- The review shows how much of the time you were tracked and kept in the middle 40% of the picture.
- The IR remote controls the music and Mark, through the stand (see docs/hardware.md).
- Auto-marking: after recording, jumps, spins and falls are found from the saved joints and added
  as moments (wand icon). It only guesses jump / spin / fall, never which element. A jump needs
  ankles *and* hips to rise together, so spirals and leg lifts don't count; a spin is counted from
  the shoulder line turning past the camera; a fall is hips down near the ice with the turning
  stopped. See `AutoMarker.swift`.
- Review: tap a moment to loop its clip, pick the element and clean / fell / unsure. If an earlier moment at the same point in the same song was labeled, that label is suggested. "Play highlights" plays only the moments, back to back.
- Library: every labeled attempt per element across all sessions. Pick two to compare side by side, with slow motion.

Coming next: exporting a clip with the music.

## Tuning auto-marking at home

The thresholds in `AutoMarker.Tuning` are guesses until they're checked against real skating.
`tools/tune.sh` scores them against the moments you marked by hand with the remote, on the Mac,
from the logs the app already saves. No Xcode, no simulator, no rink:

1. On the iPhone: Files > On My iPhone > SmartSkate. Copy that folder to the Mac.
2. `./tools/tune.sh ~/Downloads/SmartSkate --list --sweep`

It prints how many of your marks it found (recall), how many moments it invented (precision),
whether its jump / spin / fall guesses agreed with the labels you gave those moments, which marks
it missed, and what each threshold does to the score when you move it.

## Trying the tracking without a rink

`tools/bench.sh` runs the app's real `PersonTracker` against the Mac's camera. It turns the
camera's frames sideways first, so the tracker runs exactly the code path it runs on the phone,
orientation and all — only the stand is missing, and it prints the motor speed it would have sent.

    ./tools/bench.sh --drill --voice

That talks you through a 44 second routine: stand still, walk across, crouch, jump twice, turn on
the spot, walk out of the picture, come back. Afterwards it says what it saw in each part, and
runs auto-marking over the joints it collected. Add `--save /tmp/track.json` to keep the track.

Things worth watching in the output: whether the crouch gets called a fall (it shouldn't), whether
the jumps show up, whether turning on the spot reads as a spin, and whether walking back into the
picture gets you "found you" from the colours rather than silence.

## One-time setup on the Mac

1. Install Xcode from the Mac App Store. It's big, so give it time.
2. Install Homebrew from brew.sh if you don't have it, then run this in Terminal:
   `brew install xcodegen`
3. Get the code:
   `git clone https://github.com/5jseung/smartskate.git`

## Build and run on the iPhone

1. In Terminal:
   ```
   cd smartskate/ios-app
   xcodegen
   open SmartSkate.xcodeproj
   ```
2. In Xcode, click SmartSkate in the left sidebar, open Signing & Capabilities, and choose your Apple ID under Team. If the list is empty, use Add Account.
3. Plug in the iPhone and pick it at the top of the Xcode window. Press Run.
4. The first time only: on the iPhone, turn on Developer Mode (Settings > Privacy & Security > Developer Mode, it restarts), then trust your developer profile (Settings > General > VPN & Device Management).

With a free Apple ID the app stops opening after 7 days. Just press Run again.

Run `xcodegen` again whenever new files are added to the app.

## Week 1 test (#2)

1. Add a song (Songs > +). Put an MP3 or WAV in the Files app first, from AirDrop or iCloud Drive.
2. Add 2 or 3 sections.
3. Connect AirPods, hold the phone upright, Start practice > Record (big red button at the bottom).
4. Record for 10 minutes. Change the music at least 10 times: pause, play, sections, repeat. Press Mark a few times.
5. Stop. Check that:
   - the recording didn't stop or freeze
   - the music stayed in the AirPods the whole time
   - in the review, the music matches what you heard at each point
   - the video files show up in the Files app under On My iPhone > SmartSkate

Log the result in `logs/` using the template.

## Week 4 test: stand follows me

New files were added, so run `xcodegen` again before opening Xcode. The first time you open the record screen it asks for Bluetooth, tap Allow.

Steps are in `docs/stand-test.md`. Tracking only follows the skater you tap. If it loses you it stops the motor, looks near the last spot for 10 s, then asks you to tap again.

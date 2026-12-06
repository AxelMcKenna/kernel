# Kernel

![Warm orange stereo waveforms on a charcoal background](docs/kernel-banner.svg)

**A macOS recorder for your Rekordbox sets.**

Kernel records the stereo mix from Rekordbox and saves it locally as a **32-bit float WAV** at the capture sample rate. Keep listening through your usual output, including Bluetooth headphones.

## Record your first set

1. **Route the master.** In Rekordbox, go to **Preferences → Audio** and select the output you listen through. On the **Input/Output** tab, set **Output channels → Master Output** to its stereo pair.
2. **Start recording.** Play a track in Rekordbox, open Kernel, and click **Record** or press **⌘R**. Allow system audio recording if macOS prompts you.
3. **Check the signal.** Confirm both meters move and you can still hear the mix. Make a short test with the same output and streaming service you’ll use for the set.
4. **Save and listen back.** Click **Stop and Save** or press **⌘R** again. Use **Reveal in Finder** to open your recording and check that it contains the master mix.

Recordings live in `~/Music/DJ Set Recordings`.

> [!TIP]
> If the meters stay flat while music plays, check **System Settings → Privacy & Security → Screen & System Audio Recording**. Relaunch Kernel if macOS asks after you grant access.

## What goes into the file

| | |
| --- | --- |
| **Audio** | Stereo audio delivered by the Rekordbox Core Audio tap, at its capture sample rate. |
| **Format** | 32-bit float WAV preserves the tap’s sample values, including peaks above 0 dBFS. |
| **Disk space** | About **1.38 GB per hour** at 48 kHz. |
| **Long sets** | Kernel continues into numbered WAV parts at the file size limit, about every **3 hours 6 minutes** at 48 kHz. **Reveal in Finder** selects the parts together. |

Streaming compression or clipping already present in the mix carries through to the recording. Capture availability can vary by streaming service and output configuration. If an external mixer makes the master outside the Mac, you’ll need a separate recording feed. For setups with a cue feed, listen back to the test file to confirm it contains the mix you expect.

## Build and run

Requires **macOS 14.2 or later** and Xcode with Swift 6 support.

1. Open [Kernel.xcodeproj](Kernel.xcodeproj) in Xcode.
2. Select the **Kernel** scheme and **My Mac**, then choose **Product → Run**.
3. To keep the app, use **Product → Show Build Folder in Finder** and copy `Kernel.app` from the build products to Applications.

Run **Product → Test** in Xcode, or run this command on an Apple silicon Mac.

```sh
xcodebuild -project Kernel.xcodeproj -scheme Kernel \
  -destination 'platform=macOS,arch=arm64' test
```

Set `RECORDER_RUN_LONG_TEST=1` in the scheme’s Test environment to run the two-hour synthetic WAV test. It uses approximately 2.76 GB of temporary storage and finishes faster than real time. Use `xcodegen generate` if the project configuration or source file list changes.

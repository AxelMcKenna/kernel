# Kernel

Record the stereo master from Rekordbox on macOS while listening through your usual output, including Bluetooth headphones. The recorder uses a private Core Audio tap for Rekordbox and saves 32-bit float stereo WAV files locally. The file preserves samples from the tap at its native sample rate, including peaks above full scale.

## Build

Requires macOS 14.2 or later and Xcode.

1. Open `Kernel.xcodeproj` in Xcode.
2. Select the **Kernel** scheme and **My Mac**.
3. Run the scheme. To keep the app, use **Product → Show Build Folder in Finder** and copy **Kernel.app** from the build products to Applications.

The checked-in project can be regenerated with `xcodegen generate` if the target configuration or source file list changes.

## Record a set

1. Connect your Bluetooth headphones and start playback in Rekordbox. Route Rekordbox’s stereo master to the output you use for listening.
2. Open Kernel and click **Record**. If macOS asks, allow system audio recording. You can also check access in **System Settings → Privacy & Security → Screen & System Audio Recording**. If macOS asks you to relaunch after granting access, quit and reopen the recorder.
3. Make a short test recording with the source you’ll use for your set. Check that both meters respond, click **Stop and Save**, then play the WAV from **Reveal in Finder**. Check that the file contains the stereo master you expect, especially if Rekordbox also sends a cue feed.
4. Click **Record** to start the set and **Stop and Save** when finished. The keyboard shortcut for both actions is **⌘R**. Files are saved in **Music → DJ Set Recordings**.

The app records audio made available by macOS from the Rekordbox process. Availability can vary by streaming service and playback configuration. An external mixer that creates its master outside the Mac needs a separate recording feed.

At 48 kHz the app writes about 1.38 GB per hour. At the WAV size limit Kernel continues recording in a new file, about every 3 hours 6 minutes at 48 kHz. Split sets are saved as numbered parts. Use **Reveal in Finder** to find all saved parts and any partial files after an interruption.

## Checks

Run **Product → Test** in Xcode, or:

```sh
xcodebuild -project Kernel.xcodeproj -scheme Kernel \
  -destination 'platform=macOS,arch=arm64' test
```

The optional two-hour WAV test writes about 2.76 GB to temporary storage and removes the file afterward. Set `RECORDER_RUN_LONG_TEST=1` in the scheme’s Test environment to run it. It exercises the writer with synthetic samples and finishes faster than real time. Verify the live tap separately with your Rekordbox setup.

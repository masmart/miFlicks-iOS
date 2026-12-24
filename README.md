# miFlicks for iPhone and iPad

Identify films and episodes, edit their information, chapters and tracks, and export Apple-compatible M4V files.

## Install with a free Apple ID

You need a Mac with Xcode 16 or later and an iPhone or iPad with iOS or iPadOS 17 or later. Use an Xcode version that supports the system version on your device.

1. Clone this repository in Xcode (**Integrate › Clone…**) or with GitHub Desktop, and open `miFlicks.xcodeproj`.
2. In **Xcode › Settings › Accounts**, add your Apple ID.
3. Select the project at the top of the left sidebar, then the target **miFlicks** and **Signing & Capabilities**. For **Team**, choose your name (Personal Team).
   If Xcode says that the bundle identifier is not available, change `app.miflicks.ipad` to something of your own, such as `com.yourname.miflicks`.
4. Connect the device with a cable, unlock it and tap **Trust**.
5. On the device, turn on **Settings › Privacy & Security › Developer Mode** and restart it. The switch appears after the device was connected to Xcode.
6. Choose the device at the top of the Xcode window and press **Run** (⌘R).
7. The first time, the device refuses to open the app. Allow your Apple ID in **Settings › General › VPN & Device Management**, then open miFlicks.

With a free account the app stops opening after 7 days. Connect the device and press **Run** again. Don't delete the app first, because that also deletes the videos in its folder.
Apple allows three apps of this kind on a device at a time.

## Use

- **Add** videos or a folder with the plus button, or drag them from Files.
- On an iPhone, tap a video to see and edit its details.
- Exports go to **Files › On My iPhone (or On My iPad) › miFlicks**. Choose another folder or a connected drive in the Output tab or in Settings.
- H.264 and HEVC video is copied without loss when the preset allows it. Other video is converted with the device's own encoder.
- Keep miFlicks open while it converts. With iOS 26 or later it asks the system to continue in the background. If the system interrupts it, the video starts again when you return.

Not available on iPhone and iPad: adding to the TV app, watch folders and deleting the original.

## Development

Run the tests with **Product › Test** on an iPhone or iPad simulator. The simulator build needs a Mac with Apple silicon.

`Frameworks/FFmpeg.xcframework` holds FFmpeg 9.1 (LGPL 2.1 or later) with zimg 3.0.6 (WTFPL).
`Tools/FFmpeg/build.sh` builds it from source on a Mac with Xcode, `git` and `pkg-config`. `embed.patch` lets the app call FFmpeg as a function, because iOS apps can't start other programs.

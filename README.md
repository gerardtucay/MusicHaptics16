# MusicHaptics16

Music-synced haptics for the iPhone X on iOS 16, inspired by Apple's Music Haptics in iOS 18.

The tweak analyzes audio in real time and plays matching haptics on the Taptic Engine.

> **Status:** experimental (v0.2.0). Not yet tested on a device.

## Features
- Different haptics for beats, soft sections, and bass drops
- Designed to work across music apps
- Strength and delay settings
- Pauses in Low Power Mode or when the phone is hot

## Requirements
- iPhone X (iPhone10,3 or iPhone10,6)
- iOS 16.0–16.7.x
- Rootless jailbreak
- PreferenceLoader

## Build
Run the **build** workflow in GitHub Actions and download the `deb` artifact, or run `make package FINALPACKAGE=1` with Theos.

## Install
Open the `.deb` in Sileo, then do a userspace reboot. Settings are in **Settings > Music Haptics**.

## Limitations
This is not identical to Apple's version. Haptics are generated live from the audio, not from Apple's pre-made haptic tracks.

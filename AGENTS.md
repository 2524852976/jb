# Coconut

ProMotion / 120Hz enabler. A dylib injected into app processes that makes the
main bundle answer `YES` to `CADisableMinimumFrameDurationOnPhone`, which is the
Info.plist key iOS requires before an app may render faster than 60Hz.

## Build

Apelin runs `apelin/build.sh` (`apelin_project_build`), which:

- compiles `Sources/Tweak.m` with the prepared toolchain (`arm64e` on roothide,
  `arm64` + `arm64e` on rootless, joined with `lipo`),
- signs every Mach-O with `ldid -S`,
- installs the dylib and `Resources/Coconut.plist` (the filter) under
  `Library/MobileSubstrate/DynamicLibraries` (which roothide symlinks to
  `/usr/lib/TweakInject`),
- writes one `.deb` into `$APELIN_PACKAGE_DIR`.

Package id and version live at the top of the script.

## What it hooks

`-[NSBundle objectForInfoDictionaryKey:]`, only for the main bundle and only for
that one key, chaining to the original IMP. `MSHookMessageEx` is taken from
`libsubstrate.dylib`/ElleKit at run time with `dlsym`; when it is missing the
hook falls back to `method_setImplementation` on the saved IMP.

## Checking it on the device

Every injected process logs, under subsystem = the package id:

- `ApelinLoaded <build id>` at load (this is what `apelin_package_confirm_loaded` reads),
- `main bundle allowed over 60Hz (was set|unset)` the first time the key is asked for,
- `frame probe <exe>: N callbacks in 2s (X fps)` about 3 s after launch — a
  CADisplayLink asking for 120Hz, counted over 2 s. ~120 means the process can
  render at 120Hz; ~60 means CoreAnimation still holds it at 60.

The probe is measurement only; with it removed the tweak does nothing but answer
the key.

Filtered to `com.apple.springboard`, `com.apple.Preferences`,
`com.apple.mobilesafari` and a few third-party apps in `Resources/Coconut.plist`.

## Known blocker (2026-12-12)

Only SpringBoard receives the dylib on this device. Neither
`com.apple.Preferences` nor `com.ookla.speedtest.china` logged the marker or
anything else, while SpringBoard logs it on every respring — so the filter is
read correctly and the hook works, but ElleKit/Sandy injection into app
processes is not happening. Not fixed yet; a `.roothidepatch` link and a
`Mode = Any` filter made no difference.


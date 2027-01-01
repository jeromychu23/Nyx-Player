# Nyx Launcher

A minimal Android HOME launcher for the isolated Nyx Android emulator. It uses the supplied PNG as a full-screen `CENTER_CROP` wallpaper, pins Google Play, Chrome, and Android Settings first, and follows them with launchable non-system apps installed by the user.

The project uses only the local Android SDK and Android Studio JBR. It has no Gradle project, network dependency, account access, or Android runtime permissions.

## Build

```sh
./build.sh /absolute/path/to/wallpaper.png /absolute/path/to/Nyx-Launcher.apk
```

The first build creates a local development signing key at:

```text
~/Library/Application Support/com.nyx.launcher/debug.keystore
```

The key is outside this project and must stay local. Keep it if later builds should update an existing installation.

Optional environment overrides are `ANDROID_SDK_ROOT`, `ANDROID_BUILD_TOOLS`, `ANDROID_PLATFORM`, `JAVA_HOME`, and `NYX_LAUNCHER_SIGNING_DIR`.

## Install and select as HOME

Run these commands only after selecting the intended isolated emulator serial. Replace `<serial>` and the APK path explicitly.

```sh
adb -s <serial> install -r /absolute/path/to/Nyx-Launcher.apk
adb -s <serial> shell cmd package set-home-activity com.nyx.launcher/.HomeActivity
adb -s <serial> shell am start -a android.intent.action.MAIN -c android.intent.category.HOME
```

The activity can also be opened explicitly for testing:

```sh
adb -s <serial> shell am start -n com.nyx.launcher/.HomeActivity
```

To change the default launcher later, open Android Settings and choose **Apps > Default apps > Home app**.

## Runtime behavior

- The wallpaper fills the display and crops from its center.
- Status and navigation bars remain transparent with white system icons.
- Google Play (`com.android.vending`), Chrome (`com.android.chrome`), and Android Settings (`com.android.settings`) occupy the first grid positions when installed, with their application icons. Android Settings uses its localized system label and falls back to `android.settings.SETTINGS` if no launcher intent is present.
- Launchable user-installed apps follow in label order. System apps and Nyx Launcher itself are excluded.
- The grid refreshes whenever HOME resumes, wraps for the current display width, and scrolls vertically. Android recreates the layout when the display rotates or its density changes.
- Missing or blocked activities show a short message instead of crashing HOME.

The layout is tuned for a 2560×1440 landscape display at 360 DPI. The first tile begins at approximately 75 dp from the left and 66 dp from the top, with a 52 dp icon.

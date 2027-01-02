# PinDrop Location Spoofer (jinsb source)

Location spoofers for [jinsb](https://github.com/34306/jinsb). It is a jinsb
source with one JavaScript tweak for each app:

| Tweak | App | Bundle ID |
| --- | --- | --- |
| WhatsApp Location Spoofer | WhatsApp | `net.whatsapp.WhatsApp` |
| Snapchat Location Spoofer | Snapchat | `com.toyopagroup.picaboo` |
| Life360 Location Spoofer | Life360 | `com.life360.safetymap` |
| Find My Location Spoofer | Find My | `com.apple.findmy` |

Each tweak has its own settings in the **Tweaks** tab.

## Files

    wa-location-spoofer/
      source.json                         source name for `tools/make_source.py`
      tweaks/
        WhatsAppLocationSpoofer/          package.json + tweak.js
        SnapchatLocationSpoofer/          package.json + tweak.js
        Life360LocationSpoofer/           package.json + tweak.js
        FindMyLocationSpoofer/            package.json + tweak.js
      repo.json                           built source (served to jinsb)
      packages/…json                      built packages (script + settings)

`repo.json` and `packages/` are made from the source folder with
[jinsb's tools/make_source.py](https://github.com/34306/jinsb/blob/main/tools/make_source.py):

    python3 make_source.py wa-location-spoofer -o wa-location-spoofer

Run it again after you change a `tweak.js` or `package.json`, then push.

## Install in jinsb

1. Open jinsb and go to the **Sources** tab.
2. Add this address (the `main` branch must hold these files):

       https://raw.githubusercontent.com/Landon0401/PinDrop/main/wa-location-spoofer/repo.json

3. Open the source and install the tweaks you want.
4. Go to the **Tweaks** tab, open the tweak for your app, and choose a location.
5. Run **Inject** on the **Log** tab, then open the **Apps** tab, select the
   app, and tap **Inject**.
6. Open the app. It reads the coordinates from the settings.

Turn **Spoof location** off to use the real location again. A tweak lasts
until its app is closed. Inject the app again after a restart.

## Settings

The four tweaks use the same settings:

- **Spoof location**: on or off.
- **Location source**: where the coordinates come from.
  - *Latitude and longitude*: the two text fields below, for example
    `19.0760` and `72.8777`.
  - *Saved place*: one of the cities in the **Saved place** list.
  - *Maps link*: paste a Google Maps or Apple Maps link that contains the
    coordinates, for example
    `https://www.google.com/maps/@19.0760,72.8777,15z` or
    `https://maps.apple.com/?ll=19.0760,72.8777`. You can also type
    `latitude, longitude` here. Short links such as `maps.app.goo.gl` do not
    hold the coordinates: open the link first and copy the full address.
- **Accuracy (metres)**: the accuracy that the fake location reports.
- **Altitude (metres)**: the altitude that the fake location reports.
- **Random offset (metres)**: moves the point by up to this many metres. The
  offset is picked once, so the point stays steady.

Each app also sees a speed of 0 m/s and an invalid course (the phone is still).

## Limits

- jinsb runs a hook only when the app calls the method on its main thread.
  Calls on other threads get the real location. CoreLocation usually delivers
  updates on the queue the app used to start them (normally the main queue),
  so the spoof often works. It is not guaranteed for every app version.
- **Snapchat** can check for a jailbreak or a changed location. Snap Map or a
  Snap may still show the real place.
- **Life360** asks for location updates in the background. Some updates can use
  the real location, and Life360 may show a fake-GPS warning.
- **Find My** is a system app. It is not in the normal app list, so it appears
  in the **Apps** tab only because this source has a tweak for it (under
  **With tweaks**, with the bundle ID as its name). Find My shares your
  location through iOS services outside the app. The tweak changes what the
  Find My app reads; it may not change the location that other people see.
- jinsb sources are JavaScript tweaks. They do not load `.dylib` files, and the
  JavaScript API can not pass blocks or targets to the app. jinsb also has no
  map setting type, so a tweak can not show a map view in the jinsb app.
  Use a saved place or a Maps link instead.
- `tweak.js` hooks `coordinate`, `horizontalAccuracy`, `verticalAccuracy`,
  `altitude`, `speed` and `course` on `CLLocation`. `timestamp` is not changed:
  fresh locations from CoreLocation already have the current time.

// WhatsApp Location Spoofer - a jinsb tweak for an app ("app" in package.json).
//
// It hooks the CLLocation getters so that WhatsApp reads the location set in
// the tweak settings (jinsb > Tweaks tab). In jinsb, a hook runs only when the
// app calls the method on its main thread; calls on other threads get the real
// location.

// Saved places: the choice labels in package.json must match these names.
var PLACES = {
  "Mumbai, India": [19.0760, 72.8777],
  "Delhi, India": [28.6139, 77.2090],
  "Bengaluru, India": [12.9716, 77.5946],
  "London, UK": [51.5074, -0.1278],
  "New York, USA": [40.7128, -74.0060],
  "Los Angeles, USA": [34.0522, -118.2437],
  "Dubai, UAE": [25.2048, 55.2708],
  "Paris, France": [48.8566, 2.3522],
  "Berlin, Germany": [52.5200, 13.4050],
  "Tokyo, Japan": [35.6762, 139.6503],
  "Singapore": [1.3521, 103.8198],
  "Sydney, Australia": [-33.8688, 151.2093],
  "Sao Paulo, Brazil": [-23.5505, -46.6333],
  "Moscow, Russia": [55.7558, 37.6173],
  "Toronto, Canada": [43.6532, -79.3832]
};

function valid(lat, lon) {
  return isFinite(lat) && isFinite(lon) && lat >= -90 && lat <= 90 && lon >= -180 && lon <= 180;
}

function parseCoordinates(a, b) {
  var lat = parseFloat(String(a == null ? "" : a).trim());
  var lon = parseFloat(String(b == null ? "" : b).trim());
  return valid(lat, lon) ? [lat, lon] : null;
}

// Read coordinates from a Google Maps link, an Apple Maps link, a geo: link,
// or plain "lat, lon" text. Returns [lat, lon] or null.
function parseMapsLink(input) {
  var s = String(input == null ? "" : input).trim();
  if (!s) return null;
  try { s = decodeURIComponent(s.replace(/\+/g, " ")); } catch (e) {}
  var patterns = [
    /!3d(-?\d+(?:\.\d+)?)!4d(-?\d+(?:\.\d+)?)/,                                        // google place pin (exact point)
    /@\s*(-?\d+(?:\.\d+)?)\s*,\s*(-?\d+(?:\.\d+)?)/,                                  // google.com/maps/@lat,lon,15z
    /[?&](?:ll|q|query|center|sll|daddr|destination|coordinate)=(-?\d+(?:\.\d+)?)\s*,\s*(-?\d+(?:\.\d+)?)/, // apple ?ll=, google ?q=, ?query=
    /\/maps\/(?:place|search)\/(-?\d+(?:\.\d+)?)\s*,\s*(-?\d+(?:\.\d+)?)/,            // google /maps/place/lat,lon
    /geo:\s*(-?\d+(?:\.\d+)?)\s*,\s*(-?\d+(?:\.\d+)?)/,                               // geo:lat,lon
    /^\s*(-?\d+(?:\.\d+)?)\s*[,\s]\s*(-?\d+(?:\.\d+)?)\s*$/                           // plain "lat, lon"
  ];
  for (var i = 0; i < patterns.length; i++) {
    var m = patterns[i].exec(s);
    if (m) {
      var c = parseCoordinates(m[1], m[2]);
      if (c) return c;
    }
  }
  return null;
}

var seenWarnings = {};
function warnOnce(msg) {
  if (seenWarnings[msg]) return;
  seenWarnings[msg] = true;
  log(msg);
}

function baseCoordinate() {
  var mode = String(pref("mode") || "Latitude and longitude");
  if (mode === "Saved place") {
    var name = String(pref("place") || "");
    var p = PLACES[name];
    if (p) return [p[0], p[1]];
    warnOnce("saved place is not known; using the real location");
    return null;
  }
  if (mode === "Maps link") {
    var raw = String(pref("mapsLink") || "");
    if (!raw.trim()) { warnOnce("maps link is empty; using the real location"); return null; }
    var c = parseMapsLink(raw);
    if (c) return c;
    warnOnce("no coordinates found in the maps link. Paste a link that has @latitude,longitude or ?ll= in it, or type 'latitude, longitude'. Short links do not contain coordinates; open the link first and copy the full address");
    return null;
  }
  var d = parseCoordinates(pref("latitude"), pref("longitude"));
  if (d) return d;
  warnOnce("latitude or longitude is not valid; using the real location");
  return null;
}

// A random offset in metres, chosen once for the session (or when the size changes),
// so the fake position stays steady and does not look like an exact known point.
var jitterRadius = -1, jitterDLat = 0, jitterDLon = 0;
function jitter(base, radius) {
  if (!(radius > 0)) return base;
  if (radius !== jitterRadius) {
    jitterRadius = radius;
    var dist = Math.sqrt(Math.random()) * radius;
    var angle = Math.random() * Math.PI * 2;
    jitterDLat = (dist * Math.cos(angle)) / 111320;
    var cos = Math.cos(base[0] * Math.PI / 180);
    jitterDLon = (dist * Math.sin(angle)) / (111320 * Math.max(0.01, Math.abs(cos)));
  }
  var lat = base[0] + jitterDLat, lon = base[1] + jitterDLon;
  if (lat > 90) lat = 90; if (lat < -90) lat = -90;
  if (lon > 180) lon -= 360; if (lon < -180) lon += 360;
  return [lat, lon];
}

function spoofedCoordinate() {
  if (!pref("enabled")) return null;
  var base = baseCoordinate();
  if (!base) return null;
  return jitter(base, Number(pref("jitter")) || 0);
}

function accuracy() {
  var a = Number(pref("accuracy"));
  if (!isFinite(a) || a <= 0) a = 5;
  return a;
}

function altitude() {
  var a = Number(pref("altitude"));
  return isFinite(a) ? a : 10;
}

// The coordinate of every CLLocation WhatsApp reads:
// [latitude, longitude], or the real value when spoofing is off or invalid.
hook("CLLocation", "coordinate", (self, orig) => {
  const c = spoofedCoordinate();
  return c ? c : orig();
});

// A clean, valid reading so that static and live location updates are accepted.
hook("CLLocation", "horizontalAccuracy", (self, orig) => spoofedCoordinate() ? accuracy() : orig());
hook("CLLocation", "verticalAccuracy", (self, orig) => spoofedCoordinate() ? accuracy() : orig());
hook("CLLocation", "altitude", (self, orig) => spoofedCoordinate() ? altitude() : orig());
hook("CLLocation", "speed", (self, orig) => spoofedCoordinate() ? 0.0 : orig());
hook("CLLocation", "course", (self, orig) => spoofedCoordinate() ? -1.0 : orig());

log("PinDrop Location Spoofer loaded");

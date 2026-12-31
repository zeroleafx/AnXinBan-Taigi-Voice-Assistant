// Local observations, not a test of internet or LINE server reachability.
enum NetworkLink { none, wifi, cellular, other, unknown }

typedef NetworkSnapshot = ({
  NetworkLink link,
  bool? airplaneMode,
  bool? wifiEnabled,
});

const unknownNetwork = (
  link: NetworkLink.unknown,
  airplaneMode: null as bool?,
  wifiEnabled: null as bool?,
);

enum NetworkAdvice {
  connected,
  airplane,
  askAirplane,
  wifiOff,
  noLink,
  unknown,
}

/// An active Wi-Fi path may coexist with airplane mode. Never assume that
/// airplane mode is the problem if a path is available.
NetworkAdvice networkAdvice(
  NetworkSnapshot snapshot, {
  bool? reportedAirplane,
}) {
  if (snapshot.link == NetworkLink.wifi ||
      snapshot.link == NetworkLink.cellular ||
      snapshot.link == NetworkLink.other) {
    return NetworkAdvice.connected;
  }
  final airplane = snapshot.airplaneMode ?? reportedAirplane;
  if (airplane == true) return NetworkAdvice.airplane;
  if (snapshot.link == NetworkLink.unknown) return NetworkAdvice.unknown;
  if (airplane == null) return NetworkAdvice.askAirplane;
  if (snapshot.wifiEnabled == false) return NetworkAdvice.wifiOff;
  return NetworkAdvice.noLink;
}

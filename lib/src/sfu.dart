// Top-level SFU engine. Mirrors `pkg/sfu/sfu.go` in shape: holds the
// shared configuration, the session registry, and acts as a
// `SessionProvider` to peers.

import 'dart:async';
import 'dart:io';

import 'package:pure_dart_webrtc/webrtc/webrtc.dart';

import 'media_port.dart';
import 'peer.dart';
import 'session.dart';

/// Configuration for the WebRTC transports the SFU creates.
///
class WebRTCTransportConfig {
  /// Address the media socket binds on.
  final InternetAddress bindAddress;

  /// UDP ports the media socket may take, inclusive. Every transport of
  /// this [Sfu] shares one socket; it takes the first free port in the
  /// range from a random start. [rtpPortMin] 0 takes any free port.
  final int rtpPortMin;
  final int rtpPortMax;

  /// Optional override for the host candidate address (for NAT / wildcard
  /// binds). Falls back to the host's first non-loopback IPv4.
  final InternetAddress? announceAddress;

  /// Codecs every transceiver defaults to. Matches the codec set the
  /// publisher tracks use.
  final List<SdpCodec> defaultVideoCodecs;
  final List<SdpCodec> defaultAudioCodecs;

  /// Optional STUN/TURN URLs propagated to every Publisher / Subscriber
  /// `RTCPeerConnection` as `RTCConfiguration.iceServers`. Only `stun:`
  /// URLs are honoured today (TURN allocation is not wired up yet); a
  /// successful Binding Response from each STUN server yields one
  /// `srflx` candidate per PC, trickled to the client through the
  /// existing signaling path.
  final List<String> iceServerUrls;

  const WebRTCTransportConfig({
    required this.bindAddress,
    this.rtpPortMin = 0,
    this.rtpPortMax = 0,
    this.announceAddress,
    this.defaultVideoCodecs = const [],
    this.defaultAudioCodecs = const [],
    this.iceServerUrls = const [],
  });
}

/// Top-level SFU engine. One per Dart isolate.
///
/// Equivalent to ion-sfu's `SFU` struct. Holds a session registry; new
/// peers fetch (or auto-create) their session via [getSession].
class Sfu implements SessionProvider {
  final WebRTCTransportConfig config;

  /// sessionId → Session.
  final Map<String, Session> _sessions = {};

  Future<RtcUdpMux>? _mux;
  RtcUdpMux? _boundMux;

  Sfu(this.config);

  /// The socket every transport of this SFU shares, bound on first use.
  Future<RtcUdpMux> mux() {
    final m = _mux ??=
        bindMediaMux(config.bindAddress, config.rtpPortMin, config.rtpPortMax)
            .then((m) => _boundMux = m);
    // A failed bind is retried by the next caller.
    m.then((_) {}, onError: (Object _) {
      if (identical(_mux, m)) _mux = null;
    });
    return m;
  }

  /// The media port, once bound.
  int? get mediaPort => _boundMux?.port;

  @override
  Session getSession(String sid) =>
      _sessions.putIfAbsent(sid, () => Session(sid, this));

  /// Snapshot of the live sessions (for stats / introspection).
  Iterable<Session> get sessions => _sessions.values;

  /// Forget a session that has gone idle. Called by [Session] when its
  /// peer count drops to zero.
  void removeSession(String sid) {
    _sessions.remove(sid);
  }

  /// Tear every session down.
  Future<void> close() async {
    final all = _sessions.values.toList();
    _sessions.clear();
    await Future.wait(all.map((s) => s.close()));
    final m = _mux;
    _mux = null;
    if (m != null) {
      try {
        await (await m).close();
      } catch (_) {}
    }
  }
}

/// Hook exposed by the SFU so peers can resolve their session.
///
/// Mirrors `sfu.SessionProvider`. Tests / wrappers can substitute their
/// own implementation.
abstract class SessionProvider {
  Session getSession(String sid);
}

/// Allocate a [Peer] bound to [sid] inside [provider]'s session
/// registry. Equivalent to `sfu.NewPeer(provider).Join(sid, uid)`.
Future<Peer> joinPeer(
  SessionProvider provider, {
  required String sid,
  required String uid,
  PeerJoinConfig joinConfig = const PeerJoinConfig(),
}) async {
  final peer = Peer(provider);
  await peer.join(sid: sid, uid: uid, joinConfig: joinConfig);
  return peer;
}

// The UDP port a shard's media runs on.
//
// Every PeerConnection in a shard shares one socket (RtcUdpMux, routed by
// ICE ufrag), so a node needs a port per shard rather than per transport.
// Shards are isolates and can't share a socket, hence one each.

import 'dart:io';
import 'dart:math';

import 'package:pure_dart_webrtc/webrtc/webrtc.dart';

/// Bind a media mux on [address] at a port in [min]..[max].
///
/// The scan starts at a random port so concurrent shards don't fight over
/// the same one, and skips any port that won't bind - taken, or reserved
/// by the OS (Windows excludes whole ranges, errno 10013). Binds are
/// exclusive so a taken port is seen as taken. [min] 0 takes any free port.
Future<RtcUdpMux> bindMediaMux(InternetAddress address, int min, int max,
    {Random? random}) async {
  if (min == 0) return RtcUdpMux.bind(address, 0, reuseAddress: false);
  if (min < 1 || max > 65535 || max < min) {
    throw ArgumentError('bad RTP port range $min-$max');
  }
  final span = max - min + 1;
  final start = (random ?? Random()).nextInt(span);
  SocketException? last;
  for (var i = 0; i < span; i++) {
    final port = min + (start + i) % span;
    try {
      return await RtcUdpMux.bind(address, port, reuseAddress: false);
    } on SocketException catch (e) {
      last = e;
    }
  }
  throw SocketException('no UDP port free in $min-$max on ${address.address}'
      '${last == null ? '' : ' (last: ${last.osError?.message ?? last.message})'}');
}

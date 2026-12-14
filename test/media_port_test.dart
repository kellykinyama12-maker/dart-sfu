// One media port per SFU, from a configured range.

import 'dart:io';

import 'package:dart_sfu/src/media_port.dart';
import 'package:dart_sfu/src/peer.dart';
import 'package:dart_sfu/src/sfu.dart';
import 'package:pure_dart_webrtc/webrtc/webrtc.dart';
import 'package:test/test.dart';

final _lo = InternetAddress.loopbackIPv4;

/// Two adjacent ports that are free now.
Future<int> _freePair() async {
  for (var i = 0; i < 50; i++) {
    final a = await RawDatagramSocket.bind(_lo, 0, reuseAddress: false);
    final p = a.port;
    try {
      final b = await RawDatagramSocket.bind(_lo, p + 1, reuseAddress: false);
      a.close();
      b.close();
      return p;
    } on SocketException {
      a.close();
    }
  }
  throw StateError('no free port pair');
}

void main() {
  test('min 0 takes any free port', () async {
    final m = await bindMediaMux(_lo, 0, 0);
    addTearDown(m.close);
    expect(m.port, greaterThan(0));
  });

  test('a range is used up one port per mux, then refused', () async {
    final p = await _freePair();
    final a = await bindMediaMux(_lo, p, p + 1);
    addTearDown(a.close);
    final b = await bindMediaMux(_lo, p, p + 1);
    addTearDown(b.close);
    expect({a.port, b.port}, {p, p + 1});
    await expectLater(
        bindMediaMux(_lo, p, p + 1), throwsA(isA<SocketException>()));
  });

  test('a port taken by another socket is skipped', () async {
    final p = await _freePair();
    final taken = await RawDatagramSocket.bind(_lo, p, reuseAddress: false);
    addTearDown(taken.close);
    for (var i = 0; i < 5; i++) {
      final m = await bindMediaMux(_lo, p, p + 1);
      expect(m.port, p + 1);
      await m.close();
    }
  });

  test('a bad range is an argument error', () {
    expect(() => bindMediaMux(_lo, 2000, 1999), throwsArgumentError);
    expect(() => bindMediaMux(_lo, 1, 70000), throwsArgumentError);
  });

  test('publisher and subscriber share the SFU\'s port; close frees it',
      () async {
    final p = await _freePair();
    final sfu = Sfu(WebRTCTransportConfig(
      bindAddress: _lo,
      rtpPortMin: p,
      rtpPortMax: p,
      defaultAudioCodecs: [OpusCodec()],
    ));
    final peer = Peer(sfu);
    await peer.join(sid: 's', uid: 'u');
    expect(peer.publisher!.transport.port, p);
    expect(peer.subscriber!.transport.port, p);
    expect(sfu.mediaPort, p);
    await peer.close();
    await sfu.close();
    final again = await RawDatagramSocket.bind(_lo, p, reuseAddress: false);
    again.close();
  });

  test('a failed bind is retried on next use', () async {
    final p = await _freePair();
    final taken = await RawDatagramSocket.bind(_lo, p, reuseAddress: false);
    final sfu = Sfu(
        WebRTCTransportConfig(bindAddress: _lo, rtpPortMin: p, rtpPortMax: p));
    addTearDown(sfu.close);
    await expectLater(sfu.mux(), throwsA(isA<SocketException>()));
    taken.close();
    expect((await sfu.mux()).port, p);
  });
}

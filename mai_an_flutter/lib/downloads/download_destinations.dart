import 'package:mai_an_core/catalogue.dart';
import 'package:mai_an_core/search_result.dart';

import '../sync/rpc.dart';
import 'quality_selector.dart';

const downloadSources = {'qobuz', 'deezer', 'soulseek'};

class DownloadDestination {
  const DownloadDestination({
    required this.uid,
    required this.name,
    required this.kind,
    required this.sources,
    required this.reachable,
    this.vpn,
  });

  final String uid;
  final String name;
  final String kind;
  final Set<String> sources;
  final bool reachable;
  final bool? vpn;

  static String sourceCapability(String source) =>
      '${DeviceCan.download}:$source';

  Map<String, Object?> toJson() => {
    'uid': uid,
    'name': name,
    'kind': kind,
    'can': sources.toList(),
    'reachable': reachable,
    'vpn': vpn,
  };
}

typedef SubmitAddressedDownload =
    Future<String> Function({
      required String target,
      required String source,
      required List<SearchResult> items,
      required String tier,
    });

class DownloadDestinations {
  const DownloadDestinations({
    required this.targets,
    required this.defaults,
    required this.enqueue,
  });

  final Future<List<DownloadDestination>> Function() targets;
  final Future<Map<String, String>> Function() defaults;
  final SubmitAddressedDownload enqueue;

  Future<Map<String, Object?>> describe(String defaultTier) async => {
    'targets': [for (final target in await targets()) target.toJson()],
    'defaults': await defaults(),
    'tiers': [
      for (final tier in kQualityTiers)
        {'key': tier.tier, 'label': tier.title, 'subtitle': tier.subtitle},
    ],
    'defaultTier': normalizedDefaultTier(defaultTier),
  };

  Future<String> submit({
    required String uid,
    required String source,
    required List<SearchResult> items,
    required String tier,
  }) async {
    final target = (await targets()).where((it) => it.uid == uid).firstOrNull;
    if (uid.isEmpty || target == null || !target.sources.contains(source)) {
      throw const RpcException(
        RpcException.denied,
        'This device cannot download from that source.',
      );
    }
    if (!target.reachable || target.vpn == false) {
      final reason = target.reachable ? 'its VPN is off' : 'it is offline';
      throw RpcException(
        RpcException.unavailable,
        "${target.name} can't download now: $reason.",
        details: {'action': 'downloadOnThisPhone', 'on': uid},
      );
    }
    try {
      return await enqueue(
        target: uid,
        source: source,
        items: items,
        tier: tier,
      );
    } on ArgumentError {
      throw const RpcException(RpcException.badArgs, 'Invalid download items.');
    }
  }
}

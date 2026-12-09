import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hongguo_studio/data/hongguo_client.dart';
import 'package:hongguo_studio/data/tv_resolver.dart';

void main() {
  test(
    'live catalog and player model for the reference series',
    () async {
      final folder = await Directory.systemTemp.createTemp('tv-resolver-');
      final resolver = TvResolver(
        directory: () async => folder,
        workerDirectory: 'assets/protocol/v5',
      );
      try {
        final drama = await resolver.fetchDrama('7671966197985856536');
        expect(drama.episodes.length, greaterThan(1));
        expect(drama.title, isNotEmpty);
        final model = await resolver.fetchModel(drama.episodes.first.id);
        final variants = parseVariants(model);
        expect(
          variants.any((item) => item.quality == 1080 && item.key?.length == 32),
          isTrue,
        );
        expect(variants.every((item) => item.url.startsWith('https://')), isTrue);
      } finally {
        resolver.close();
        await folder.delete(recursive: true);
      }
    },
    skip: Platform.environment['HONGGUO_TV_LIVE'] != '1',
    timeout: const Timeout(Duration(seconds: 60)),
  );
}

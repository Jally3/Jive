import 'package:flutter_test/flutter_test.dart';
import 'package:jive/domain/video.dart';
import 'package:jive/features/player/source_switch_episode.dart';

Episode ep(String name, {String id = 'same-id'}) =>
    Episode(id: id, name: name, url: 'https://a/$name.mp4', identity: name);
void main() {
  test('matches a uniquely numbered episode across zero padding', () {
    final target = ep('第3集', id: 'different');
    expect(
      matchSourceSwitchEpisode(ep('第03集'), [ep('第1集'), target]),
      same(target),
    );
  });
  test('does not use cross-source ids or list positions', () {
    expect(matchSourceSwitchEpisode(ep('第03集'), [ep('第1集')]), isNull);
  });
  test('duplicate episode numbers and conflicts do not auto select', () {
    expect(
      matchSourceSwitchEpisode(ep('第03集'), [ep('第3集'), ep('第03集')]),
      isNull,
    );
    expect(
      matchSourceSwitchEpisode(ep('第03集'), [ep('第3集上'), ep('第3集下')]),
      isNull,
    );
  });
  test('special episode names require exact normalized names', () {
    final target = ep(' 番外 ');
    expect(matchSourceSwitchEpisode(ep('番外'), [target]), same(target));
    expect(matchSourceSwitchEpisode(ep('预告03'), [ep('第3集')]), isNull);
    expect(
      matchSourceSwitchEpisode(ep('20261030期'), [ep('第20261030集')]),
      isNull,
    );
  });
  test(
    'unrecognized episode labels remain uncertain rather than confirmed missing',
    () {
      for (final names in [
        ['第3集上', '第3集下'],
        ['第三集'],
        ['第03集高清'],
      ]) {
        final result = matchSourceSwitchEpisodeResult(
          ep('第03集'),
          names.map(ep).toList(),
        );
        expect(result.outcome, SourceEpisodeMatchOutcome.ambiguous);
        expect(result.episode, isNull);
      }
      expect(
        matchSourceSwitchEpisodeResult(ep('第03集'), [
          ep('第1集'),
          ep('第2集'),
        ]).outcome,
        SourceEpisodeMatchOutcome.missing,
      );
      expect(
        matchSourceSwitchEpisodeResult(ep('第03集'), [
          ep('第3集'),
          ep('第3集下'),
        ]).outcome,
        SourceEpisodeMatchOutcome.ambiguous,
      );
    },
  );

  test('resume rewinds five seconds and never becomes negative', () {
    expect(
      sourceSwitchResume(const Duration(seconds: 90)),
      const Duration(seconds: 85),
    );
    expect(sourceSwitchResume(const Duration(seconds: 3)), Duration.zero);
  });
}

export '../../domain/playback_selection.dart'
    show
        SourceEpisodeMatch,
        SourceEpisodeMatchOutcome,
        matchSourceSwitchEpisode,
        matchSourceSwitchEpisodeResult;

Duration sourceSwitchResume(Duration originalPosition) =>
    originalPosition > const Duration(seconds: 5)
    ? originalPosition - const Duration(seconds: 5)
    : Duration.zero;

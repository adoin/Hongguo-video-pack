/// Optional experimental source; only wired when a caller passes it in.
/// Production playback uses the built-in v5 resolver instead of this unfinished session.
abstract class RuntimePlaybackProvider {
  Future<Map<String, dynamic>> fetchModel(String episodeId);
}

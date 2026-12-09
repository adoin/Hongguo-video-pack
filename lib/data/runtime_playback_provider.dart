/// Optional experimental source; only wired after explicit opt-in.
abstract class RuntimePlaybackProvider {
  Future<Map<String, dynamic>> fetchModel(String episodeId);
}

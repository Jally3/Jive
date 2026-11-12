import '../../domain/search_identity.dart';
import '../../domain/video.dart';

export '../../domain/search_identity.dart' show safeSearchTitle, searchIdentity;

/// Session-only presentation identity. Never use this key for business storage.
class SearchGroup {
  SearchGroup({
    required this.groupId,
    required this.identityEvidence,
    required Video first,
    required this.firstSeenOrder,
  }) : _displayMemberId = first.globalId,
       _members = {first.globalId: first};
  final String groupId;
  final String identityEvidence;
  String _displayMemberId;
  String get displayMemberId => _displayMemberId;
  final int firstSeenOrder;
  final Map<String, Video> _members;
  List<Video> get members => List.unmodifiable(_members.values);
  Video get displayMember => _members[displayMemberId]!;
  int get sourceCount => _members.values.map((v) => v.sourceId).toSet().length;
}

class SearchGroupIndex {
  final Map<String, SearchGroup> _groups = {};
  final Map<String, String> _membership = {};
  int _nextOrder = 0;
  List<SearchGroup> get groups => List.unmodifiable(_groups.values);
  void clear() {
    _groups.clear();
    _membership.clear();
    _nextOrder = 0;
  }

  /// Refresh invalidates only this source's loaded pages. Surviving groups keep
  /// their session identity/order; their display changes only if it was removed.
  void removeSource(String sourceId) {
    final emptyGroups = <String>[];
    for (final group in _groups.values) {
      final removed = group.members.where(
        (video) => video.sourceId == sourceId,
      );
      for (final video in removed) {
        group._members.remove(video.globalId);
        _membership.remove(video.globalId);
      }
      if (group._members.isEmpty) {
        emptyGroups.add(group.groupId);
      } else if (!group._members.containsKey(group.displayMemberId)) {
        group._displayMemberId = group._members.keys.first;
      }
    }
    for (final key in emptyGroups) {
      _groups.remove(key);
    }
  }

  void add(Iterable<Video> videos) {
    for (final video in videos) {
      final evidence = searchIdentity(video);
      final key =
          _membership[video.globalId] ??
          (evidence == null
              ? 'single:${video.globalId}'
              : 'identity:$evidence');
      _membership[video.globalId] = key;
      final group = _groups.putIfAbsent(
        key,
        () => SearchGroup(
          groupId: key,
          identityEvidence: evidence ?? 'insufficient metadata',
          first: video,
          firstSeenOrder: _nextOrder++,
        ),
      );
      group._members[video.globalId] = video;
    }
  }
}

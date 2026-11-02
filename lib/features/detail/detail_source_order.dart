/// Keep the current source first and move detected non-resource entries last.
/// The tail follows result order; normal entries keep personal ordering.
List<String> orderDetailSourceIds(
  List<String> sourceIds, {
  required String activeId,
  required List<String> unavailableIds,
}) {
  final sources = sourceIds.toSet();
  final unavailable = unavailableIds.toSet();
  return [
    if (sources.contains(activeId)) activeId,
    for (final id in sources)
      if (id != activeId && !unavailable.contains(id)) id,
    for (final id in unavailable)
      if (id != activeId && sources.contains(id)) id,
  ];
}

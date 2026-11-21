class QQFace {
  const QQFace(this.id, this.name, this.emoji);
  final String id;
  final String name;
  final String emoji;
}

class FaceCatalog {
  static const List<QQFace> items = [
    QQFace('14', '微笑', '🙂'),
    QQFace('1', '撇嘴', '😒'),
    QQFace('6', '害羞', '😳'),
    QQFace('12', '调皮', '😜'),
    QQFace('13', '呲牙', '😁'),
    QQFace('15', '难过', '😔'),
    QQFace('20', '偷笑', '🤭'),
    QQFace('21', '可爱', '🥰'),
    QQFace('26', '惊恐', '😱'),
    QQFace('32', '疑问', '❓'),
    QQFace('39', '再见', '👋'),
    QQFace('63', '玫瑰', '🌹'),
    QQFace('66', '爱心', '❤️'),
    QQFace('76', '赞', '👍'),
    QQFace('99', '鼓掌', '👏'),
    QQFace('179', 'doge', '🐶'),
    QQFace('285', '摸鱼', '🐟'),
    QQFace('319', '比心', '🫰'),
  ];

  static final Map<String, QQFace> _byId = {for (final f in items) f.id: f};

  static QQFace? byId(String id) => _byId[id.trim()];

  static String formatBadge(String id, String fallbackName) {
    final hit = byId(id);
    if (hit != null) return '${hit.emoji} ${hit.name}';
    return fallbackName.isNotEmpty ? '[$fallbackName]' : '[表情$id]';
  }
}

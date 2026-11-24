class QQFace {
  const QQFace(this.id, this.name, this.emoji);
  final String id;
  final String name;
  final String emoji;
}

class FaceCatalog {
  /// Expanded QQ-style classic face catalog (48 high-frequency expressions).
  static const List<QQFace> items = [
    QQFace('14', '微笑', '🙂'),
    QQFace('1', '撇嘴', '😒'),
    QQFace('2', '色', '😍'),
    QQFace('4', '得意', '😎'),
    QQFace('5', '流泪', '😢'),
    QQFace('6', '害羞', '😳'),
    QQFace('7', '闭嘴', '🤐'),
    QQFace('8', '睡', '😴'),
    QQFace('9', '大哭', '😭'),
    QQFace('10', '尴尬', '😅'),
    QQFace('11', '发怒', '😠'),
    QQFace('12', '调皮', '😜'),
    QQFace('13', '呲牙', '😁'),
    QQFace('15', '难过', '😔'),
    QQFace('18', '抓狂', '😫'),
    QQFace('19', '吐', '🤮'),
    QQFace('20', '偷笑', '🤭'),
    QQFace('21', '可爱', '🥰'),
    QQFace('22', '白眼', '🙄'),
    QQFace('23', '傲慢', '😤'),
    QQFace('25', '困', '😪'),
    QQFace('26', '惊恐', '😱'),
    QQFace('27', '流汗', '😓'),
    QQFace('28', '憨笑', '😄'),
    QQFace('29', '悠闲', '😌'),
    QQFace('30', '奋斗', '💪'),
    QQFace('32', '疑问', '❓'),
    QQFace('33', '嘘', '🤫'),
    QQFace('34', '晕', '😵'),
    QQFace('36', '衰', '😵‍💫'),
    QQFace('38', '敲打', '🔨'),
    QQFace('39', '再见', '👋'),
    QQFace('49', '拥抱', '🤗'),
    QQFace('53', '蛋糕', '🎂'),
    QQFace('63', '玫瑰', '🌹'),
    QQFace('66', '爱心', '❤️'),
    QQFace('76', '赞', '👍'),
    QQFace('78', '握手', '🤝'),
    QQFace('99', '鼓掌', '👏'),
    QQFace('106', '委屈', '🥺'),
    QQFace('107', '快哭了', '🥹'),
    QQFace('109', '亲亲', '😘'),
    QQFace('111', '可怜', '😿'),
    QQFace('178', '斜眼笑', '😏'),
    QQFace('179', 'doge', '🐶'),
    QQFace('277', '汪汪', '🐕'),
    QQFace('285', '摸鱼', '🐟'),
    QQFace('319', '比心', '🫰'),
    QQFace('324', '吃瓜', '🍉'),
  ];

  /// Quick QQ-style message reaction emojis.
  static const List<String> quickReactions = ['👍', '❤️', '😂', '😮', '🥺', '🔥'];

  static final Map<String, QQFace> _byId = {for (final f in items) f.id: f};

  static final List<String> _recentIds = [];

  static List<QQFace> get recentFaces =>
      _recentIds.map((id) => _byId[id]).whereType<QQFace>().toList();

  static void recordRecent(String id) {
    if (!_byId.containsKey(id)) return;
    _recentIds.remove(id);
    _recentIds.insert(0, id);
    if (_recentIds.length > 8) {
      _recentIds.removeRange(8, _recentIds.length);
    }
  }

  static QQFace? byId(String id) => _byId[id.trim()];

  static String formatBadge(String id, String fallbackName) {
    final hit = byId(id);
    if (hit != null) return '${hit.emoji} ${hit.name}';
    return fallbackName.isNotEmpty ? '[$fallbackName]' : '[表情$id]';
  }
}

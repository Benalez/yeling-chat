class QQFace {
  const QQFace(this.id, this.name, this.emoji, [this.category = '表情']);
  final String id;
  final String name;
  final String emoji;
  final String category;
}

class FaceCatalog {
  static const List<String> categories = ['全部', '表情', '互动', '趣味'];

  /// Expanded QQ-style classic face catalog (48 high-frequency expressions).
  static const List<QQFace> items = [
    QQFace('14', '微笑', '🙂', '表情'),
    QQFace('1', '撇嘴', '😒', '表情'),
    QQFace('2', '色', '😍', '表情'),
    QQFace('4', '得意', '😎', '表情'),
    QQFace('5', '流泪', '😢', '表情'),
    QQFace('6', '害羞', '😳', '表情'),
    QQFace('7', '闭嘴', '🤐', '表情'),
    QQFace('8', '睡', '😴', '表情'),
    QQFace('9', '大哭', '😭', '表情'),
    QQFace('10', '尴尬', '😅', '表情'),
    QQFace('11', '发怒', '😠', '表情'),
    QQFace('12', '调皮', '😜', '表情'),
    QQFace('13', '呲牙', '😁', '表情'),
    QQFace('15', '难过', '😔', '表情'),
    QQFace('18', '抓狂', '😫', '表情'),
    QQFace('19', '吐', '🤮', '表情'),
    QQFace('20', '偷笑', '🤭', '表情'),
    QQFace('21', '可爱', '🥰', '表情'),
    QQFace('22', '白眼', '🙄', '表情'),
    QQFace('23', '傲慢', '😤', '表情'),
    QQFace('25', '困', '😪', '表情'),
    QQFace('26', '惊恐', '😱', '表情'),
    QQFace('27', '流汗', '😓', '表情'),
    QQFace('28', '憨笑', '😄', '表情'),
    QQFace('29', '悠闲', '😌', '表情'),
    QQFace('30', '奋斗', '💪', '互动'),
    QQFace('32', '疑问', '❓', '表情'),
    QQFace('33', '嘘', '🤫', '表情'),
    QQFace('34', '晕', '😵', '表情'),
    QQFace('36', '衰', '😵‍💫', '表情'),
    QQFace('38', '敲打', '🔨', '互动'),
    QQFace('39', '再见', '👋', '互动'),
    QQFace('49', '拥抱', '🤗', '互动'),
    QQFace('53', '蛋糕', '🎂', '趣味'),
    QQFace('63', '玫瑰', '🌹', '趣味'),
    QQFace('66', '爱心', '❤️', '互动'),
    QQFace('76', '赞', '👍', '互动'),
    QQFace('78', '握手', '🤝', '互动'),
    QQFace('99', '鼓掌', '👏', '互动'),
    QQFace('106', '委屈', '🥺', '表情'),
    QQFace('107', '快哭了', '🥹', '表情'),
    QQFace('109', '亲亲', '😘', '互动'),
    QQFace('111', '可怜', '😿', '表情'),
    QQFace('178', '斜眼笑', '😏', '表情'),
    QQFace('179', 'doge', '🐶', '趣味'),
    QQFace('277', '汪汪', '🐕', '趣味'),
    QQFace('285', '摸鱼', '🐟', '趣味'),
    QQFace('319', '比心', '🫰', '互动'),
    QQFace('324', '吃瓜', '🍉', '趣味'),
  ];

  static List<QQFace> byCategory(String category) {
    if (category.isEmpty || category == '全部') return items;
    return items.where((f) => f.category == category).toList(growable: false);
  }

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

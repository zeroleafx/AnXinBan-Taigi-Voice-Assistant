// BERT WordPiece tokenizer (matching the benchmark tokenizer) for BGE-small-zh-v1.5.
// The query prefix and max length match the desktop benchmark. Native models
// accept a fixed 512-token input; padding is masked.
class BgeTokenizer {
  BgeTokenizer(String lines)
    : _vocab = {
        for (final (i, token) in lines.split('\n').indexed)
          token.trimRight(): i,
      };
  final Map<String, int> _vocab;
  static const prefix = '为这个句子生成表示以用于检索相关文章：';
  static const maxQueryTokens = 256;
  static const modelTokens = 512;
  static final _punctuation = RegExp(r'\p{P}', unicode: true);
  static final _whitespace = RegExp(r'\s', unicode: true);
  static final _control = RegExp(r'[\p{Cc}\p{Cf}]', unicode: true);

  static bool _chinese(int c) =>
      (c >= 0x4e00 && c <= 0x9fff) ||
      (c >= 0x3400 && c <= 0x4dbf) ||
      (c >= 0x20000 && c <= 0x2a6df) ||
      (c >= 0x2a700 && c <= 0x2b73f) ||
      (c >= 0x2b740 && c <= 0x2b81f) ||
      (c >= 0x2b820 && c <= 0x2ceaf) ||
      (c >= 0xf900 && c <= 0xfaff) ||
      (c >= 0x2f800 && c <= 0x2fa1f);

  static bool _asciiPunctuation(int c) =>
      (c >= 33 && c <= 47) ||
      (c >= 58 && c <= 64) ||
      (c >= 91 && c <= 96) ||
      (c >= 123 && c <= 126);

  Iterable<String> _words(String text) sync* {
    final word = StringBuffer();
    for (final c in text.runes) {
      final s = String.fromCharCode(c);
      if (_whitespace.hasMatch(s)) {
        if (word.isNotEmpty) {
          yield word.toString();
          word.clear();
        }
      } else if (c == 0 || c == 0xfffd || _control.hasMatch(s)) {
        continue;
      } else if (_chinese(c) ||
          _asciiPunctuation(c) ||
          _punctuation.hasMatch(s)) {
        if (word.isNotEmpty) {
          yield word.toString();
          word.clear();
        }
        yield s;
      } else {
        word.write(s);
      }
    }
    if (word.isNotEmpty) yield word.toString();
  }

  List<int> _pieces(String word) {
    final chars = word.runes.toList();
    if (chars.length > 100) return [_vocab['[UNK]']!];
    final ids = <int>[];
    var start = 0;
    while (start < chars.length) {
      int? found;
      var end = chars.length;
      while (end > start) {
        final candidate =
            (start == 0 ? '' : '##') +
            String.fromCharCodes(chars.sublist(start, end));
        found = _vocab[candidate];
        if (found != null) break;
        end--;
      }
      if (found == null) return [_vocab['[UNK]']!];
      ids.add(found);
      start = end;
    }
    return ids;
  }

  List<int> encode(String query) {
    final result = <int>[_vocab['[CLS]']!];
    for (final word in _words((prefix + query).toLowerCase())) {
      result.addAll(_pieces(word).take(maxQueryTokens - 1 - result.length));
      if (result.length == maxQueryTokens - 1) break;
    }
    result.add(_vocab['[SEP]']!);
    return result;
  }

  ({List<int> ids, List<int> mask}) padded(String query) {
    final ids = encode(query);
    final length = ids.length;
    return (
      ids: [...ids, ...List.filled(modelTokens - length, _vocab['[PAD]']!)],
      mask: [
        ...List.filled(length, 1),
        ...List.filled(modelTokens - length, 0),
      ],
    );
  }
}

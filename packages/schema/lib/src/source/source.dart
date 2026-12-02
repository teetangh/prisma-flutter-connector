/// Source text, positions and spans.
library;

/// One schema file: a path (used only for display) and its text.
final class SourceFile {
  SourceFile(this.path, this.text) : _lineStarts = _computeLineStarts(text);

  /// Path as given by the caller. Shown in diagnostics.
  final String path;

  /// Full text of the file.
  final String text;

  final List<int> _lineStarts;

  /// Number of lines in the file (an empty file has one line).
  int get lineCount => _lineStarts.length;

  /// Location of [offset] (0-based) as a 1-based line and column.
  SourceLocation locationOf(int offset) {
    final clamped = offset.clamp(0, text.length);
    var low = 0;
    var high = _lineStarts.length - 1;
    while (low < high) {
      final mid = (low + high + 1) >> 1;
      if (_lineStarts[mid] <= clamped) {
        low = mid;
      } else {
        high = mid - 1;
      }
    }
    return SourceLocation(
      offset: clamped,
      line: low + 1,
      column: clamped - _lineStarts[low] + 1,
    );
  }

  /// Text of the 1-based [line], without its line terminator.
  String lineText(int line) {
    final start = _lineStarts[line - 1];
    var end = line < _lineStarts.length ? _lineStarts[line] : text.length;
    while (end > start && (text[end - 1] == '\n' || text[end - 1] == '\r')) {
      end--;
    }
    return text.substring(start, end);
  }

  /// A span covering `[start, end)` of this file.
  SourceSpan span(int start, int end) => SourceSpan(this, start, end);

  static List<int> _computeLineStarts(String text) {
    final starts = <int>[0];
    for (var i = 0; i < text.length; i++) {
      final unit = text.codeUnitAt(i);
      if (unit == 0x0A) {
        starts.add(i + 1);
      } else if (unit == 0x0D) {
        if (i + 1 < text.length && text.codeUnitAt(i + 1) == 0x0A) i++;
        starts.add(i + 1);
      }
    }
    return starts;
  }

  @override
  String toString() => 'SourceFile($path)';
}

/// A position in a file: 0-based [offset], 1-based [line] and [column].
final class SourceLocation {
  const SourceLocation({
    required this.offset,
    required this.line,
    required this.column,
  });

  final int offset;
  final int line;
  final int column;

  @override
  bool operator ==(Object other) =>
      other is SourceLocation && other.offset == offset;

  @override
  int get hashCode => offset.hashCode;

  @override
  String toString() => '$line:$column';
}

/// A half-open range `[start, end)` of one [file].
final class SourceSpan {
  const SourceSpan(this.file, this.start, this.end);

  final SourceFile file;

  /// Offset of the first character.
  final int start;

  /// Offset just past the last character.
  final int end;

  int get length => end - start;

  /// The text covered by this span.
  String get text => file.text.substring(start, end);

  SourceLocation get startLocation => file.locationOf(start);

  SourceLocation get endLocation => file.locationOf(end);

  /// `path:line:column` of the start of the span.
  String get display {
    final location = startLocation;
    return '${file.path}:${location.line}:${location.column}';
  }

  /// The smallest span covering both this span and [other] (same file).
  SourceSpan to(SourceSpan other) => SourceSpan(
        file,
        start < other.start ? start : other.start,
        end > other.end ? end : other.end,
      );

  @override
  bool operator ==(Object other) =>
      other is SourceSpan &&
      identical(other.file, file) &&
      other.start == start &&
      other.end == end;

  @override
  int get hashCode => Object.hash(file, start, end);

  @override
  String toString() => display;
}

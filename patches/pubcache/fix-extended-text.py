#!/usr/bin/env python3
"""Flutter 3.45 added SelectionHandler.contentLength/getSelection; _SelectableFragment
(an in-tree fork of Flutter's paragraph.dart) must implement them.

Fails (exit 1) when the package is absent or the anchor changed, so a stale patch
cannot silently slip past and blow up later inside `flutter build`.
"""
import glob, sys

files = glob.glob('/root/.pub-cache/hosted/pub.dev/extended_text-*/lib/src/official/rendering/paragraph.dart')
if not files:
    files = glob.glob('/home/*/.pub-cache/hosted/pub.dev/extended_text-*/lib/src/official/rendering/paragraph.dart')
if not files:
    print('ERROR: extended_text not found in pub-cache; cannot patch nor verify', file=sys.stderr)
    sys.exit(1)
anchor = '''  final TextRange range;
  final _RenderParagraph paragraph;
  final String fullText;
'''
addition = anchor + '''
  @override
  int get contentLength => range.end - range.start;

  @override
  SelectedContentRange? getSelection() {
    if (_textSelectionStart == null || _textSelectionEnd == null) {
      return null;
    }
    return SelectedContentRange(
      startOffset: _textSelectionStart!.offset,
      endOffset: _textSelectionEnd!.offset,
    );
  }
'''
for p in files:
    s = open(p).read()
    if 'int get contentLength' in s:
        print('already patched:', p)
        continue
    if anchor not in s:
        print('ERROR: anchor not found in', p, '- upstream package changed shape', file=sys.stderr)
        sys.exit(1)
    open(p, 'w').write(s.replace(anchor, addition, 1))
    print('patched:', p)

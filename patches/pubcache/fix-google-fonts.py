#!/usr/bin/env python3
"""Dart 3.13 forbids FontWeight as a const map key; drop const on the weight map.

Fails (exit 1) when the package is absent or the pattern changed, so a stale
patch cannot silently slip past and blow up later inside `flutter build`.
Accepts the package having fixed itself upstream (pattern gone, new form present).
"""
import glob, sys

files = glob.glob('/root/.pub-cache/hosted/pub.dev/google_fonts-*/lib/src/google_fonts_variant.dart')
if not files:
    files = glob.glob('/home/*/.pub-cache/hosted/pub.dev/google_fonts-*/lib/src/google_fonts_variant.dart')
if not files:
    print('ERROR: google_fonts not found in pub-cache; cannot patch nor verify', file=sys.stderr)
    sys.exit(1)
retired = True
for p in files:
    s = open(p).read()
    old = 'const _fontWeightToFilenameWeightParts = {'
    if old in s:
        s = s.replace(old, 'final _fontWeightToFilenameWeightParts = <FontWeight, String>{', 1)
        open(p, 'w').write(s)
        print('patched:', p)
    elif 'final _fontWeightToFilenameWeightParts' in s:
        print('already patched:', p)
    else:
        # Neither old nor new form: upstream package changed shape.
        print('ERROR: neither const nor final form found in', p, file=sys.stderr)
        sys.exit(1)
sys.exit(0)

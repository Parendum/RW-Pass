#!/usr/bin/env python3
"""Compare generated-value strength through RW Pass's C ABI to KeePassXC source.

Uses disposable generated values only. The oracle is compiled independently from
references/keepassxc/src/thirdparty/zxcvbn, not from the vendored RW Pass copy.
Usage: generator_strength.py CORE_LIBRARY ORACLE_LIBRARY
"""
import ctypes
import json
import math
from pathlib import Path
import sys

core = ctypes.CDLL(str(Path(sys.argv[1]).resolve()))
core.rw_call.argtypes = [ctypes.c_char_p]
core.rw_call.restype = ctypes.c_void_p
core.rw_free.argtypes = [ctypes.c_void_p]
core.rw_free.restype = None
oracle = ctypes.CDLL(str(Path(sys.argv[2]).resolve()))
oracle.ZxcvbnMatch.argtypes = [ctypes.c_char_p, ctypes.c_void_p, ctypes.c_void_p]
oracle.ZxcvbnMatch.restype = ctypes.c_double

def generate(**options):
    ptr = core.rw_call(json.dumps({'op': 'generate', **options}).encode())
    assert ptr, 'Null core response'
    try:
        response = json.loads(ctypes.string_at(ptr))
    finally:
        core.rw_free(ptr)
    assert response['ok'], response.get('code')
    return response['data']

groups = ['uppercase', 'lowercase', 'digits', 'logograms',
          'punctuation', 'quotes', 'dashes', 'math', 'braces']
for length in [16, 32, 50, 100, 256, 300, 1024]:
    result = generate(mode='password', length=length, character_groups=groups,
                      exclude_similar=False, ensure_each_group=False)
    value = result['password']  # ASCII here, so UTF-16 and scalar counts coincide.
    expected = oracle.ZxcvbnMatch(value[:256].encode(), None, None)
    if length > 256:
        expected *= length / 256
    expected = min(expected, length * math.log2(94))
    assert math.isclose(result['entropy_bits'], expected, abs_tol=1e-8), f'Estimator mismatch at length {length}: RW Pass {result["entropy_bits"]:.2f}, KeePassXC {expected:.2f}'
    if length >= 50:
        assert result['entropy_bits'] > 100 and result['quality'] == 'Excellent'
    print(f'PASS: {length} characters match KeePassXC estimator; {result["entropy_bits"]:.2f} bits')

constant = generate(mode='password', length=50, character_groups=[], additional_chars='a')
assert constant['entropy_bits'] == 0 and constant['quality'] == 'Bad'
phrase = generate(mode='passphrase', word_count=7)
assert math.isclose(phrase['entropy_bits'], 7 * math.log2(7776)) and phrase['quality'] == 'Good'
print('PASS: singleton pool remains Bad; EFF passphrase estimate is unchanged')

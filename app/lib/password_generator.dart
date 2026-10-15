import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'core_bridge.dart';
import 'password_text_style.dart';

/// Generates through the core; only generation options leave this widget for
/// persistence. Generated passwords are held in memory until the dialog closes.
class PasswordGenerator extends StatefulWidget {
  const PasswordGenerator({
    super.key,
    required this.generate,
    required this.onCopy,
    this.initialOptions = const {},
    this.onOptionsChanged,
    this.usePassword = false,
  });

  final Future<Map<String, dynamic>> Function(Map<String, dynamic>) generate;
  final Future<void> Function(String) onCopy;
  final Map<String, dynamic> initialOptions;
  final ValueChanged<Map<String, dynamic>>? onOptionsChanged;
  final bool usePassword;

  @override
  State<PasswordGenerator> createState() => _PasswordGeneratorState();
}

class _PasswordGeneratorState extends State<PasswordGenerator> {
  static const _background = Color(0xff2d2f30),
      _panel = Color(0xff363839),
      _field = Color(0xff242627),
      _border = Color(0xff4b4e50),
      _green = Color(0xff78b66b);
  static const _categories = <String, (String, String)>{
    'uppercase': ('A–Z', 'Uppercase letters'),
    'lowercase': ('a–z', 'Lowercase letters'),
    'digits': ('0–9', 'Digits'),
    'logograms': ('# \$ % & @ ^ ` ~', 'Logograms'),
    'extended_ascii': ('Extended ASCII', 'Extended ASCII'),
    'punctuation': (', . ; :', 'Punctuation'),
    'quotes': ('" \'', 'Quotes'),
    'dashes': ('\\ / | _ -', 'Dashes and slashes'),
    'math': ('< > * + ! ? =', 'Math symbols'),
    'braces': ('{ [ ( ) ] }', 'Braces'),
  };
  static const _symbols = [
    'logograms',
    'punctuation',
    'quotes',
    'dashes',
    'math',
    'braces',
  ];
  late final TextEditingController _lengthText,
      _wordText,
      _additionalText,
      _excludedText,
      _separatorText;
  final _output = TextEditingController(), _scroll = ScrollController();
  late Set<String> _groups;
  late bool _advanced, _basicSymbols, _excludeSimilar, _ensureEach;
  late int _length, _words;
  late String _mode, _separatorChoice, _wordCase;
  bool _reveal = true, _pending = true, _lengthValid = true, _wordsValid = true;
  int _revision = 0;
  Timer? _debounce;
  Map<String, dynamic>? _result;
  String? _error;
  bool get _fresh =>
      !_pending && _error == null && _result != null && _output.text.isNotEmpty;

  @override
  void initState() {
    super.initState();
    final options = widget.initialOptions;
    int integer(String key, int fallback, int maximum) => options[key] is int
        ? (options[key] as int).clamp(1, maximum)
        : fallback;
    String text(String key, String fallback) => options[key] is String
        ? (options[key] as String).characters.take(4096).join()
        : fallback;
    _length = integer('length', 32, 999);
    _words = integer('word_count', 7, 100);
    _mode = options['mode'] == 'passphrase' ? 'passphrase' : 'password';
    _advanced = options['advanced'] == true;
    _basicSymbols = options['basic_symbols'] != false;
    _excludeSimilar = options['exclude_similar'] != false;
    _ensureEach = options['ensure_each_group'] != false;
    final categories = options['character_groups'];
    _groups = categories is List
        ? categories.whereType<String>().where(_categories.containsKey).toSet()
        : {'uppercase', 'lowercase', 'digits', 'logograms'};
    _lengthText = TextEditingController(text: '$_length');
    _wordText = TextEditingController(text: '$_words');
    _additionalText = TextEditingController(text: text('additional_chars', ''));
    _excludedText = TextEditingController(text: text('excluded_chars', ''));
    _separatorText = TextEditingController(text: text('separator', ' '));
    _separatorChoice = _separators.containsKey(_separatorText.text)
        ? _separatorText.text
        : 'custom';
    _wordCase =
        ['lower', 'upper', 'title', 'mixed'].contains(options['word_case'])
        ? options['word_case']
        : 'lower';
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _changed(immediate: true, persist: false);
    });
  }

  static const _separators = {
    ' ': 'Space',
    '-': 'Hyphen',
    '_': 'Underscore',
    '.': 'Period',
    ',': 'Comma',
    '': 'None',
  };

  Map<String, dynamic> get _preferences => {
    'mode': _mode,
    'length': _length,
    'character_groups': _categories.keys.where(_groups.contains).toList(),
    'additional_chars': _additionalText.text,
    'excluded_chars': _excludedText.text,
    'exclude_similar': _excludeSimilar,
    'ensure_each_group': _ensureEach,
    'word_count': _words,
    'separator': _separatorText.text,
    'word_case': _wordCase,
    'advanced': _advanced,
    'basic_symbols': _basicSymbols,
  };

  Map<String, dynamic> get _requestOptions {
    if (_mode == 'passphrase') {
      return {
        'mode': _mode,
        'word_count': _words,
        'separator': _separatorText.text,
        'word_case': _wordCase,
      };
    }
    final groups = _advanced
        ? _groups
        : {
            ..._groups.where(
              (g) => [
                'uppercase',
                'lowercase',
                'digits',
                'extended_ascii',
              ].contains(g),
            ),
            if (_basicSymbols) ..._symbols,
          };
    return {
      'mode': _mode,
      'length': _length,
      'character_groups': _categories.keys.where(groups.contains).toList(),
      'additional_chars': _advanced ? _additionalText.text : '',
      'excluded_chars': _advanced ? _excludedText.text : '',
      'exclude_similar': _advanced && _excludeSimilar,
      'ensure_each_group': _advanced && _ensureEach,
    };
  }

  void _changed({bool immediate = false, bool persist = true}) {
    _debounce?.cancel();
    final revision = ++_revision;
    _output.clear();
    setState(() {
      _result = null;
      _error = null;
      _pending = true;
    });
    if ((_mode == 'password' && !_lengthValid) ||
        (_mode == 'passphrase' && !_wordsValid)) {
      setState(() {
        _pending = false;
        _error = _mode == 'password'
            ? 'Enter a length between 1 and 999.'
            : 'Enter a word count between 1 and 100.';
      });
      return;
    }
    if (persist) widget.onOptionsChanged?.call(_preferences);
    if (immediate) {
      unawaited(_generate(revision, _requestOptions));
    } else {
      final options = _requestOptions;
      _debounce = Timer(
        const Duration(milliseconds: 150),
        () => unawaited(_generate(revision, options)),
      );
    }
  }

  Future<void> _generate(int revision, Map<String, dynamic> options) async {
    try {
      final result = await widget.generate(
        Map<String, dynamic>.unmodifiable(options),
      );
      if (!mounted || revision != _revision) return;
      final password = result['password'];
      if (password is! String || password.isEmpty) {
        throw const FormatException();
      }
      _output.text = password;
      setState(() {
        _result = result;
        _pending = false;
      });
    } catch (error) {
      if (!mounted || revision != _revision) return;
      _output.clear();
      setState(() {
        _result = null;
        _pending = false;
        _error = error is CoreException
            ? error.message
            : 'Could not generate a password. Check the selected character groups and options.';
      });
    }
  }

  Future<void> _copy() async {
    if (!_fresh) return;
    final revision = _revision;
    try {
      await widget.onCopy(_output.text);
    } catch (_) {
      if (!mounted || revision != _revision) return;
      _output.clear();
      setState(() {
        _result = null;
        _error = 'Could not copy the generated value.';
      });
    }
  }

  @override
  void dispose() {
    ++_revision;
    _debounce?.cancel();
    for (final controller in [
      _output,
      _lengthText,
      _wordText,
      _additionalText,
      _excludedText,
      _separatorText,
    ]) {
      controller.clear();
      controller.dispose();
    }
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final desktop = box.maxWidth >= 700;
      final base = ThemeData.dark(useMaterial3: false);
      final theme = base.copyWith(
        scaffoldBackgroundColor: _background,
        colorScheme: const ColorScheme.dark(primary: _green, surface: _panel),
        textTheme: base.textTheme.copyWith(
          bodyMedium: base.textTheme.bodyMedium!.copyWith(fontSize: 12),
          labelLarge: base.textTheme.labelLarge!.copyWith(fontSize: 12),
        ),
        visualDensity: VisualDensity.compact,
        inputDecorationTheme: InputDecorationTheme(
          isDense: true,
          filled: true,
          fillColor: _field,
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 10,
            vertical: 10,
          ),
          border: const OutlineInputBorder(
            borderRadius: BorderRadius.zero,
            borderSide: BorderSide(color: _border),
          ),
          enabledBorder: const OutlineInputBorder(
            borderRadius: BorderRadius.zero,
            borderSide: BorderSide(color: _border),
          ),
        ),
      );
      return Theme(
        data: theme,
        child: Dialog(
          key: const ValueKey('password-generator'),
          backgroundColor: _background,
          shape: const RoundedRectangleBorder(),
          insetPadding: EdgeInsets.all(desktop ? 24 : 10),
          child: SizedBox(
            width: desktop ? box.maxWidth - 48 : box.maxWidth - 20,
            height: desktop
                ? box.maxHeight - 48
                : math.min(720, box.maxHeight - 20),
            child: Column(
              children: [
                Container(
                  height: 40,
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  decoration: const BoxDecoration(
                    border: Border(bottom: BorderSide(color: _border)),
                  ),
                  alignment: Alignment.centerLeft,
                  child: const Text(
                    'Password generator',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                ),
                Expanded(
                  child: Align(
                    alignment: desktop ? Alignment.center : Alignment.topCenter,
                    child: Scrollbar(
                      controller: _scroll,
                      thumbVisibility: true,
                      child: SingleChildScrollView(
                        key: const ValueKey('generator-scroll'),
                        controller: _scroll,
                        padding: EdgeInsets.all(desktop ? 24 : 12),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            _outputRow(),
                            const SizedBox(height: 6),
                            LinearProgressIndicator(
                              key: const ValueKey('generator-quality-bar'),
                              minHeight: 4,
                              value: _fresh
                                  ? (((_result?['entropy_bits'] as num?)
                                                    ?.toDouble() ??
                                                0) /
                                            200)
                                        .clamp(0, 1)
                                  : 0,
                              color: _qualityColor,
                              backgroundColor: _field,
                            ),
                            const SizedBox(height: 8),
                            _statistics(),
                            if (_error != null)
                              Padding(
                                padding: const EdgeInsets.only(top: 8),
                                child: Text(
                                  _error!,
                                  key: const ValueKey('generator-error'),
                                  style: const TextStyle(
                                    color: Color(0xffffb4a9),
                                  ),
                                ),
                              ),
                            const SizedBox(height: 14),
                            Row(
                              children: [
                                _tab('Password', 'password'),
                                _tab('Passphrase', 'passphrase'),
                              ],
                            ),
                            Material(
                              color: _panel,
                              shape: const RoundedRectangleBorder(
                                side: BorderSide(color: _border),
                              ),
                              child: Padding(
                                padding: const EdgeInsets.all(12),
                                child: _mode == 'password'
                                    ? _passwordOptions()
                                    : _passphraseOptions(),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 6, 12, 10),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      TextButton(
                        key: const ValueKey('generator-close'),
                        onPressed: () => Navigator.of(context).pop(),
                        child: const Text('Close'),
                      ),
                      if (widget.usePassword) ...[
                        const SizedBox(width: 8),
                        ElevatedButton(
                          key: const ValueKey('generator-use'),
                          onPressed: _fresh
                              ? () => Navigator.of(context).pop(_output.text)
                              : null,
                          child: const Text('Use password'),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    },
  );

  Color get _qualityColor =>
      switch ((_result?['quality'] ?? '').toString().toLowerCase()) {
        'excellent' => const Color(0xff64af54),
        'good' => const Color(0xffb9b34d),
        'weak' => const Color(0xffd59645),
        _ => const Color(0xffc36259),
      };

  Widget _outputRow() => Row(
    children: [
      Expanded(
        child: TextField(
          key: const ValueKey('generator-output'),
          controller: _output,
          readOnly: true,
          obscureText: !_reveal,
          maxLines: 1,
          enableSuggestions: false,
          autocorrect: false,
          style: passwordTextStyle.copyWith(fontSize: 16),
          decoration: InputDecoration(
            hintText: _pending ? 'Generating…' : 'Generated password',
            suffixIcon: IconButton(
              tooltip: _reveal ? 'Hide password' : 'Show password',
              onPressed: () => setState(() => _reveal = !_reveal),
              icon: Icon(
                _reveal
                    ? Icons.visibility_outlined
                    : Icons.visibility_off_outlined,
                size: 18,
              ),
            ),
          ),
        ),
      ),
      const SizedBox(width: 5),
      IconButton(
        key: const ValueKey('generator-regenerate'),
        tooltip: 'Regenerate password',
        onPressed: () => _changed(immediate: true, persist: false),
        icon: const Icon(Icons.refresh, size: 20),
      ),
      IconButton(
        key: const ValueKey('generator-copy'),
        tooltip: 'Copy password',
        onPressed: _fresh ? _copy : null,
        icon: const Icon(Icons.content_paste_outlined, size: 20),
      ),
    ],
  );

  Widget _statistics() {
    final quality = _fresh ? (_result?['quality'] ?? '—').toString() : '—';
    final entropy = _fresh
        ? (_result?['entropy_bits'] as num?)?.toStringAsFixed(2) ?? '—'
        : '—';
    final characters = _fresh
        ? (_result?['characters'] ?? _output.text.runes.length)
        : '—';
    return LayoutBuilder(
      builder: (context, box) {
        final items = [
          Text('Password quality: $quality'),
          Text('Characters: $characters'),
          Tooltip(
            message: _mode == 'passphrase'
                ? 'Word-selection entropy estimate; separators and case do not add assumed randomness.'
                : 'Heuristic entropy estimate, not a guarantee of password strength.',
            child: Text('Estimated entropy: $entropy bit'),
          ),
        ];
        return box.maxWidth >= 900
            ? Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: items,
              )
            : Wrap(spacing: 20, runSpacing: 5, children: items);
      },
    );
  }

  Widget _tab(String label, String mode) => OutlinedButton(
    key: ValueKey('generator-tab-$mode'),
    style: OutlinedButton.styleFrom(
      backgroundColor: _mode == mode ? _panel : _field,
      foregroundColor: Colors.white,
      shape: const RoundedRectangleBorder(),
      side: BorderSide(color: _mode == mode ? _green : _border),
      minimumSize: const Size(0, 34),
      padding: const EdgeInsets.symmetric(horizontal: 10),
    ),
    onPressed: () {
      if (_mode != mode) {
        _mode = mode;
        _changed(immediate: true);
      }
    },
    child: Text(label),
  );

  Widget _numberControls({required bool password}) {
    final value = password ? _length : _words, maximum = password ? 128 : 40;
    final slider = Slider(
      key: ValueKey(
        password ? 'generator-length-slider' : 'generator-word-slider',
      ),
      min: 1,
      max: maximum.toDouble(),
      divisions: maximum - 1,
      value: value.clamp(1, maximum).toDouble(),
      onChanged: (v) {
        if (password) {
          _length = v.round();
          _lengthValid = true;
          _lengthText.text = '$_length';
        } else {
          _words = v.round();
          _wordsValid = true;
          _wordText.text = '$_words';
        }
        _changed();
      },
    );
    final number = SizedBox(
      width: 76,
      child: TextField(
        key: ValueKey(password ? 'generator-length' : 'generator-word-count'),
        controller: password ? _lengthText : _wordText,
        enableSuggestions: false,
        autocorrect: false,
        keyboardType: TextInputType.number,
        inputFormatters: [FilteringTextInputFormatter.digitsOnly],
        decoration: InputDecoration(
          semanticCounterText: password ? 'Password length' : 'Word count',
        ),
        onChanged: (text) {
          final parsed = int.tryParse(text), maximum = password ? 999 : 100;
          final valid = parsed != null && parsed >= 1 && parsed <= maximum;
          if (password) {
            _lengthValid = valid;
            if (valid) _length = parsed;
          } else {
            _wordsValid = valid;
            if (valid) _words = parsed;
          }
          _changed();
        },
      ),
    );
    final advanced = OutlinedButton(
      key: const ValueKey('generator-advanced'),
      style: OutlinedButton.styleFrom(
        backgroundColor: _advanced ? const Color(0xff314b31) : _field,
        foregroundColor: Colors.white,
        shape: const RoundedRectangleBorder(),
      ),
      onPressed: () {
        _advanced = !_advanced;
        _changed(immediate: true);
      },
      child: const Text('Advanced'),
    );
    return LayoutBuilder(
      builder: (context, box) => box.maxWidth < 440
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(password ? 'Length:' : 'Word count:'),
                Row(
                  children: [
                    Expanded(child: slider),
                    number,
                  ],
                ),
                if (password)
                  Align(alignment: Alignment.centerRight, child: advanced),
              ],
            )
          : Row(
              children: [
                Text(password ? 'Length:' : 'Word count:'),
                Expanded(child: slider),
                number,
                if (password) ...[const SizedBox(width: 12), advanced],
              ],
            ),
    );
  }

  Widget _category(String id) {
    final (label, tooltip) = _categories[id]!;
    return _toggle(id, label, tooltip, _groups.contains(id), () {
      if (!_groups.remove(id)) _groups.add(id);
      _changed(immediate: true);
    });
  }

  Widget _toggle(
    String id,
    String label,
    String tooltip,
    bool selected,
    VoidCallback changed,
  ) => Tooltip(
    message: tooltip,
    child: SizedBox(
      width:
          id == 'logograms' ||
              id == 'extended_ascii' ||
              id == 'basic_symbols' ||
              id == 'math' ||
              id == 'braces'
          ? 148
          : 96,
      height: 34,
      child: OutlinedButton(
        key: ValueKey('generator-category-$id'),
        style: OutlinedButton.styleFrom(
          backgroundColor: selected ? const Color(0xff314b31) : _field,
          foregroundColor: Colors.white,
          side: BorderSide(color: selected ? const Color(0xff5b8254) : _border),
          shape: const RoundedRectangleBorder(),
          padding: const EdgeInsets.symmetric(horizontal: 8),
        ),
        onPressed: changed,
        child: Text(label, style: const TextStyle(fontSize: 12)),
      ),
    ),
  );

  Widget _passwordOptions() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      _numberControls(password: true),
      const SizedBox(height: 12),
      const Text(
        'Character types',
        style: TextStyle(fontWeight: FontWeight.w600),
      ),
      const SizedBox(height: 10),
      Container(
        key: const ValueKey('generator-character-panel'),
        decoration: BoxDecoration(border: Border.all(color: _border)),
        padding: const EdgeInsets.all(12),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 612),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Wrap(
                  alignment: WrapAlignment.center,
                  spacing: 7,
                  runSpacing: 7,
                  children: [
                    _category('uppercase'),
                    _category('lowercase'),
                    _category('digits'),
                    if (_advanced)
                      _category('logograms')
                    else
                      _toggle(
                        'basic_symbols',
                        '/ * + & …',
                        'Special characters',
                        _basicSymbols,
                        () {
                          _basicSymbols = !_basicSymbols;
                          _changed(immediate: true);
                        },
                      ),
                    _category('extended_ascii'),
                    if (_advanced) ...[
                      _category('punctuation'),
                      _category('quotes'),
                      _category('dashes'),
                      _category('math'),
                      _category('braces'),
                    ],
                  ],
                ),
                if (_advanced) ...[
                  const SizedBox(height: 14),
                  _labeled(
                    'Also choose from:',
                    TextField(
                      key: const ValueKey('generator-additional'),
                      controller: _additionalText,
                      enableSuggestions: false,
                      autocorrect: false,
                      maxLength: 4096,
                      decoration: const InputDecoration(counterText: ''),
                      onChanged: (_) => _changed(),
                    ),
                  ),
                  const SizedBox(height: 8),
                  _labeled(
                    'Do not include:',
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            key: const ValueKey('generator-excluded'),
                            controller: _excludedText,
                            enableSuggestions: false,
                            autocorrect: false,
                            maxLength: 4096,
                            decoration: const InputDecoration(counterText: ''),
                            onChanged: (_) => _changed(),
                          ),
                        ),
                        const SizedBox(width: 8),
                        OutlinedButton(
                          key: const ValueKey('generator-hex'),
                          onPressed: () {
                            _groups = {'uppercase', 'digits'};
                            _basicSymbols = false;
                            _excludeSimilar = false;
                            _additionalText.clear();
                            _excludedText.text = 'GHIJKLMNOPQRSTUVWXYZ';
                            _changed(immediate: true);
                          },
                          child: const Text('Hexadecimal'),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 8),
                  _check('Exclude similar characters', _excludeSimilar, (v) {
                    _excludeSimilar = v;
                    _changed(immediate: true);
                  }),
                  _check(
                    'Ensure every character group is represented',
                    _ensureEach,
                    (v) {
                      _ensureEach = v;
                      _changed(immediate: true);
                    },
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    ],
  );

  Widget _check(String label, bool value, ValueChanged<bool> changed) =>
      CheckboxListTile(
        title: Text(label, style: const TextStyle(fontSize: 12)),
        value: value,
        onChanged: (v) => changed(v!),
        dense: true,
        contentPadding: EdgeInsets.zero,
        controlAffinity: ListTileControlAffinity.leading,
      );

  Widget _labeled(String label, Widget child) => LayoutBuilder(
    builder: (context, box) => box.maxWidth < 500
        ? Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [Text(label), const SizedBox(height: 5), child],
          )
        : Row(
            children: [
              SizedBox(width: 150, child: Text(label)),
              Expanded(child: child),
            ],
          ),
  );

  Widget _passphraseOptions() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      _numberControls(password: false),
      const SizedBox(height: 16),
      _labeled(
        'Word list:',
        const Padding(
          padding: EdgeInsets.symmetric(vertical: 8),
          child: Text('EFF large word list · 7,776 words'),
        ),
      ),
      const SizedBox(height: 10),
      _labeled(
        'Word separator:',
        DropdownButtonFormField<String>(
          key: const ValueKey('generator-separator-choice'),
          value: _separatorChoice,
          isExpanded: true,
          decoration: const InputDecoration(),
          items: [
            for (final e in _separators.entries)
              DropdownMenuItem(value: e.key, child: Text(e.value)),
            const DropdownMenuItem(value: 'custom', child: Text('Custom')),
          ],
          onChanged: (v) {
            _separatorChoice = v!;
            if (v != 'custom') _separatorText.text = v;
            _changed();
          },
        ),
      ),
      if (_separatorChoice == 'custom') ...[
        const SizedBox(height: 8),
        _labeled(
          'Custom separator:',
          TextField(
            key: const ValueKey('generator-separator'),
            controller: _separatorText,
            enableSuggestions: false,
            autocorrect: false,
            maxLength: 64,
            decoration: const InputDecoration(counterText: ''),
            onChanged: (_) => _changed(),
          ),
        ),
      ],
      const SizedBox(height: 10),
      _labeled(
        'Word case:',
        DropdownButtonFormField<String>(
          key: const ValueKey('generator-word-case'),
          value: _wordCase,
          isExpanded: true,
          items: const [
            DropdownMenuItem(value: 'lower', child: Text('lower case')),
            DropdownMenuItem(value: 'upper', child: Text('UPPER CASE')),
            DropdownMenuItem(value: 'title', child: Text('Title Case')),
            DropdownMenuItem(value: 'mixed', child: Text('MIXED case')),
          ],
          onChanged: (v) {
            _wordCase = v!;
            _changed(immediate: true);
          },
        ),
      ),
    ],
  );
}

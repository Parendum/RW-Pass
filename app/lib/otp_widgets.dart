import 'dart:async';

import 'package:flutter/material.dart';

import 'password_text_style.dart';

typedef OtpCodeFetcher = Future<Map<String, dynamic>> Function();
typedef OtpPreview =
    Future<Map<String, dynamic>> Function(Map<String, dynamic> config);

/// A code-only view. Seeds stay with the caller and never enter this widget.
/// Change [identity] whenever the entry or unlocked vault session changes.
class OtpCodeView extends StatefulWidget {
  const OtpCodeView({
    super.key,
    required this.identity,
    required this.fetchCode,
    required this.onCopy,
    this.mobile = false,
  });

  final Object identity;
  final OtpCodeFetcher fetchCode;
  final Future<void> Function(String code) onCopy;
  final bool mobile;

  @override
  State<OtpCodeView> createState() => _OtpCodeViewState();
}

class _OtpCodeViewState extends State<OtpCodeView> with WidgetsBindingObserver {
  Timer? _timer;
  int _revision = 0;
  int _requestSerial = 0;
  int? _fetchOwner;
  bool _paused = false;
  bool _refreshQueued = false;
  bool _copying = false;
  String? _error;
  _Code? _code;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    _paused = lifecycle != null && lifecycle != AppLifecycleState.resumed;
    if (!_paused) {
      _startTimer();
      _refresh();
    }
  }

  void _startTimer() {
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (_code != null) {
        setState(() {
          if (_code!.expired) _code = null;
        });
      }
      _refresh();
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final paused = state != AppLifecycleState.resumed;
    if (paused == _paused) return;
    _timer?.cancel();
    setState(() {
      _paused = paused;
      _revision++;
      _code = null;
      _error = null;
      _copying = false;
      _refreshQueued = false;
      // A request from before suspension must not block a fresh resume request
      // or clear that newer request's ownership when it eventually completes.
      _fetchOwner = null;
    });
    if (!paused) {
      _startTimer();
      _refresh();
    }
  }

  @override
  void didUpdateWidget(covariant OtpCodeView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.identity != widget.identity) {
      _revision++;
      _code = null;
      _error = null;
      _copying = false;
      _fetchOwner = null;
      _refreshQueued = false;
      _refresh();
    }
  }

  Future<void> _refresh() async {
    if (_paused) return;
    if (_fetchOwner != null) {
      _refreshQueued = true;
      return;
    }
    final request = ++_requestSerial;
    _fetchOwner = request;
    _refreshQueued = false;
    final revision = _revision;
    try {
      final response = await widget.fetchCode();
      if (!mounted || revision != _revision) return;
      final code = _Code.fromMap(response);
      setState(() {
        _code = code.expired ? null : code;
        _error = null;
      });
    } catch (_) {
      if (!mounted || revision != _revision) return;
      setState(() {
        _code = null;
        _error = 'Code unavailable. Try again.';
      });
    } finally {
      if (_fetchOwner == request) {
        _fetchOwner = null;
        if (mounted && !_paused && (_refreshQueued || revision != _revision)) {
          scheduleMicrotask(_refresh);
        }
      }
    }
  }

  Future<void> _copy() async {
    final code = _code;
    if (code == null || code.expired || _copying) {
      if (code?.expired ?? false) {
        setState(() => _code = null);
        _refresh();
      }
      return;
    }
    final revision = _revision;
    setState(() => _copying = true);
    try {
      // The caller obtains a fresh code and checks its vault session before
      // writing to the clipboard. This value is only a convenient argument.
      await widget.onCopy(code.value);
    } catch (_) {
      if (mounted && revision == _revision) {
        setState(() => _error = 'Could not copy the code. Try again.');
      }
    } finally {
      if (mounted && revision == _revision) {
        setState(() => _copying = false);
      }
    }
  }

  @override
  void dispose() {
    _revision++;
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    _code = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final code = _code;
    final warning = code != null && code.remaining <= 10;
    final color = warning ? colors.error : colors.primary;
    return Semantics(
      label: 'One-time password',
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'One-time password',
            style: Theme.of(context).textTheme.labelMedium,
          ),
          SizedBox(height: widget.mobile ? 8 : 4),
          Material(
            color: colors.surfaceContainerLow,
            borderRadius: BorderRadius.circular(12),
            child: InkWell(
              borderRadius: BorderRadius.circular(12),
              onTap: code == null || _copying ? null : _copy,
              child: Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: widget.mobile ? 16 : 8,
                  vertical: widget.mobile ? 12 : 4,
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: code == null
                          ? Text(
                              _paused
                                  ? 'Code hidden while app is inactive.'
                                  : _error ?? 'Refreshing code…',
                            )
                          : FittedBox(
                              fit: BoxFit.scaleDown,
                              alignment: Alignment.centerLeft,
                              child: Text(
                                _groupCode(code.value),
                                maxLines: 1,
                                style: passwordTextStyle.copyWith(
                                  fontSize: widget.mobile ? 28 : 20,
                                  fontWeight: FontWeight.w600,
                                  letterSpacing: 1.5,
                                  color: color,
                                ),
                              ),
                            ),
                    ),
                    IconButton(
                      tooltip: code == null
                          ? 'Retry code'
                          : 'Copy one-time password',
                      onPressed: _paused
                          ? null
                          : code == null
                          ? _refresh
                          : (_copying ? null : _copy),
                      icon: _copying
                          ? const SizedBox.square(
                              dimension: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : Icon(
                              code == null
                                  ? Icons.refresh
                                  : Icons.copy_outlined,
                            ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          if (code != null) ...[
            SizedBox(height: widget.mobile ? 8 : 4),
            LinearProgressIndicator(
              value: (code.remaining / code.period).clamp(0, 1),
              color: color,
              backgroundColor: colors.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(4),
              semanticsLabel:
                  'Time until this code expires: ${code.remaining} ${code.remaining == 1 ? 'second' : 'seconds'}',
            ),
            SizedBox(height: widget.mobile ? 6 : 4),
            Text(
              'Expires in ${code.remaining} ${code.remaining == 1 ? 'second' : 'seconds'} · Tap to copy',
              style: Theme.of(
                context,
              ).textTheme.bodySmall?.copyWith(color: color),
            ),
            if (_error != null)
              Text(_error!, style: TextStyle(color: colors.error)),
          ],
        ],
      ),
    );
  }
}

String _groupCode(String value) {
  if (!RegExp(r'^\d+$').hasMatch(value)) return value;
  final middle = (value.length / 2).ceil();
  return '${value.substring(0, middle)} ${value.substring(middle)}';
}

class _Code {
  const _Code(this.value, this.period, this.receivedRemaining, this.validUntil);
  factory _Code.fromMap(Map<String, dynamic> data) {
    final value = data['code'];
    final period = data['period'];
    final remaining = data['remaining'];
    final deadline = data['valid_until'];
    if (value is! String ||
        value.isEmpty ||
        value.length > 10 ||
        !RegExp(r'^[A-Z0-9]+$').hasMatch(value) ||
        period is! num ||
        !period.isFinite ||
        period < 1 ||
        period > 86400 ||
        remaining is! num ||
        !remaining.isFinite ||
        remaining < 0 ||
        remaining > period ||
        deadline is! num ||
        !deadline.isFinite) {
      throw const FormatException('Invalid OTP response');
    }
    return _Code(
      value,
      period.toInt(),
      remaining.toInt(),
      DateTime.fromMillisecondsSinceEpoch(
        (deadline * 1000).toInt(),
        isUtc: true,
      ),
    );
  }
  final String value;
  final int period;
  final int receivedRemaining;
  final DateTime validUntil;
  int get remaining => receivedRemaining <= 0
      ? 0
      : (validUntil.difference(DateTime.now().toUtc()).inMicroseconds /
                Duration.microsecondsPerSecond)
            .ceil()
            .clamp(0, period);
  bool get expired => remaining <= 0;
}

Future<Map<String, dynamic>?> showOtpSetupDialog(
  BuildContext context, {
  Map<String, dynamic> initialConfig = const {},
  required OtpPreview preview,
  bool mobile = false,
}) => showDialog<Map<String, dynamic>>(
  context: context,
  builder: (_) => OtpSetupDialog(
    initialConfig: initialConfig,
    preview: preview,
    mobile: mobile,
  ),
);

enum _OtpMode { standard, custom, steam }

/// Returns the core's normalized config on Save; cancellation returns null.
/// The owner must close this route if its unlocked vault session ends.
class OtpSetupDialog extends StatefulWidget {
  const OtpSetupDialog({
    super.key,
    this.initialConfig = const {},
    required this.preview,
    this.mobile = false,
  });
  final Map<String, dynamic> initialConfig;
  final OtpPreview preview;
  final bool mobile;

  @override
  State<OtpSetupDialog> createState() => _OtpSetupDialogState();
}

class _OtpSetupDialogState extends State<OtpSetupDialog> {
  final _form = GlobalKey<FormState>();
  late final TextEditingController _secret;
  late final TextEditingController _period;
  late _OtpMode _mode;
  late int _digits;
  late int _steamPeriod;
  late String _algorithm;
  bool _obscured = true;
  bool _pending = false;
  bool _saving = false;
  int _revision = 0;
  int _previewSerial = 0;
  int? _previewOwner;
  _Code? _previewCode;
  Timer? _previewTimer;
  String? _error;

  @override
  void initState() {
    super.initState();
    final config = widget.initialConfig;
    _secret = TextEditingController(text: config['secret'] as String? ?? '');
    _period = TextEditingController(text: '${config['period'] ?? 30}');
    _steamPeriod = config['steam'] == true
        ? config['period'] as int? ?? 30
        : 30;
    _digits = (config['digits'] as int? ?? 6).clamp(6, 10);
    _algorithm = ['SHA1', 'SHA256', 'SHA512'].contains(config['algorithm'])
        ? config['algorithm'] as String
        : 'SHA1';
    _mode = _modeFor(config);
  }

  _OtpMode _modeFor(Map<String, dynamic> config) {
    if (config['steam'] == true) return _OtpMode.steam;
    if ((config['digits'] ?? 6) != 6 ||
        (config['period'] ?? 30) != 30 ||
        (config['algorithm'] ?? 'SHA1') != 'SHA1') {
      return _OtpMode.custom;
    }
    return _OtpMode.standard;
  }

  void _changed() {
    _previewTimer?.cancel();
    setState(() {
      _revision++;
      _previewOwner = null;
      _pending = false;
      _saving = false;
      _previewCode = null;
      _error = null;
    });
  }

  String? _validateSecret(String? input) {
    final value = input?.trim() ?? '';
    if (value.isEmpty) return 'Enter a secret key or setup URI.';
    var seed = value;
    if (value.toLowerCase().startsWith('otpauth:')) {
      final uri = Uri.tryParse(value);
      if (uri == null || uri.scheme != 'otpauth' || uri.host != 'totp') {
        return 'Use an otpauth://totp setup URI.';
      }
      seed = uri.queryParameters['secret'] ?? '';
    }
    final normalized = seed.replaceAll(RegExp(r'[\s=-]'), '');
    if (normalized.isEmpty || !RegExp(r'^[A-Za-z2-7]+$').hasMatch(normalized)) {
      return 'Use a Base32 key (letters A–Z and digits 2–7).';
    }
    return null;
  }

  Map<String, dynamic> _config() => {
    'secret': _secret.text.trim(),
    'digits': _mode == _OtpMode.steam
        ? 5
        : (_mode == _OtpMode.custom ? _digits : 6),
    'period': switch (_mode) {
      _OtpMode.custom => int.parse(_period.text.trim()),
      _OtpMode.steam => _steamPeriod,
      _OtpMode.standard => 30,
    },
    'algorithm': _mode == _OtpMode.custom ? _algorithm : 'SHA1',
    'steam': _mode == _OtpMode.steam,
  };

  Future<void> _preview({bool save = false}) async {
    if (_pending || !_form.currentState!.validate()) return;
    final config = _config();
    _previewTimer?.cancel();
    final revision = _revision;
    final request = ++_previewSerial;
    _previewOwner = request;
    setState(() {
      _pending = true;
      _saving = save;
      _error = null;
      _previewCode = null;
    });
    try {
      final response = await widget.preview(config);
      if (!mounted || revision != _revision) return;
      final code = _Code.fromMap(response);
      final rawConfig = response['config'];
      if (rawConfig is! Map) {
        throw const FormatException('Missing normalized config');
      }
      final normalized = Map<String, dynamic>.from(rawConfig);
      if (save) {
        Navigator.of(context).pop(normalized);
        return;
      }
      setState(() {
        // URI parameters win over defaults, exactly as interpreted by the core.
        _secret.text =
            normalized['secret'] as String? ?? config['secret'] as String;
        _period.text = '${normalized['period'] ?? 30}';
        _digits = (normalized['digits'] as int? ?? 6).clamp(6, 10);
        _algorithm = normalized['algorithm'] as String? ?? 'SHA1';
        _mode = _modeFor(normalized);
        if (_mode == _OtpMode.steam) {
          _steamPeriod = normalized['period'] as int? ?? 30;
        }
        _previewCode = code.expired ? null : code;
        if (code.expired) _error = 'Preview expired. Generate a new code.';
      });
      if (_previewCode != null) {
        _previewTimer = Timer.periodic(const Duration(seconds: 1), (_) {
          if (!mounted || revision != _revision) {
            _previewTimer?.cancel();
            return;
          }
          setState(() {
            if (_previewCode?.expired ?? true) {
              _previewCode = null;
              _error = 'Preview expired. Generate a new code.';
              _previewTimer?.cancel();
            }
          });
        });
      }
    } catch (_) {
      if (mounted && revision == _revision) {
        setState(
          () => _error =
              'Could not generate a code. Check the secret and settings.',
        );
      }
    } finally {
      config.clear();
      if (mounted && _previewOwner == request) {
        setState(() {
          _previewOwner = null;
          _pending = false;
          _saving = false;
        });
      }
    }
  }

  @override
  void dispose() {
    _revision++;
    _previewTimer?.cancel();
    _secret.clear();
    _secret.dispose();
    _period.dispose();
    _previewCode = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return AlertDialog(
      title: const Text('Set up one-time password'),
      scrollable: true,
      content: SizedBox(
        width: widget.mobile ? 340 : 440,
        child: Form(
          key: _form,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                'Enter the secret key or paste the setup link supplied by your account.',
              ),
              const SizedBox(height: 20),
              TextFormField(
                controller: _secret,
                enabled: !_saving,
                obscureText: _obscured,
                style: passwordTextStyle,
                autocorrect: false,
                enableSuggestions: false,
                keyboardType: TextInputType.visiblePassword,
                onChanged: (_) => _changed(),
                validator: _validateSecret,
                decoration: InputDecoration(
                  labelText: 'Secret key or otpauth URI',
                  suffixIcon: IconButton(
                    tooltip: _obscured ? 'Show secret key' : 'Hide secret key',
                    onPressed: () => setState(() => _obscured = !_obscured),
                    icon: Icon(
                      _obscured
                          ? Icons.visibility_outlined
                          : Icons.visibility_off_outlined,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 20),
              DropdownButtonFormField<_OtpMode>(
                value: _mode,
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'Code settings'),
                items: const [
                  DropdownMenuItem(
                    value: _OtpMode.standard,
                    child: Text('Standard'),
                  ),
                  DropdownMenuItem(
                    value: _OtpMode.custom,
                    child: Text('Custom'),
                  ),
                  DropdownMenuItem(value: _OtpMode.steam, child: Text('Steam')),
                ],
                onChanged: _saving
                    ? null
                    : (value) {
                        _mode = value!;
                        _changed();
                      },
              ),
              if (_mode == _OtpMode.custom) ...[
                const SizedBox(height: 16),
                DropdownButtonFormField<int>(
                  value: _digits,
                  decoration: const InputDecoration(labelText: 'Digits'),
                  items: [
                    for (var n = 6; n <= 10; n++)
                      DropdownMenuItem(value: n, child: Text('$n')),
                  ],
                  onChanged: _saving
                      ? null
                      : (value) {
                          _digits = value!;
                          _changed();
                        },
                ),
                const SizedBox(height: 16),
                TextFormField(
                  controller: _period,
                  enabled: !_saving,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: 'Period (seconds)',
                  ),
                  onChanged: (_) => _changed(),
                  validator: (value) {
                    final seconds = int.tryParse(value?.trim() ?? '');
                    return seconds == null || seconds < 1 || seconds > 86400
                        ? 'Enter a period from 1 to 86400 seconds.'
                        : null;
                  },
                ),
                const SizedBox(height: 16),
                DropdownButtonFormField<String>(
                  value: _algorithm,
                  decoration: const InputDecoration(labelText: 'Algorithm'),
                  items: const [
                    DropdownMenuItem(value: 'SHA1', child: Text('SHA-1')),
                    DropdownMenuItem(value: 'SHA256', child: Text('SHA-256')),
                    DropdownMenuItem(value: 'SHA512', child: Text('SHA-512')),
                  ],
                  onChanged: _saving
                      ? null
                      : (value) {
                          _algorithm = value!;
                          _changed();
                        },
                ),
              ],
              if (_mode == _OtpMode.standard)
                const Padding(
                  padding: EdgeInsets.only(top: 12),
                  child: Text('SHA-1 · 6 digits · 30 seconds'),
                ),
              if (_mode == _OtpMode.steam)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Text(
                    'Steam Guard · 5 characters · $_steamPeriod seconds',
                  ),
                ),
              const SizedBox(height: 16),
              OutlinedButton.icon(
                onPressed: _pending ? null : _preview,
                icon: const Icon(Icons.preview_outlined),
                label: Text(
                  _pending && !_saving ? 'Generating preview…' : 'Preview code',
                ),
              ),
              if (_previewCode != null)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Text(
                    _groupCode(_previewCode!.value),
                    textAlign: TextAlign.center,
                    style: passwordTextStyle.copyWith(fontSize: 26),
                  ),
                ),
              if (_previewCode != null)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(
                    'Preview expires in ${_previewCode!.remaining} seconds',
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Text(_error!, style: TextStyle(color: colors.error)),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _pending ? null : () => _preview(save: true),
          child: Text(_saving ? 'Checking…' : 'Save'),
        ),
      ],
    );
  }
}

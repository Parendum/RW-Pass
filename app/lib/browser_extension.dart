enum BrowserExtension {
  rwPass('rw_pass', 'RW Pass'),
  keepassxc('keepassxc', 'KeePassXC-Browser'),
  both('both', 'Both');

  const BrowserExtension(this.id, this.label);
  final String id;
  final String label;
  bool get allowsRwPass => this != keepassxc;
  bool get allowsKeePassxc => this != rwPass;
  static BrowserExtension fromPreference(Object? value) =>
      values.firstWhere((mode) => mode.id == value, orElse: () => rwPass);
}

class BrowserRequestError implements Exception {
  const BrowserRequestError(this.code, this.message);
  final String code;
  final String message;
  @override
  String toString() => message;
}

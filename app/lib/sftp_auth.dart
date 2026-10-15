/// Stable authentication IDs shared with the native SFTP core.
enum SftpAuthMethod {
  password('password', 'Password'),
  privateKey('private_key', 'Private key file'),
  managedKey('managed_key', 'RW Pass public/private key');

  const SftpAuthMethod(this.id, this.label);
  final String id;
  final String label;

  static SftpAuthMethod fromConfig(Map<String, dynamic> config) {
    final saved = config['auth_method'];
    for (final method in values) {
      if (method.id == saved) return method;
    }
    if (saved != null) {
      throw const FormatException('Unknown SSH authentication method.');
    }
    final path = config['private_key_path'];
    return path is String && path.trim().isNotEmpty ? privateKey : password;
  }
}

/// Public connection metadata plus, optionally, the selected session credential.
/// Runtime sandbox paths and inactive credentials are never carried forward.
Map<String, dynamic> sftpConfiguration(
  Map<String, dynamic> source, {
  bool includeSecrets = true,
}) {
  final method = SftpAuthMethod.fromConfig(source);
  return {
    for (final key in [
      'host',
      'port',
      'username',
      'remote_path',
      'host_key_sha256',
      'backup_count',
    ])
      if (source.containsKey(key)) key: source[key],
    'auth_method': method.id,
    if (method == SftpAuthMethod.password &&
        includeSecrets &&
        source['password'] is String)
      'password': source['password'],
    if (method == SftpAuthMethod.privateKey) ...{
      if (source['private_key_path'] is String)
        'private_key_path': source['private_key_path'],
      if (includeSecrets && source['private_key_passphrase'] is String)
        'private_key_passphrase': source['private_key_passphrase'],
    },
  };
}

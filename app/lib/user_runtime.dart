import 'dart:io';

Future<Directory> userRuntimeDirectory([Directory? overrideDirectory]) async {
  final home =
      Platform.environment[Platform.isWindows ? 'LOCALAPPDATA' : 'HOME'];
  if (home == null) throw StateError('Home directory is unavailable.');
  final parent =
      overrideDirectory?.parent ??
      Directory(Platform.isWindows ? '$home/RWPass' : '$home/.rw-pass');
  final directory = overrideDirectory ?? Directory('${parent.path}/runtime');
  for (final folder in [parent, directory]) {
    final type = await FileSystemEntity.type(folder.path, followLinks: false);
    if (type != FileSystemEntityType.notFound &&
        type != FileSystemEntityType.directory) {
      throw StateError('Local socket directory must be a real directory.');
    }
    await folder.create();
    await _protectDirectory(folder);
  }
  return directory;
}

Future<void> _protectDirectory(Directory directory) async {
  if (Platform.isWindows) {
    // Replace the DACL with an explicit current-user-only rule. Do not rely
    // on inherited profile permissions or leave preexisting broad ACEs.
    const script = r"""
$ErrorActionPreference = 'Stop'
$sid = [System.Security.Principal.WindowsIdentity]::GetCurrent().User
$acl = New-Object System.Security.AccessControl.DirectorySecurity
$acl.SetAccessRuleProtection($true, $false)
$acl.SetOwner($sid)
$rule = New-Object System.Security.AccessControl.FileSystemAccessRule($sid, 'FullControl', 'ContainerInherit, ObjectInherit', 'None', 'Allow')
$acl.AddAccessRule($rule)
Set-Acl -LiteralPath $env:RW_PASS_BROWSER_DIRECTORY -AclObject $acl
""";
    final system = Platform.environment['SystemRoot'];
    if (system == null) {
      throw StateError('Windows system directory is unavailable.');
    }
    final result = await Process.run(
      '$system/System32/WindowsPowerShell/v1.0/powershell.exe',
      ['-NoProfile', '-NonInteractive', '-Command', script],
      environment: {'RW_PASS_BROWSER_DIRECTORY': directory.path},
    );
    if (result.exitCode != 0) {
      throw StateError('Cannot protect local connection metadata.');
    }
  } else {
    final result = await Process.run('/bin/chmod', ['700', directory.path]);
    if (result.exitCode != 0) {
      throw StateError('Cannot protect local socket directory.');
    }
  }
}

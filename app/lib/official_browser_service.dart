import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'browser_extension.dart';
import 'core_bridge.dart';
import 'models.dart';
import 'vault_controller.dart';

/// Only the core's safe summaries are exposed to approval widgets.
class BrowserApproval {
  BrowserApproval({
    required this.data,
    required this.groups,
    required this.active,
  });
  final Map<String, dynamic> data;
  final List<VaultGroup> groups;
  final ValueListenable<bool> active;
}

typedef BrowserApprover =
    Future<Map<String, dynamic>?> Function(BrowserApproval approval);

/// Routes already decrypted official-extension requests into the Rust core.
/// Cryptographic pairing, origin matching, credential release and writes remain
/// in Rust. Authenticated login matches go directly to the browser's chooser;
/// this service owns the approval lifetime for pairing, writes and fresh TOTP.
class OfficialBrowserService {
  OfficialBrowserService(
    this.controller, {
    this.requestTimeout = const Duration(seconds: 50),
    this.coreTimeout = const Duration(seconds: 15),
    this.onWriteFailure,
  }) {
    _context = _currentContext;
    controller.addListener(_changed);
  }
  final VaultController controller;
  final Duration requestTimeout;
  final Duration coreTimeout;
  final void Function(String message)? onWriteFailure;
  late (int, int, String?, bool, BrowserExtension) _context;
  int _generation = 0;
  int _serial = 0;
  int? _owner;
  bool _readOnly = false;
  bool get _blocked => _readOnly ? controller.readsBlocked : controller.busy;
  WeakReference<Vault>? _requestingVault;
  ValueNotifier<bool>? _active;
  bool _refreshing = false;
  bool _disposed = false;

  (int, int, String?, bool, BrowserExtension) get _currentContext => (
    controller.sessionRevision,
    controller.browserRevision,
    controller.vault?.path,
    controller.browserEnabled,
    controller.browserExtension,
  );
  bool get _allowed =>
      !_disposed &&
      controller.vault != null &&
      controller.browserEnabled &&
      controller.browserExtension.allowsKeePassxc;

  void _changed() {
    final changed = _context != _currentContext;
    _context = _currentContext;
    if (changed ||
        (_owner != null && _blocked) ||
        (_owner != null &&
            !_refreshing &&
            !identical(_requestingVault?.target, controller.vault))) {
      cancel();
    }
  }

  void cancel() {
    _generation++;
    _active?.value = false;
    _active = null;
    _requestingVault = null;
    if (_owner != null) {
      _owner = null;
      unawaited(
        controller.core
            .call('browser_cancel')
            .timeout(coreTimeout)
            .catchError((Object _) => null),
      );
    }
  }

  Future<Map<String, dynamic>> handle(
    Map<String, dynamic> request, {
    Map<String, dynamic>? association,
    required BrowserApprover approve,
  }) async {
    final readOnly = const {
      'get-databasehash',
      'test-associate',
      'get-logins',
      'get-database-groups',
      'get-totp',
    }.contains(request['action']);
    if (readOnly ? controller.readsBlocked : controller.busy) {
      throw const BrowserRequestError(
        'browser_busy',
        'RW Pass is completing another vault operation. Try again shortly.',
      );
    }
    if (!_allowed) {
      throw const BrowserRequestError(
        'vault_locked',
        'Unlock the vault and enable browser integration first.',
      );
    }
    if (_owner != null) {
      throw const BrowserRequestError(
        'browser_busy',
        'Another browser request is in progress.',
      );
    }
    final owner = ++_serial;
    final generation = _generation;
    final vault = WeakReference(controller.vault!);
    final vaultPath = controller.vault!.path;
    final groups = List<VaultGroup>.unmodifiable(controller.vault!.groups);
    final session = controller.sessionRevision;
    _owner = owner;
    _readOnly = readOnly;
    _requestingVault = vault;
    final active = ValueNotifier(true);
    _active = active;
    final snapshot = Map<String, dynamic>.from(
      jsonDecode(jsonEncode(request)) as Map,
    );
    final identity = association == null
        ? null
        : Map<String, dynamic>.from(association);
    void clearInputs() {
      if (!active.value) {
        snapshot.clear();
        identity?.clear();
      }
    }

    active.addListener(clearInputs);
    bool valid({bool afterRefresh = false}) =>
        _allowed &&
        !_blocked &&
        active.value &&
        generation == _generation &&
        owner == _owner &&
        session == controller.sessionRevision &&
        controller.vault?.path == vaultPath &&
        (afterRefresh || identical(controller.vault, vault.target));
    void requireValid({bool afterRefresh = false}) {
      if (!valid(afterRefresh: afterRefresh)) {
        throw const BrowserRequestError(
          'request_cancelled',
          'The browser request ended. Try again from the browser.',
        );
      }
    }

    Future<dynamic>? completionFuture;
    var mutatingCompletion = false;
    var refreshed = false;
    bool sameVault() =>
        !_disposed &&
        session == controller.sessionRevision &&
        controller.vault?.path == vaultPath &&
        identical(controller.vault, vault.target);
    Future<void> refreshLateWrite(Future<dynamic> pending) async {
      // A Dart timeout cannot interrupt a synchronous Rust write. Wait for it
      // to settle before recovering its state, without reviving the request.
      var saved = false;
      try {
        final completed = await pending;
        saved =
            completed is Map &&
            completed['response'] is Map &&
            completed['response']['success'] != 'false';
      } catch (_) {
        // A failed save may still leave authorized edits dirty in the core.
      }
      if (!sameVault()) return;
      try {
        final updated = await controller.core.call('list').timeout(coreTimeout);
        if (sameVault()) {
          await controller.accept(updated, epoch: session);
          if (saved && updated is Map && updated['dirty'] != true) {
            controller.notifyLocalSave(session: session, path: vaultPath);
          }
        }
      } catch (_) {
        // Late recovery must not replace a newer operation's error or result.
      }
    }

    Future<Map<String, dynamic>> operation() async {
      final result = await controller.core
          .call('browser_request', {
            'request': snapshot,
            if (identity != null) 'association': identity,
          })
          .timeout(coreTimeout);
      requireValid();
      final wrapper = Map<String, dynamic>.from(result as Map);
      if (wrapper['response'] is Map) {
        return Map<String, dynamic>.from(wrapper['response'] as Map);
      }
      if (wrapper['approval'] is! Map) {
        throw const BrowserRequestError(
          'invalid_response',
          'The browser request could not be understood.',
        );
      }
      final metadata = Map<String, dynamic>.from(wrapper['approval'] as Map);
      final token = metadata['token'];
      final kind = metadata['kind'];
      if (token is! String ||
          !['associate', 'save', 'totp', 'create_group'].contains(kind)) {
        throw const BrowserRequestError(
          'unsupported_request',
          'This browser action is unavailable.',
        );
      }
      final decision = await approve(
        BrowserApproval(
          data: Map.unmodifiable(metadata),
          groups: groups,
          active: active,
        ),
      );
      requireValid();
      final approved = decision?['approved'] == true;
      final completion = <String, dynamic>{
        'token': token,
        'approved': approved,
      };
      // Accept only the small, reviewed subset; the immutable request remains
      // bound to the token in Rust, including its association and destination.
      if (approved) {
        if (kind == 'associate' && decision?['name'] is String) {
          completion['name'] = decision!['name'];
        }
        if (kind == 'save') {
          if (decision?['title'] is String) {
            completion['title'] = decision!['title'];
          }
          if (metadata['update'] != true && decision?['group_id'] is String) {
            completion['group_id'] = decision!['group_id'];
          }
        }
      }
      mutatingCompletion =
          approved && ['associate', 'save', 'create_group'].contains(kind);
      completionFuture = controller.core.call('browser_complete', completion);
      final completed = await completionFuture!.timeout(coreTimeout);
      requireValid();
      final response = Map<String, dynamic>.from(
        (completed as Map)['response'] as Map,
      );
      if (mutatingCompletion) {
        // A failed atomic save may leave authorized edits dirty for recovery.
        // Refresh both success and failure without forwarding any vault data.
        _refreshing = true;
        try {
          final updated = await controller.core
              .call('list')
              .timeout(coreTimeout);
          requireValid();
          await controller.accept(updated, epoch: session);
          refreshed = true;
        } finally {
          _refreshing = false;
        }
        requireValid(afterRefresh: true);
        if (response['success'] == 'false') {
          onWriteFailure?.call(
            response['error']?.toString() ??
                'The browser changes could not be saved. Save an encrypted recovery copy from RW Pass.',
          );
        } else {
          controller.notifyLocalSave(session: session, path: vaultPath);
        }
      }
      return response;
    }

    try {
      return await operation().timeout(requestTimeout);
    } on TimeoutException {
      if (_owner == owner && generation == _generation) cancel();
      throw const BrowserRequestError(
        'request_expired',
        'The browser request expired. Try again from the browser.',
      );
    } on CoreException catch (error) {
      if (_owner == owner && generation == _generation) cancel();
      throw BrowserRequestError(error.code, error.message);
    } on BrowserRequestError {
      if (_owner == owner && generation == _generation) cancel();
      rethrow;
    } catch (_) {
      if (_owner == owner && generation == _generation) cancel();
      throw const BrowserRequestError(
        'request_failed',
        'The browser request could not be completed. Try again.',
      );
    } finally {
      final pending = completionFuture;
      if (mutatingCompletion && !refreshed && pending != null) {
        unawaited(refreshLateWrite(pending));
      }
      snapshot.clear();
      identity?.clear();
      active.value = false;
      // Keep notifier alive until the route's exit animation has disposed its
      // listener. It contains no credentials and is reclaimed with the request.
      if (_owner == owner) {
        _owner = null;
        _active = null;
        _requestingVault = null;
      }
    }
  }

  void dispose() {
    if (_disposed) return;
    controller.removeListener(_changed);
    cancel();
    _disposed = true;
  }
}

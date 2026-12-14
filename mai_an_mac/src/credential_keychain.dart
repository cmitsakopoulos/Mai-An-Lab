import 'dart:convert';
import 'dart:ffi';

import 'package:ffi/ffi.dart';

import 'download_credentials.dart';

/// A generic password in the default macOS user keychain. Credential bytes
/// stay in-process, with no command-line arguments or temporary secret files.
class CredentialKeychain implements DownloadCredentialVault {
  CredentialKeychain(this._homeId);

  final String _homeId;
  static const _service = 'org.mai-an.companion.provider';
  static const _notFound = -25300;
  static final _security = DynamicLibrary.open(
    '/System/Library/Frameworks/Security.framework/Security',
  );
  static final _cfRelease =
      DynamicLibrary.open(
        '/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation',
      ).lookupFunction<
        Void Function(Pointer<Void>),
        void Function(Pointer<Void>)
      >('CFRelease');

  static final _defaultKeychain = _security
      .lookupFunction<
        Int32 Function(Pointer<Pointer<Void>>),
        int Function(Pointer<Pointer<Void>>)
      >('SecKeychainCopyDefault');
  static final _find = _security.lookupFunction<_FindC, _FindDart>(
    'SecKeychainFindGenericPassword',
  );
  static final _add = _security.lookupFunction<_AddC, _AddDart>(
    'SecKeychainAddGenericPassword',
  );
  static final _update = _security
      .lookupFunction<
        Int32 Function(Pointer<Void>, Pointer<Void>, Uint32, Pointer<Void>),
        int Function(Pointer<Void>, Pointer<Void>, int, Pointer<Void>)
      >('SecKeychainItemModifyAttributesAndData');
  static final _delete = _security
      .lookupFunction<
        Int32 Function(Pointer<Void>),
        int Function(Pointer<Void>)
      >('SecKeychainItemDelete');
  static final _freeContent = _security
      .lookupFunction<
        Int32 Function(Pointer<Void>, Pointer<Void>),
        int Function(Pointer<Void>, Pointer<Void>)
      >('SecKeychainItemFreeContent');

  T _withAccount<T>(
    String source,
    T Function(Arena, Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>) operation,
  ) => using((arena) {
    final keychain = arena<Pointer<Void>>();
    _check(_defaultKeychain(keychain));
    try {
      return operation(
        arena,
        keychain.value,
        _service.toNativeUtf8(allocator: arena),
        '$_homeId:$source'.toNativeUtf8(allocator: arena),
      );
    } finally {
      _cfRelease(keychain.value);
    }
  });

  void _check(int status) {
    if (status != 0) throw StateError('Provider keychain failed ($status)');
  }

  @override
  String? read(String source) => _withAccount(source, (
    arena,
    keychain,
    service,
    account,
  ) {
    final length = arena<Uint32>(), data = arena<Pointer<Void>>();
    final status = _find(
      keychain,
      service.length,
      service,
      account.length,
      account,
      length,
      data,
      nullptr,
    );
    if (status == _notFound) return null;
    _check(status);
    try {
      return utf8.decode(data.value.cast<Uint8>().asTypedList(length.value));
    } finally {
      _freeContent(nullptr, data.value);
    }
  });

  @override
  void delete(String source) =>
      _withAccount(source, (arena, keychain, service, account) {
        final item = arena<Pointer<Void>>();
        final status = _find(
          keychain,
          service.length,
          service,
          account.length,
          account,
          nullptr,
          nullptr,
          item,
        );
        if (status == _notFound) return;
        _check(status);
        try {
          _check(_delete(item.value));
        } finally {
          _cfRelease(item.value);
        }
      });

  @override
  void write(String source, String value) =>
      _withAccount(source, (arena, keychain, service, account) {
        final item = arena<Pointer<Void>>();
        final data = value.toNativeUtf8(allocator: arena);
        final status = _find(
          keychain,
          service.length,
          service,
          account.length,
          account,
          nullptr,
          nullptr,
          item,
        );
        if (status == _notFound) {
          _check(
            _add(
              keychain,
              service.length,
              service,
              account.length,
              account,
              data.length,
              data.cast(),
              nullptr,
            ),
          );
        } else {
          _check(status);
          try {
            _check(_update(item.value, nullptr, data.length, data.cast()));
          } finally {
            _cfRelease(item.value);
          }
        }
      });
}

typedef _FindC =
    Int32 Function(
      Pointer<Void>,
      Uint32,
      Pointer<Utf8>,
      Uint32,
      Pointer<Utf8>,
      Pointer<Uint32>,
      Pointer<Pointer<Void>>,
      Pointer<Pointer<Void>>,
    );
typedef _FindDart =
    int Function(
      Pointer<Void>,
      int,
      Pointer<Utf8>,
      int,
      Pointer<Utf8>,
      Pointer<Uint32>,
      Pointer<Pointer<Void>>,
      Pointer<Pointer<Void>>,
    );
typedef _AddC =
    Int32 Function(
      Pointer<Void>,
      Uint32,
      Pointer<Utf8>,
      Uint32,
      Pointer<Utf8>,
      Uint32,
      Pointer<Void>,
      Pointer<Pointer<Void>>,
    );
typedef _AddDart =
    int Function(
      Pointer<Void>,
      int,
      Pointer<Utf8>,
      int,
      Pointer<Utf8>,
      int,
      Pointer<Void>,
      Pointer<Pointer<Void>>,
    );

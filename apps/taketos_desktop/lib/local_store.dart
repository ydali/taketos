import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

abstract class WorkspaceStore {
  Future<Map<String, dynamic>> load();
  Future<void> save(Map<String, Object?> state);
}

class WindowsWorkspaceStore implements WorkspaceStore {
  WindowsWorkspaceStore({Future<Directory> Function()? directory})
    : _getDirectory = directory ?? getApplicationSupportDirectory;
  final Future<Directory> Function() _getDirectory;
  Future<void> _pending = Future.value();
  Future<Directory> get _directory => _getDirectory();

  @override
  Future<Map<String, dynamic>> load() async {
    final file = File(p.join((await _directory).path, 'workspace.json'));
    if (!await file.exists()) return {};
    final data = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
    for (final item in (data['connections'] as List<dynamic>? ?? const [])) {
      final connection = item as Map<String, dynamic>;
      final secret = connection['secret'] as String?;
      if (secret == null) continue;
      try {
        connection['credentials'] = jsonDecode(
          utf8.decode(
            _WindowsProtection.instance.transform(
              base64Decode(secret),
              encrypt: false,
            ),
          ),
        );
      } on FileSystemException {
        // A different Windows user or machine must enter credentials again.
      }
    }
    return data;
  }

  @override
  Future<void> save(Map<String, Object?> state) {
    final write = _pending.then((_) async {
      final stateCopy = Map<String, Object?>.of(state);
      stateCopy['connections'] =
          (state['connections'] as List<Map<String, Object?>>).map((item) {
            final connection = Map<String, Object?>.of(item);
            final credentials = connection.remove('credentials');
            if (credentials != null) {
              connection['secret'] = base64Encode(
                _WindowsProtection.instance.transform(
                  utf8.encode(jsonEncode(credentials)),
                  encrypt: true,
                ),
              );
            }
            return connection;
          }).toList();
      final directory = await _directory;
      await directory.create(recursive: true);
      final target = p.join(directory.path, 'workspace.json');
      final temporary = File('$target.$pid.tmp');
      await temporary.writeAsString(jsonEncode(stateCopy), flush: true);
      await temporary.rename(target);
    });
    _pending = write.catchError((Object _) {});
    return write;
  }
}

final class _Blob extends Struct {
  @Uint32()
  external int length;
  external Pointer<Uint8> bytes;
}

typedef _ProtectNative = Int32 Function(
  Pointer<_Blob>,
  Pointer<Utf16>,
  Pointer<_Blob>,
  Pointer<Void>,
  Pointer<Void>,
  Uint32,
  Pointer<_Blob>,
);
typedef _UnprotectNative = Int32 Function(
  Pointer<_Blob>,
  Pointer<Pointer<Utf16>>,
  Pointer<_Blob>,
  Pointer<Void>,
  Pointer<Void>,
  Uint32,
  Pointer<_Blob>,
);

class _WindowsProtection {
  _WindowsProtection._();
  static final instance = _WindowsProtection._();
  final _crypto = DynamicLibrary.open('crypt32.dll');
  final _kernel = DynamicLibrary.open('kernel32.dll');
  late final _protect = _crypto
      .lookupFunction<
        _ProtectNative,
        int Function(
          Pointer<_Blob>,
          Pointer<Utf16>,
          Pointer<_Blob>,
          Pointer<Void>,
          Pointer<Void>,
          int,
          Pointer<_Blob>,
        )
      >('CryptProtectData');
  late final _unprotect = _crypto
      .lookupFunction<
        _UnprotectNative,
        int Function(
          Pointer<_Blob>,
          Pointer<Pointer<Utf16>>,
          Pointer<_Blob>,
          Pointer<Void>,
          Pointer<Void>,
          int,
          Pointer<_Blob>,
        )
      >('CryptUnprotectData');
  late final _free = _kernel
      .lookupFunction<
        Pointer<Void> Function(Pointer<Void>),
        Pointer<Void> Function(Pointer<Void>)
      >('LocalFree');
  late final _lastError = _kernel
      .lookupFunction<Uint32 Function(), int Function()>('GetLastError');

  Uint8List transform(List<int> value, {required bool encrypt}) {
    return using((arena) {
      final input = arena<_Blob>();
      final output = arena<_Blob>();
      final buffer = arena<Uint8>(value.length);
      buffer.asTypedList(value.length).setAll(0, value);
      input.ref
        ..length = value.length
        ..bytes = buffer;

      const noUi = 1;
      final ok = encrypt
          ? _protect(input, nullptr, nullptr, nullptr, nullptr, noUi, output)
          : _unprotect(input, nullptr, nullptr, nullptr, nullptr, noUi, output);
      if (ok == 0) {
        throw FileSystemException(
          'Windows credential storage failed',
          null,
          OSError('DPAPI', _lastError()),
        );
      }
      try {
        return Uint8List.fromList(
          output.ref.bytes.asTypedList(output.ref.length),
        );
      } finally {
        _free(output.ref.bytes.cast());
      }
    });
  }
}

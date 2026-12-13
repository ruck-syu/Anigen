import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:path_provider/path_provider.dart';

class MacOSAniListSession {
  MacOSAniListSession({this.supportDirectory = getApplicationSupportDirectory});

  final Future<Directory> Function() supportDirectory;

  static final _chmod = DynamicLibrary.process()
      .lookupFunction<
        Int32 Function(Pointer<Utf8>, Uint16),
        int Function(Pointer<Utf8>, int)
      >('chmod');

  void _restrict(String path, int mode) {
    final nativePath = path.toNativeUtf8();
    try {
      if (_chmod(nativePath, mode) != 0) {
        throw const FileSystemException('Cannot secure AniList sign-in');
      }
    } finally {
      malloc.free(nativePath);
    }
  }

  Future<File> _file() async {
    final support = await supportDirectory();
    return File('${support.path}/Anigen/Account/anilist.json');
  }

  Future<({String token, int? expires})?> read() async {
    final file = await _file();
    if (!await file.exists()) return null;
    try {
      final data = jsonDecode(await file.readAsString());
      if (data case {
        'token': String token,
        'expires': int? expires,
      } when token.isNotEmpty) {
        return (token: token, expires: expires);
      }
    } on FormatException {
      return null;
    }
    return null;
  }

  Future<void> save(String token, DateTime? expiresAt) async {
    final file = await _file();
    await file.parent.create(recursive: true);
    _restrict(file.parent.path, 0x1c0);
    final staging = await file.parent.createTemp('session-');
    try {
      final temporary = await File(
        '${staging.path}/anilist.json',
      ).create(exclusive: true);
      _restrict(temporary.path, 0x180);
      await temporary.writeAsString(
        jsonEncode({
          'token': token,
          'expires': expiresAt?.millisecondsSinceEpoch,
        }),
        flush: true,
      );
      await temporary.rename(file.path);
    } finally {
      await staging.delete(recursive: true);
    }
  }

  Future<void> clear() async {
    final file = await _file();
    if (await file.exists()) await file.delete();
  }
}

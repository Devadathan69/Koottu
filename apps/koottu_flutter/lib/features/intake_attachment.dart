import 'package:file_picker/file_picker.dart';
import '../core/session.dart';

Future<String?> attachOrderFile(Session api) async {
  final epoch = api.generation;
  final result = await FilePicker.pickFiles(
    type: FileType.custom,
    allowedExtensions: ['png', 'jpg', 'jpeg', 'pdf'],
    withData: true,
  );
  if (result == null || api.generation != epoch) return null;
  final file = result.files.single;
  final bytes = file.bytes;
  if (bytes == null || bytes.length > 5 * 1024 * 1024) {
    throw const ApiIssue('invalid_media', 422);
  }
  final mime = switch (file.extension?.toLowerCase()) {
    'png' => 'image/png',
    'pdf' => 'application/pdf',
    _ => 'image/jpeg',
  };
  final uploaded = await api.upload(bytes, mime);
  return uploaded['id'] as String;
}

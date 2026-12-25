import 'package:dio/dio.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/theme/app_theme.dart';
import '../../core/network/api_client.dart';
import '../../core/network/api_exception.dart';
import '../../l10n/gen/app_localizations.dart';
import 'confirm.dart';

/// Photos attached to one org record (GET/POST/PATCH/DELETE /v1/attachments). Upload is the kit media flow:
/// presigned PUT straight to object storage, then the attachment links media → record. Needs the network.
class AttachmentsRepository {
  AttachmentsRepository(this._dio);
  final Dio _dio;

  Future<List<Map<String, dynamic>>> list(String entity, String id) async {
    try {
      final r = await _dio.get<Map<String, dynamic>>(
        '/v1/attachments',
        queryParameters: {'entity': entity, 'entity_id': id},
      );
      return [for (final x in (r.data!['items'] as List? ?? const [])) (x as Map).cast<String, dynamic>()];
    } catch (e) {
      throw ApiException.from(e);
    }
  }

  Future<void> addPhoto(String entity, String id, PlatformFile f, {void Function(double)? onProgress}) async {
    try {
      final type = switch (f.extension?.toLowerCase()) {
        'png' => 'image/png',
        'webp' => 'image/webp',
        'heic' => 'image/heic',
        _ => 'image/jpeg',
      };
      final init = await _dio.post<Map<String, dynamic>>(
        '/v1/media/uploads',
        data: {'filename': f.name, 'content_type': type, 'size': f.size},
      );
      final body = init.data!;
      await Dio().put<void>(
        // plain Dio: no Authorization header (would break the storage signature)
        body['upload_url'] as String,
        data: f.bytes ?? f.readStream,
        options: Options(headers: {'Content-Type': type, Headers.contentLengthHeader: f.size}),
        onSendProgress: (s, t) => onProgress?.call(t > 0 ? s / t : 0),
      );
      await _dio.post<void>('/v1/media/${body['id']}/complete');
      await _dio.post<void>('/v1/attachments', data: {'entity': entity, 'entity_id': id, 'media_id': body['id']});
    } catch (e) {
      throw ApiException.from(e);
    }
  }

  Future<void> caption(String attachmentId, String text) async {
    try {
      await _dio.patch<void>('/v1/attachments/$attachmentId', data: {'caption': text});
    } catch (e) {
      throw ApiException.from(e);
    }
  }

  Future<void> remove(String attachmentId) async {
    try {
      await _dio.delete<void>('/v1/attachments/$attachmentId');
    } catch (e) {
      throw ApiException.from(e);
    }
  }
}

final attachmentsRepositoryProvider = Provider((ref) => AttachmentsRepository(ref.watch(dioProvider)));

/// A row of photo thumbnails with "Add photo". [canAdd]/[canRemove] come from the record's module rights.
class PhotoStrip extends ConsumerStatefulWidget {
  const PhotoStrip({
    super.key,
    required this.entity,
    required this.entityId,
    this.canAdd = false,
    this.canRemove = false,
  });
  final String entity, entityId;
  final bool canAdd, canRemove;

  @override
  ConsumerState<PhotoStrip> createState() => _PhotoStripState();
}

class _PhotoStripState extends ConsumerState<PhotoStrip> {
  List<Map<String, dynamic>>? _items;
  String? _error;
  double? _progress;

  AttachmentsRepository get _repo => ref.read(attachmentsRepositoryProvider);

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final items = await _repo.list(widget.entity, widget.entityId);
      if (mounted) {
        setState(() {
          _items = items;
          _error = null;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _error = ApiException.from(e).message);
    }
  }

  Future<void> _add() async {
    final res = await FilePicker.platform.pickFiles(type: FileType.image, withData: false, withReadStream: true);
    final f = res?.files.single;
    if (f == null) return;
    setState(() => _progress = 0);
    try {
      await _repo.addPhoto(
        widget.entity,
        widget.entityId,
        f,
        onProgress: (p) => mounted ? setState(() => _progress = p) : null,
      );
      await _load();
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(ApiException.from(e).message)));
    } finally {
      if (mounted) setState(() => _progress = null);
    }
  }

  Future<void> _caption(Map<String, dynamic> a) async {
    final l = AppLocalizations.of(context);
    final text = TextEditingController(text: a['caption'] as String? ?? '');
    final ok = await showDialog<bool>(
      context: context,
      builder: (dc) => AlertDialog(
        title: Text(l.photoCaption),
        scrollable: true,
        content: TextField(
          key: const Key('photo-caption'),
          controller: text,
          autofocus: true,
          maxLength: 200,
          decoration: InputDecoration(labelText: l.photoCaption),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(dc).pop(false), child: Text(l.cancel)),
          FilledButton(
            key: const Key('photo-caption-save'),
            onPressed: () => Navigator.of(dc).pop(true),
            child: Text(l.save),
          ),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await _repo.caption(a['id'] as String, text.text.trim());
      await _load();
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(ApiException.from(e).message)));
    }
  }

  Future<void> _remove(Map<String, dynamic> a) async {
    if (!await confirmDelete(context) || !mounted) return;
    try {
      await _repo.remove(a['id'] as String);
      await _load();
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(ApiException.from(e).message)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final items = _items ?? const [];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(child: Text(l.photos, style: Theme.of(context).textTheme.titleMedium)),
            if (widget.canAdd)
              TextButton.icon(
                key: const Key('photo-add'),
                onPressed: _progress == null ? _add : null,
                icon: const Icon(Icons.add_a_photo_outlined),
                label: Text(l.addPhoto),
              ),
          ],
        ),
        if (_progress != null) LinearProgressIndicator(value: _progress),
        if (_error != null) Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
        if (_items != null && items.isEmpty) Text(l.noPhotos, style: Theme.of(context).textTheme.bodySmall),
        if (items.isNotEmpty)
          SizedBox(
            height: 96,
            child: ListView(
              scrollDirection: Axis.horizontal,
              children: [
                for (final a in items)
                  Padding(
                    padding: const EdgeInsets.only(right: Tokens.sm),
                    child: Stack(
                      children: [
                        ClipRRect(
                          borderRadius: BorderRadius.circular(8),
                          child: SizedBox.square(
                            dimension: 96,
                            child: a['url'] is String
                                ? Image.network(
                                    a['url'] as String,
                                    fit: BoxFit.cover,
                                    semanticLabel: '${a['caption'] ?? ''}'.isEmpty ? a['name'] as String? : a['caption'] as String,
                                    errorBuilder: (_, _, _) => const Icon(Icons.image_outlined),
                                  )
                                : const Icon(Icons.image_outlined),
                          ),
                        ),
                        if ('${a['caption'] ?? ''}'.isNotEmpty)
                          Positioned(
                            left: 0,
                            right: 0,
                            bottom: 0,
                            child: ColoredBox(
                              color: Theme.of(context).colorScheme.surfaceContainerHighest.withValues(alpha: 0.9),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(horizontal: Tokens.xs),
                                child: Text(
                                  '${a['caption']}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: Theme.of(context).textTheme.labelSmall,
                                ),
                              ),
                            ),
                          ),
                        if (widget.canRemove)
                          Positioned(
                            right: 0,
                            top: 0,
                            child: Material(
                              color: Theme.of(context).colorScheme.surfaceContainerHighest.withValues(alpha: 0.9),
                              shape: const CircleBorder(),
                              child: EditDeleteMenu(
                                key: Key('photo-menu-${a['id']}'),
                                onEdit: () => _caption(a),
                                onDelete: () => _remove(a),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
      ],
    );
  }
}

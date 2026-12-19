/// The single public entry point of the timeline preview module (interface v1).
///
/// Everything a host needs is exported from this file. Internal helpers are
/// not part of the public surface.
library;

export '../../../services/timeline_preview/timeline_preview_contract.dart';
export '../../../services/timeline_preview/timeline_preview_source.dart'
    show createTimelineSource;
export '../../../services/timeline_preview/chapter_timeline.dart'
    show createChapterLoader;
export '../../../services/timeline_preview/trickplay_timeline.dart'
    show
        TrickplayMetadata,
        TrickplayTile,
        TrickplayTileMapper,
        TimelinePixelRect,
        createTrickplayLoader,
        cropTimelineImage;
export 'timeline_preview_layer.dart' show TimelinePreviewLayer;

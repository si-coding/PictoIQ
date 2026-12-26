import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'package:pictoiq_mobile/features/photos/best_moments/moment_selection.dart';
import 'package:pictoiq_mobile/features/photos/clutter/clutter_classifier.dart'
    show ClutterBlur, ClutterKind;
import 'package:pictoiq_mobile/features/videos/duplicates/video_duplicates.dart'
    show VideoKeep;
import 'package:pictoiq_mobile/shared/similarity_grouping.dart' show ContentFilter, DocumentMode, MatchLevel, TimeMode;

enum ReelTitleStyle { clean, bold, elegant }

/// Best shot: how many photos of a similar group can be kept.
enum BestShotSelection {
  /// Exactly one photo is kept; choosing another replaces the choice.
  single,

  /// The user can keep several photos of a group (tap each one to add or
  /// remove it).
  multiple,
}

/// Preferences that outlive one run of the app.
class AppSettings {
  const AppSettings({
    this.manualSelectionOnly = false,
    this.bestShotSelection = BestShotSelection.multiple,
    this.useFaceSignals = true,
    this.groupSessions = false,
    this.matchLevel = MatchLevel.balanced,
    this.splitByPeople = true,
    this.shotSamePeople = true,
    this.showEvents = true,
    this.timeMode = TimeMode.off,
    this.documentMode = DocumentMode.leaveOut,
    this.contentFilter = ContentFilter.peopleOnly,
    this.momentWindow = MomentWindow.activity,
    this.momentCount = 2,
    this.momentVariety = MomentVariety.balanced,
    this.momentPeople = MatchLevel.balanced,
    this.shotPeople = MatchLevel.balanced,
    this.momentExpression = MomentExpression.balanced,
    this.momentSeparateTypes = true,
    this.momentSoftPhotos = true,
    this.momentShowScenes = false,
    this.momentPlace = MomentPlace.off,
    this.clutterOff = const {},
    this.clutterBlur = ClutterBlur.balanced,
    this.videoKeep = VideoKeep.oldest,
    this.reelSecondsPerPhoto = 3,
    this.reelTransitionMillis = 400,
    this.reelTitleStyle = ReelTitleStyle.clean,
  });

  /// When true, PictoIQ never picks a similar photo to keep: the user marks
  /// the ones to keep, and nothing is selected for deletion until they do.
  final bool manualSelectionOnly;

  /// Best shot: keep a single photo per group or (the default) several, or let the user
  /// keep several.
  final BestShotSelection bestShotSelection;

  /// Whether face and eye detection feed the best-shot ranking. Turning it off
  /// makes scans faster and ranks on sharpness, lighting and resolution only.
  final bool useFaceSignals;
  /// When true, similar-photo scans also group photos of the same scene taken
  /// up to ten minutes apart, so a photo session is reviewed as one group.
  final bool groupSessions;

  /// How readily similar-photo scans group pictures.
  final MatchLevel matchLevel;

  /// Keep photos with clearly different numbers of people in separate groups.
  final bool splitByPeople;

  /// Best shots: group photos only when there is evidence they show the same
  /// people, never on a matching background alone.
  final bool shotSamePeople;

  /// Show event headings (by camera time or a date in the file name) above
  /// the groups in the results.
  final bool showEvents;

  /// How capture time takes part in grouping. The default only uses reliable
  /// camera times as a hint; file dates are never trusted, because copied
  /// files carry misleading ones.
  final TimeMode timeMode;

  /// What to do with pages of text and similar document images.
  final DocumentMode documentMode;

  /// Whether results may contain only people and scenery photos.
  final ContentFilter contentFilter;

  /// Best moments: how far apart in time the photos of one moment may be.
  final MomentWindow momentWindow;

  /// Best moments: how many photos are shown for each moment (1 to 3).
  final int momentCount;

  /// Best moments: how different the shown photos should be from each other.
  final MomentVariety momentVariety;

  /// Best moments: how closely the people (by clothing colour) must match.
  final MatchLevel momentPeople;

  /// Best shots: how closely clothing must match to count as the same person.
  final MatchLevel shotPeople;

  /// Best moments: whether smiles count more or less.
  final MomentExpression momentExpression;

  /// Best moments: keep single, couple and group photos in separate moments.
  final bool momentSeparateTypes;

  /// Best moments: accept a photo whose main person is a little soft.
  final bool momentSoftPhotos;

  /// Best moments: also list moments with no people in them (objects,
  /// rooms, screenshots). Off by default: they are mostly clutter.
  final bool momentShowScenes;

  /// Best moments: keep photos taken in different places apart.
  final MomentPlace momentPlace;

  /// Clutter: the kinds of clutter that are not looked for. Empty means all.
  final Set<ClutterKind> clutterOff;

  /// Clutter: how soft a photo must be to count as blurry.
  final ClutterBlur clutterBlur;

  /// Exact duplicate videos: which video of a set is kept by default.
  final VideoKeep videoKeep;

  /// How long each photo remains in the generated reel.
  final int reelSecondsPerPhoto;

  /// Crossfade duration between photos; zero disables transitions.
  final int reelTransitionMillis;

  /// Default style for an optional title on the first reel photo.
  final ReelTitleStyle reelTitleStyle;

  AppSettings copyWith({
    bool? manualSelectionOnly,
    BestShotSelection? bestShotSelection,
    bool? useFaceSignals,
    bool? groupSessions,
    MatchLevel? matchLevel,
    bool? splitByPeople,
    bool? shotSamePeople,
    bool? showEvents,
    TimeMode? timeMode,
    DocumentMode? documentMode,
    ContentFilter? contentFilter,
    MomentWindow? momentWindow,
    int? momentCount,
    MomentVariety? momentVariety,
    MatchLevel? momentPeople,
    MatchLevel? shotPeople,
    MomentExpression? momentExpression,
    bool? momentSeparateTypes,
    bool? momentSoftPhotos,
    bool? momentShowScenes,
    MomentPlace? momentPlace,
    Set<ClutterKind>? clutterOff,
    ClutterBlur? clutterBlur,
    VideoKeep? videoKeep,
    int? reelSecondsPerPhoto,
    int? reelTransitionMillis,
    ReelTitleStyle? reelTitleStyle,
  }) => AppSettings(
    manualSelectionOnly: manualSelectionOnly ?? this.manualSelectionOnly,
    bestShotSelection: bestShotSelection ?? this.bestShotSelection,
    useFaceSignals: useFaceSignals ?? this.useFaceSignals,
    groupSessions: groupSessions ?? this.groupSessions,
    matchLevel: matchLevel ?? this.matchLevel,
    splitByPeople: splitByPeople ?? this.splitByPeople,
    shotSamePeople: shotSamePeople ?? this.shotSamePeople,
    showEvents: showEvents ?? this.showEvents,
    timeMode: timeMode ?? this.timeMode,
    documentMode: documentMode ?? this.documentMode,
    contentFilter: contentFilter ?? this.contentFilter,
    momentWindow: momentWindow ?? this.momentWindow,
    momentCount: momentCount ?? this.momentCount,
    momentVariety: momentVariety ?? this.momentVariety,
    momentPeople: momentPeople ?? this.momentPeople,
    shotPeople: shotPeople ?? this.shotPeople,
    momentExpression: momentExpression ?? this.momentExpression,
    momentSeparateTypes: momentSeparateTypes ?? this.momentSeparateTypes,
    momentSoftPhotos: momentSoftPhotos ?? this.momentSoftPhotos,
    momentShowScenes: momentShowScenes ?? this.momentShowScenes,
    momentPlace: momentPlace ?? this.momentPlace,
    clutterOff: clutterOff ?? this.clutterOff,
    clutterBlur: clutterBlur ?? this.clutterBlur,
    videoKeep: videoKeep ?? this.videoKeep,
    reelSecondsPerPhoto: reelSecondsPerPhoto ?? this.reelSecondsPerPhoto,
    reelTransitionMillis: reelTransitionMillis ?? this.reelTransitionMillis,
    reelTitleStyle: reelTitleStyle ?? this.reelTitleStyle,
  );

  Map<String, Object?> toJson() => {
    'manualSelectionOnly': manualSelectionOnly,
    'bestShotSelection': bestShotSelection.name,
    'useFaceSignals': useFaceSignals,
    'groupSessions': groupSessions,
    'matchLevel': matchLevel.name,
    'splitByPeople': splitByPeople,
    'shotSamePeople': shotSamePeople,
    'showEvents': showEvents,
    'timeMode': timeMode.name,
    'documentMode': documentMode.name,
    'contentFilter': contentFilter.name,
    'contentFilterVersion': _contentFilterVersion,
    'momentWindow': momentWindow.name,
    'momentCount': momentCount,
    'momentVariety': momentVariety.name,
    'momentPeople': momentPeople.name,
    'shotPeople': shotPeople.name,
    'momentExpression': momentExpression.name,
    'momentSeparateTypes': momentSeparateTypes,
    'momentSoftPhotos': momentSoftPhotos,
    'momentShowScenes': momentShowScenes,
    'momentPlace': momentPlace.name,
    'clutterOff': [for (final kind in clutterOff) kind.name]..sort(),
    'clutterBlur': clutterBlur.name,
    'videoKeep': videoKeep.name,
    'reelSecondsPerPhoto': reelSecondsPerPhoto,
    'reelTransitionMillis': reelTransitionMillis,
    'reelTitleStyle': reelTitleStyle.name,
  };

  /// Unknown or wrongly typed fields fall back to their defaults.
  factory AppSettings.fromJson(Map<String, Object?> json) {
    const defaults = AppSettings();
    final manual = json['manualSelectionOnly'];
    final selection = json['bestShotSelection'];
    final faces = json['useFaceSignals'];
    final sessions = json['groupSessions'];
    final level = json['matchLevel'];
    final people = json['splitByPeople'];
    final samePeople = json['shotSamePeople'];
    final events = json['showEvents'];
    final time = json['timeMode'];
    final documents = json['documentMode'];
    final content = json['contentFilter'];
    final contentVersion = json['contentFilterVersion'];
    final window = json['momentWindow'];
    final count = json['momentCount'];
    final variety = json['momentVariety'];
    final momentPeople = json['momentPeople'];
    final shotPeople = json['shotPeople'];
    final expression = json['momentExpression'];
    final separateTypes = json['momentSeparateTypes'];
    final softPhotos = json['momentSoftPhotos'];
    final showScenes = json['momentShowScenes'];
    final place = json['momentPlace'];
    final off = json['clutterOff'];
    final blur = json['clutterBlur'];
    final keep = json['videoKeep'];
    final reelSeconds = json['reelSecondsPerPhoto'];
    final reelTransition = json['reelTransitionMillis'];
    final reelStyle = json['reelTitleStyle'];
    return AppSettings(
      manualSelectionOnly: manual is bool
          ? manual
          : defaults.manualSelectionOnly,
      bestShotSelection: BestShotSelection.values.firstWhere(
        (value) => value.name == selection,
        orElse: () => defaults.bestShotSelection,
      ),
      useFaceSignals: faces is bool ? faces : defaults.useFaceSignals,
      groupSessions: sessions is bool ? sessions : defaults.groupSessions,
      matchLevel: MatchLevel.values.firstWhere(
        (value) => value.name == level,
        orElse: () => defaults.matchLevel,
      ),
      splitByPeople: people is bool ? people : defaults.splitByPeople,
      shotSamePeople: samePeople is bool
          ? samePeople
          : defaults.shotSamePeople,
      showEvents: events is bool ? events : defaults.showEvents,
      timeMode: TimeMode.values.firstWhere(
        (value) => value.name == time,
        orElse: () => defaults.timeMode,
      ),
      // "All photos" saved before the people-first update was the old default
      // and not a choice, so it moves to the new default once. Chosen again
      // afterwards, it is kept.
      contentFilter: content == ContentFilter.everything.name &&
              contentVersion != _contentFilterVersion
          ? defaults.contentFilter
          : ContentFilter.values.firstWhere(
              (value) => value.name == content,
              orElse: () => defaults.contentFilter,
            ),
      documentMode: DocumentMode.values.firstWhere(
        (value) => value.name == documents,
        orElse: () => defaults.documentMode,
      ),
      momentWindow: MomentWindow.values.firstWhere(
        (value) => value.name == window,
        orElse: () => defaults.momentWindow,
      ),
      momentCount: count is int && count >= 1 && count <= 3
          ? count
          : defaults.momentCount,
      momentVariety: MomentVariety.values.firstWhere(
        (value) => value.name == variety,
        orElse: () => defaults.momentVariety,
      ),
      momentPeople: MatchLevel.values.firstWhere(
        (value) => value.name == momentPeople,
        orElse: () => defaults.momentPeople,
      ),
      shotPeople: MatchLevel.values.firstWhere(
        (value) => value.name == shotPeople,
        orElse: () => defaults.shotPeople,
      ),
      momentExpression: MomentExpression.values.firstWhere(
        (value) => value.name == expression,
        orElse: () => defaults.momentExpression,
      ),
      momentSeparateTypes: separateTypes is bool
          ? separateTypes
          : defaults.momentSeparateTypes,
      momentSoftPhotos: softPhotos is bool
          ? softPhotos
          : defaults.momentSoftPhotos,
      momentShowScenes: showScenes is bool
          ? showScenes
          : defaults.momentShowScenes,
      momentPlace: MomentPlace.values.firstWhere(
        (value) => value.name == place,
        orElse: () => defaults.momentPlace,
      ),
      clutterOff: off is List
          ? {
              for (final kind in ClutterKind.values)
                if (off.contains(kind.name)) kind,
            }
          : defaults.clutterOff,
      clutterBlur: ClutterBlur.values.firstWhere(
        (value) => value.name == blur,
        orElse: () => defaults.clutterBlur,
      ),
      videoKeep: VideoKeep.values.firstWhere(
        (value) => value.name == keep,
        orElse: () => defaults.videoKeep,
      ),
      reelSecondsPerPhoto:
          reelSeconds is int && reelSeconds >= 2 && reelSeconds <= 6
          ? reelSeconds
          : defaults.reelSecondsPerPhoto,
      reelTransitionMillis:
          reelTransition is int &&
              [0, 250, 400, 500, 750, 1000].contains(reelTransition)
          ? reelTransition
          : defaults.reelTransitionMillis,
      reelTitleStyle: ReelTitleStyle.values.firstWhere(
        (value) => value.name == reelStyle,
        orElse: () => defaults.reelTitleStyle,
      ),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is AppSettings &&
      other.manualSelectionOnly == manualSelectionOnly &&
      other.bestShotSelection == bestShotSelection &&
      other.useFaceSignals == useFaceSignals &&
      other.groupSessions == groupSessions &&
      other.matchLevel == matchLevel &&
      other.splitByPeople == splitByPeople &&
      other.shotSamePeople == shotSamePeople &&
      other.showEvents == showEvents &&
      other.timeMode == timeMode &&
      other.documentMode == documentMode &&
      other.contentFilter == contentFilter &&
      other.momentWindow == momentWindow &&
      other.momentCount == momentCount &&
      other.momentVariety == momentVariety &&
      other.momentPeople == momentPeople &&
      other.shotPeople == shotPeople &&
      other.momentExpression == momentExpression &&
      other.momentSeparateTypes == momentSeparateTypes &&
      other.momentSoftPhotos == momentSoftPhotos &&
      other.momentShowScenes == momentShowScenes &&
      other.momentPlace == momentPlace &&
      other.clutterOff.length == clutterOff.length &&
      other.clutterOff.containsAll(clutterOff) &&
      other.clutterBlur == clutterBlur &&
      other.videoKeep == videoKeep &&
      other.reelSecondsPerPhoto == reelSecondsPerPhoto &&
      other.reelTransitionMillis == reelTransitionMillis &&
      other.reelTitleStyle == reelTitleStyle;

  @override
  int get hashCode => Object.hashAll([
    manualSelectionOnly,
    bestShotSelection,
    useFaceSignals,
    groupSessions,
    matchLevel,
    splitByPeople,
    shotSamePeople,
    showEvents,
    timeMode,
    documentMode,
    contentFilter,
    momentWindow,
    momentCount,
    momentVariety,
    momentPeople,
    shotPeople,
    momentExpression,
    momentSeparateTypes,
    momentSoftPhotos,
    momentShowScenes,
    momentPlace,
    Object.hashAll([for (final kind in clutterOff) kind.index]..sort()),
    clutterBlur,
    videoKeep,
    reelSecondsPerPhoto,
    reelTransitionMillis,
    reelTitleStyle,
  ]);
}

/// Keeps [AppSettings] in a small JSON file in the app's private storage.
class SettingsStore {
  SettingsStore({Future<Directory> Function()? directory})
    : _directory = directory ?? getApplicationSupportDirectory;

  final Future<Directory> Function() _directory;

  Future<File> _file() async =>
      File(p.join((await _directory()).path, 'pictoiq_settings.json'));

  /// Returns the defaults when nothing was saved or the file is unreadable.
  Future<AppSettings> load() async {
    try {
      final file = await _file();
      if (!await file.exists()) return const AppSettings();
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map<String, Object?>) return const AppSettings();
      return AppSettings.fromJson(decoded);
    } catch (error) {
      debugPrint('Settings unavailable: ${error.runtimeType}');
      // A damaged settings file would fail again on every start, so set it
      // aside and start from the defaults.
      try {
        final file = await _file();
        if (await file.exists()) await file.rename('${file.path}.damaged');
      } catch (_) {}
      return const AppSettings();
    }
  }

  Future<void> _saveQueue = Future<void>.value();

  /// Saves one after another, so quick changes cannot write to the temporary
  /// file at the same time and an older save cannot finish last and win.
  Future<void> save(AppSettings settings) {
    final run = _saveQueue.then((_) => _write(settings));
    _saveQueue = run.then<void>((_) {}, onError: (Object _) {});
    return run;
  }

  /// Writes to a temporary file first so a crash cannot leave half a file.
  Future<void> _write(AppSettings settings) async {
    final file = await _file();
    await file.parent.create(recursive: true);
    final temporary = File('${file.path}.tmp');
    await temporary.writeAsString(jsonEncode(settings.toJson()), flush: true);
    await temporary.rename(file.path);
  }
}

/// Raised when the meaning of the saved content filter changes (see fromJson).
const _contentFilterVersion = 2;

import 'dart:math' as math;
import 'package:pictoiq_mobile/features/photos/duplicates/folder_duplicate_scanner.dart';
import 'package:pictoiq_mobile/shared/shot_ranking.dart';
import 'package:pictoiq_mobile/shared/similarity_grouping.dart';

/// Which tool produced the scan whose ungrouped photos are being explained.
enum UngroupedTool { exactDuplicates, bestShots, bestMoments }

/// Plain-language reasons a scanned photo is not in any group.
///
/// The first entry is the main reason; any more are details. This describes
/// what the scan did and why, so a person can judge whether a photo they
/// expected to see was missed.
List<String> explainUngrouped({
  required FolderScanPhoto photo,
  required UngroupedTool tool,
  required DocumentMode documentMode,
  required ContentFilter contentFilter,
  List<FolderScanPhoto> scanned = const [],
  SimilarityThresholds? thresholds,
}) {
  if (tool == UngroupedTool.exactDuplicates) {
    return const [
      'No other photo has exactly the same file contents, so it has no exact duplicate.',
    ];
  }
  if (FolderDuplicateScanner.isLeftOut(photo, documentMode, contentFilter)) {
    if (photo.isDocumentLike) {
      return const [
        'It looks like a document, screenshot or text photo, and this tool is set to leave those out.',
      ];
    }
    final faces = photo.features?.faces;
    if (contentFilter.includesPeople &&
        faces != null &&
        faces.isUnclearSubject()) {
      return const [
        'The main person is out of focus, so it was left out as a people photo nobody would keep.',
      ];
    }
    return [
      'It does not match the content filter (${contentFilter.label}), so it was not compared with other photos.',
      ..._contentDetails(photo),
    ];
  }
  final features = photo.features;
  if (tool == UngroupedTool.bestShots) {
    final usesTime = (thresholds?.maxLinkGapMs ?? 0) > 0;
    return [
      usesTime
          ? 'No other photo was similar enough, close enough in time, to be a retake of this one.'
          : 'No other photo was similar enough to be a retake of this one.',
      ..._closestMiss(
        photo: photo,
        scanned: scanned,
        thresholds: thresholds,
        documentMode: documentMode,
        contentFilter: contentFilter,
      ),
      'Best shots only lists scenes with two or more similar photos, so a single photo is not listed.',
      'If you expected it to match other photos (same person, moved or posed differently), try Loose matching, which also groups shots where people moved.',
    ];
  }
  // Best moments also lists a lone photo, but only when it shows a clearly
  // visible person and is clearly good.
  // A moment can be a single photo, so only the reason it was not offered is
  // relevant; "no similar photo" is not a reason.
  if (features == null) {
    return ['PictoIQ could not measure this photo, so it was not offered as a moment.'];
  }
  final problems = momentProblems(features);
  if (problems.isEmpty) {
    return ['Nothing is wrong with this photo, but it was not kept as a moment.'];
  }
  if (problems.length == 1) {
    return ['Not offered as a moment: ${problems.first}'];
  }
  return ['Not offered as a moment because:', ...problems];
}

SimilarityCandidate _candidateOf(FolderScanPhoto photo) => SimilarityCandidate(
  visualHash: photo.visualHash,
  capturedAt: photo.capturedAt,
  captureSource: photo.captureSource,
  tieBreaker: photo.relativePath,
  colorHistogram: photo.colorHistogram,
  colorLayout: photo.colorLayout,
  faceCount: photo.features?.faces?.count,
  subjectColors: photo.features?.faces?.subjectColors,
  personColors: photo.features?.faces?.personColors,
  largestFaceArea: photo.features?.faces?.largestFaceArea,
  mainFaceCount: photo.features?.faces?.mainCount,
  mainPeople: photo.features?.faces?.mainColors,
  isDocument: photo.isDocumentLike,
  documentDetail: photo.documentDetail,
  latitude: photo.latitude,
  longitude: photo.longitude,
);

/// A photo with a hash this many bits different (of 64) from every other is
/// not "alike" in any useful sense: unrelated pictures differ by about 32.
const _alikeMaxHashDistance = 28;

/// Average distance between the clothing of each person in the photo with
/// fewer people and the nearest person in the other (0 same, towards 1
/// different), or null when either photo has no clothing colours.
double? _clothingGap(List<List<double>>? a, List<List<double>>? b) {
  if (a == null || b == null || a.isEmpty || b.isEmpty) return null;
  final fewer = a.length <= b.length ? a : b;
  final more = a.length <= b.length ? b : a;
  var total = 0.0;
  for (final person in fewer) {
    var nearest = 1.0;
    for (final other in more) {
      final distance = histogramDistance(person, other);
      if (distance < nearest) nearest = distance;
    }
    total += nearest;
  }
  return total / fewer.length;
}

/// The most alike other photo that took part in the comparison, or null when
/// the photo was left out itself or nothing in the scan looks much like it.
///
/// Alikeness combines the picture's structure (hash), its colours and layout,
/// and the number of people, so a photo of seven people is not matched with a
/// photo of two just because the same backdrop is behind them. Used to name
/// (and show) the photo a "why not grouped" note refers to.
FolderScanPhoto? closestAlike({
  required FolderScanPhoto photo,
  required List<FolderScanPhoto> scanned,
  required DocumentMode documentMode,
  required ContentFilter contentFilter,
}) {
  // A photo that was left out was never compared with anything.
  if (FolderDuplicateScanner.isLeftOut(photo, documentMode, contentFilter)) {
    return null;
  }
  final self = _candidateOf(photo);
  FolderScanPhoto? closest;
  var bestScore = double.infinity;
  for (final other in scanned) {
    if (other.uri == photo.uri) continue;
    if (FolderDuplicateScanner.isLeftOut(other, documentMode, contentFilter)) {
      continue;
    }
    final hash = hammingDistance(photo.visualHash, other.visualHash);
    if (hash > _alikeMaxHashDistance) continue;
    final candidate = _candidateOf(other);
    final histA = self.colorHistogram;
    final histB = candidate.colorHistogram;
    final layoutA = self.colorLayout;
    final layoutB = candidate.colorLayout;
    var score = hash / 64;
    score += histA != null && histB != null ? histogramDistance(histA, histB) : 0.5;
    score += layoutA != null && layoutB != null
        ? layoutDistance(layoutA, layoutB)
        : 0.5;
    // The same people in the same clothes weigh most: how far each person in
    // the photo with fewer people is from the nearest person in the other.
    final gap = _clothingGap(self.people, candidate.people);
    score += gap == null ? 0.3 : gap * 1.5;
    if (faceCountsConflict(self.faceCount, candidate.faceCount, 2)) {
      score += 0.5;
    }
    if (compositionsConflict(self.faceCount, candidate.faceCount)) {
      score += 0.15;
    }
    if (score < bestScore) {
      bestScore = score;
      closest = other;
    }
  }
  return closest;
}

/// The most alike other photo and the first check that kept the two apart.
/// Empty when there is nothing to compare with.
List<String> _closestMiss({
  required FolderScanPhoto photo,
  required List<FolderScanPhoto> scanned,
  required SimilarityThresholds? thresholds,
  required DocumentMode documentMode,
  required ContentFilter contentFilter,
}) {
  if (thresholds == null) return const [];
  final closest = closestAlike(
    photo: photo,
    scanned: scanned,
    documentMode: documentMode,
    contentFilter: contentFilter,
  );
  if (closest == null) {
    return const [
      'No other photo in this scan looks much like it, so it stands alone.',
    ];
  }
  final reason = pairMissReason(
    _candidateOf(photo),
    _candidateOf(closest),
    thresholds,
  );
  return [
    'Most alike photo: ${closest.name}.',
    reason ??
        'They pass every check against each other, so the group they would form was probably split by another photo.',
  ];
}

/// What the scan saw in a photo it left out by content: the faces it found and
/// the labeller's strongest guesses. Lets a person (or a developer) tell why
/// a photo that looks like people was not taken for one.
List<String> _contentDetails(FolderScanPhoto photo) {
  final details = <String>[];
  final faces = photo.features?.faces;
  if (faces == null) {
    details.add('Face detection did not run or found no result for it.');
  } else if (faces.count == 0) {
    details.add('No face was found in it.');
  } else {
    final area = faces.largestFaceArea;
    final size = area == null
        ? ''
        : ' (the largest fills ${(area * 100).toStringAsFixed(1)}% of the picture)';
    details.add(
      faces.hasProminentFace
          ? 'Faces found: ${faces.count}$size.'
          : 'Faces found: ${faces.count}$size, but all too small to count as a photo of a person.',
    );
  }
  final labels = photo.features?.labels;
  if (labels != null && labels.isNotEmpty) {
    final top = [...labels]
      ..sort((a, b) => b.confidence.compareTo(a.confidence));
    details.add(
      'The picture looks like: ${[
        for (final label in top.take(4))
          '${label.name} (${(label.confidence * 100).round()}%)',
      ].join(', ')}.',
    );
  }
  return details;
}

String _two(int n) => n.toString().padLeft(2, '0');

String _timeOf(FolderScanPhoto photo) {
  final millis = photo.capturedAt > 0 ? photo.capturedAt : photo.modifiedAt;
  if (millis <= 0) return 'unknown time';
  final d = DateTime.fromMillisecondsSinceEpoch(millis);
  return '${d.year}-${_two(d.month)}-${_two(d.day)} '
      '${_two(d.hour)}:${_two(d.minute)}:${_two(d.second)}';
}

String _seen(FolderScanPhoto photo) {
  final faces = photo.features?.faces;
  final parts = <String>[];
  if (faces == null) {
    parts.add('faces: not measured');
  } else {
    final area = faces.largestFaceArea;
    parts.add(
      'faces: ${faces.count}'
      '${area == null ? '' : ' (largest ${(area * 100).toStringAsFixed(1)}%)'}',
    );
    parts.add('clothing read: ${faces.personColors?.length ?? 0}');
  }
  final signals = photo.features?.signals;
  if (signals != null) {
    parts.add('light: ${signals.exposureScore.round()}/100');
  }
  final labels = photo.features?.labels;
  if (labels != null && labels.isNotEmpty) {
    final top = [...labels]
      ..sort((a, b) => b.confidence.compareTo(a.confidence));
    parts.add(
      'labels: ${[
        for (final label in top.take(3))
          '${label.name} ${(label.confidence * 100).round()}%',
      ].join(', ')}',
    );
  }
  return parts.join('; ');
}

/// A plain-text account of a scan, one line per photo, for a person to paste
/// into a message when something was not grouped as expected. Names, times and
/// measurements only; nothing leaves the device unless they send it.
///
/// For Best moments ([moments] true) the report re-runs the grouping on the
/// scanned photos, so it can say exactly why a photo is in a moment, was left
/// out of every moment, or is in a different moment from the photo most alike
/// it. [shown] says which photos the moment cards display (best, 2nd best).
String scanReport({
  required List<FolderScanPhoto> photos,
  required Map<String, String> groupOf,
  required DocumentMode documentMode,
  required ContentFilter contentFilter,
  required SimilarityThresholds thresholds,
  bool moments = false,
  Map<String, String> shown = const {},
}) {
  final ordered = [...photos]
    ..sort((a, b) {
      final byTime = (a.capturedAt > 0 ? a.capturedAt : a.modifiedAt)
          .compareTo(b.capturedAt > 0 ? b.capturedAt : b.modifiedAt);
      return byTime != 0 ? byTime : a.name.compareTo(b.name);
    });
  final lines = <String>[
    'PictoIQ ${moments ? 'Best moments' : 'Best shots'} scan report: '
        '${photos.length} photos, '
        '${groupOf.length} in ${moments ? 'moments' : 'groups'}.',
    'Settings: ${contentFilter.label}; documents ${documentMode.name}; '
        'people apart ${thresholds.splitComposition}; '
        'same people ${thresholds.requireSamePeople}; '
        'time window ${thresholds.maxLinkGapMs}ms; '
        'camera-time hint ${thresholds.trustedGapMs}ms; '
        'clothing limit ${subjectLimitOf(thresholds).toStringAsFixed(2)}; '
        'face count difference ${thresholds.maxFaceCountDifference}; '
        'picture links: shape ${thresholds.maxLinkDistance}/layout '
        '${thresholds.layoutLinkDistance}, moved '
        '${thresholds.shiftHashDistance}/${thresholds.shiftLayoutDistance}, '
        'colour link ${thresholds.histLinkDistance}; '
        'attach relax ${thresholds.attachRelax}; '
        'one clothing miss allowed ${thresholds.sceneOverridesClothing}; '
        'same people checked pair by pair ${thresholds.partitionSamePeople}.',
    '',
  ];

  // Best moments: the clusters the scan found before dropping any moment.
  final clusters = <List<FolderScanPhoto>>[];
  final clusterOf = <String, int>{};
  if (moments) {
    final images = [
      for (final photo in photos)
        if (!FolderDuplicateScanner.isLeftOut(
          photo,
          documentMode,
          contentFilter,
        ))
          photo,
    ];
    final found = clusterSimilar([
      for (final photo in images) _candidateOf(photo),
    ], thresholds: thresholds);
    for (final cluster in found) {
      final members = [for (final index in cluster.members) images[index]];
      for (final member in members) {
        clusterOf[member.uri] = clusters.length;
      }
      clusters.add(members);
    }
  }
  // A group of alike photos that none of whose photos passes the bar is not
  // shown, so it has no moment number on the screen. It still gets a number
  // here ("H1"), so photos that belong together can be told apart.
  final hiddenLabel = <int, String>{};
  for (var i = 0; i < clusters.length; i++) {
    if (clusters[i].every((member) => groupOf[member.uri] == null)) {
      hiddenLabel[i] = 'Hidden moment H${hiddenLabel.length + 1} (not shown)';
    }
  }
  String? labelOf(FolderScanPhoto photo) {
    final group = groupOf[photo.uri];
    if (group != null || !moments) return group;
    final cluster = clusterOf[photo.uri];
    return cluster == null ? null : hiddenLabel[cluster];
  }

  String barOf(FolderScanPhoto photo) {
    final problems = momentProblems(photo.features);
    return problems.isEmpty
        ? 'ok'
        : (problems.length == 1 ? problems.first : problems.join(' '));
  }

  // Why [photo] is not shown in a moment, in one sentence.
  String notShownBecause(FolderScanPhoto photo) {
    final cluster = clusterOf[photo.uri];
    if (cluster == null) {
      return 'it is not in any moment (${barOf(photo)})';
    }
    final members = clusters[cluster];
    return 'it is in ${hiddenLabel[cluster] ?? 'a group'}, ${members.length} '
        'alike photos, not shown because none of them passes the best-moment bar '
        '(${[
          for (final member in members.take(3)) '${member.name}: ${barOf(member)}',
        ].join('; ')})';
  }

  // The photos in either moment that do not pass the direct check against the
  // other photo, which is what the same-people check works from.
  String blockersOf(
    FolderScanPhoto a,
    FolderScanPhoto b,
    String? groupA,
    String? groupB,
  ) {
    final found = <String>[];
    void scan(FolderScanPhoto against, String? group) {
      for (final other in photos) {
        if (found.length >= 2) return;
        if (groupOf[other.uri] != group ||
            other.uri == a.uri ||
            other.uri == b.uri) {
          continue;
        }
        final why = splitReason(
          _candidateOf(other),
          _candidateOf(against),
          thresholds,
        );
        if (why != null) {
          found.add('${other.name} vs ${against.name}: $why');
        }
      }
    }

    scan(b, groupA);
    scan(a, groupB);
    return found.isEmpty ? '' : ' [${found.join('; ')}]';
  }

  final leftOutBy = <String, int>{};
  final notGroupedBy = <String, int>{};
  String whyKind(String reason) {
    if (reason.startsWith('Only ')) return 'clothing does not match';
    if (reason.startsWith('One shows')) return 'different number of people';
    if (reason.startsWith('Their colours') || reason.startsWith('The framing')) {
      return 'picture not close enough';
    }
    if (reason.startsWith('One is a different kind')) {
      return 'different kind of photo';
    }
    if (reason.startsWith('passes every') || reason.startsWith('they pass')) {
      return 'split by another photo';
    }
    if (reason.startsWith('they look alike')) return 'alike photo not shown';
    return 'other';
  }

  for (final photo in ordered) {
    final group = groupOf[photo.uri];
    // A photo in a group of alike photos that no photo of passes the bar is
    // grouped, but nothing is shown for it: say so instead of "not grouped".
    final label = labelOf(photo) ?? 'NOT GROUPED';
    final head = '${photo.name} | ${_timeOf(photo)} | $label';
    final shownAs = shown[photo.uri];
    lines.add(
      '$head | ${_seen(photo)}'
      '${moments ? ' | best-moment bar: ${barOf(photo)}' : ''}'
      '${shownAs == null ? '' : ' | shown as $shownAs'}',
    );
    if (group == null &&
        FolderDuplicateScanner.isLeftOut(photo, documentMode, contentFilter)) {
      final why = explainUngrouped(
        photo: photo,
        tool: moments ? UngroupedTool.bestMoments : UngroupedTool.bestShots,
        documentMode: documentMode,
        contentFilter: contentFilter,
      ).join(' ');
      final kind = why.contains('out of focus')
          ? 'main person out of focus'
          : why.contains('document')
          ? 'document or screenshot'
          : 'not people or scenery';
      leftOutBy[kind] = (leftOutBy[kind] ?? 0) + 1;
      lines.add('    left out: $why');
      continue;
    }
    if (group != null) {
      // How alike the closest and the least alike photo in the same group
      // are, so a group that joins photos that look different can be tuned
      // from the numbers.
      SimilarityCandidate? nearest;
      String? nearestName;
      SimilarityCandidate? farthest;
      String? farthestName;
      var best = 1 << 30;
      var worst = -1;
      String? weakestName;
      var weakestMatched = 0;
      var weakestTotal = 0;
      final mine = _candidateOf(photo);
      for (final other in photos) {
        if (other.uri == photo.uri || groupOf[other.uri] != group) continue;
        final candidate = _candidateOf(other);
        final distance = hammingDistance(mine.visualHash, candidate.visualHash);
        if (distance < best) {
          best = distance;
          nearest = candidate;
          nearestName = other.name;
        }
        if (distance > worst) {
          worst = distance;
          farthest = candidate;
          farthestName = other.name;
        }
        final peopleMine = mine.people;
        final peopleOther = candidate.people;
        if (peopleMine != null &&
            peopleOther != null &&
            peopleMine.isNotEmpty &&
            peopleOther.isNotEmpty) {
          final (matched, total) = clothingMatchCount(
            peopleMine,
            peopleOther,
            subjectLimitOf(thresholds),
          );
          if (weakestName == null ||
              matched * weakestTotal < weakestMatched * total) {
            weakestName = other.name;
            weakestMatched = matched;
            weakestTotal = total;
          }
        }
      }
      if (nearest != null) {
        lines.add(
          '    most alike in its group: $nearestName - '
          '${pairNumbers(mine, nearest)}',
        );
      }
      if (weakestName != null) {
        lines.add(
          '    weakest clothing match in its group: $weakestName - '
          '$weakestMatched of $weakestTotal people match',
        );
      }
      if (farthest != null && farthestName != nearestName) {
        lines.add(
          '    least alike in its group: $farthestName - '
          '${pairNumbers(mine, farthest)}',
        );
      }
      // The same people (the same number of faces, everyone's
      // clothing matching, allowing for zoom) in a different moment, and what
      // kept the two moments apart. Shows a moment that was split although it
      // is the same people at the same event.
      if (mine.people != null && mine.people!.isNotEmpty) {
        FolderScanPhoto? twin;
        var twinScore = double.infinity;
        for (final other in photos) {
          final otherGroup = groupOf[other.uri];
          if (otherGroup == null || otherGroup == group) continue;
          final candidate = _candidateOf(other);
          final people = candidate.people;
          if (people == null ||
              people.isEmpty ||
              candidate.faceCount != mine.faceCount) {
            continue;
          }
          final (matched, total) = clothingMatchCount(
            mine.people!,
            people,
            math.min(0.99, thresholds.maxSubjectDistance * 1.4),
          );
          if (matched != total) continue;
          final histA = mine.colorHistogram;
          final histB = candidate.colorHistogram;
          final score =
              hammingDistance(mine.visualHash, candidate.visualHash) / 64 +
              (histA != null && histB != null
                  ? histogramDistance(histA, histB)
                  : 0.5);
          if (score < twinScore) {
            twinScore = score;
            twin = other;
          }
        }
        if (twin != null) {
          final candidate = _candidateOf(twin);
          final why =
              pairMissReason(mine, candidate, thresholds) ??
              splitReason(mine, candidate, thresholds) ??
              'they pass every check against each other; another photo '
                  'between them kept the ${moments ? 'moments' : 'groups'} apart';
          lines.add(
            '    same people in another ${moments ? 'moment' : 'group'}: ${twin.name} '
            '(${groupOf[twin.uri]}) - ${pairNumbers(mine, candidate)}; $why',
          );
        }
      }
    }
    if (moments && group == null) {
      lines.add('    not shown: ${notShownBecause(photo)}');
    }
    // Best moments: the most alike photo that is in a different moment (or in
    // none), for a photo that is in a moment or whose group was not shown.
    final closest = closestAlike(
      photo: photo,
      scanned: group != null
          ? [
              for (final other in photos)
                if (groupOf[other.uri] != group) other,
            ]
          : photos,
      documentMode: documentMode,
      contentFilter: contentFilter,
    );
    if (closest == null) {
      if (group == null && !moments) {
        lines.add('    nothing looks much like it');
      }
      continue;
    }
    final closestGroup = groupOf[closest.uri];
    if (!moments && group != null && closestGroup == group) continue;
    if (moments && group == null && clusterOf.containsKey(photo.uri)) {
      // Already explained above: its whole group was not shown.
      continue;
    }
    final miss = pairMissReason(
      _candidateOf(photo),
      _candidateOf(closest),
      thresholds,
    );
    final String reason;
    if (miss != null) {
      reason = miss;
    } else if (!moments) {
      reason = 'passes every check; the group was probably split by another photo';
    } else if (closestGroup == null) {
      reason = 'they look alike, but that photo is not shown: '
          '${notShownBecause(closest)}';
    } else {
      reason = 'they pass the direct check, but were kept in different moments '
          'by the same-people check between the other photos in each moment'
          '${blockersOf(photo, closest, group, closestGroup)}';
    }
    if (group == null) {
      final kind = whyKind(reason);
      notGroupedBy[kind] = (notGroupedBy[kind] ?? 0) + 1;
    }
    lines.add(
      '    ${group != null ? (moments ? 'nearest in another moment' : 'nearest in another group') : 'closest'}: '
      '${closest.name} (${labelOf(closest) ?? 'not grouped'}) - $reason',
    );
  }
  // A summary of the whole scan, put under the settings line.
  final sizes = <String, int>{};
  for (final label in groupOf.values) {
    sizes[label] = (sizes[label] ?? 0) + 1;
  }
  final biggest = sizes.entries.toList()
    ..sort((a, b) => b.value.compareTo(a.value));
  String tally(Map<String, int> counts) {
    final entries = counts.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    return entries.map((e) => '${e.value} ${e.key}').join(', ');
  }

  final notGrouped = photos.length - groupOf.length;
  final leftOutTotal = leftOutBy.values.fold(0, (a, b) => a + b);
  lines.insertAll(2, [
    'Summary: ${sizes.length} ${moments ? 'moments' : 'groups'} shown; '
        '${biggest.take(3).map((e) => '${e.key} has ${e.value}').join(', ')}'
        '${biggest.isEmpty ? 'none' : ''}.',
    '  not in any ${moments ? 'moment' : 'group'}: $notGrouped photos'
        '${leftOutTotal > 0 ? ' ($leftOutTotal left out before grouping: ${tally(leftOutBy)})' : ''}'
        '${notGroupedBy.isEmpty ? '' : '; the rest by reason: ${tally(notGroupedBy)}'}.',
    '  A photo that is "left out" never took part in grouping; the other '
        'reasons name the first check that kept it from its most alike photo.',
  ]);
  if (!moments &&
      !thresholds.requireSamePeople &&
      thresholds.maxSubjectDistance >= 1.0) {
    lines.insert(
      2,
      'WARNING: "Keep different people apart" is off (clothing limit 1.00), '
      'so photos are grouped by picture alone and different people against the '
      'same background can share a group.',
    );
  }
  return lines.join('\n');
}

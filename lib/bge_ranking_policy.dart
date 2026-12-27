import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

/// The on-disk representation is FP16; decoded prototypes are unit-normalized
/// Float32Lists so ranking has a compact, contiguous in-memory representation.
class BgeRankingPolicy {
  BgeRankingPolicy._(
    this.prototypes,
    this._negatives,
    this._minSimilarity,
    this._oodMargin,
    this.maxWeight,
    this.alpha,
    this.threshold,
    this.topK,
    this.mean,
    this.scale,
    this.weights,
    this.intercept,
    this.secondaryThreshold,
    this.firstMean,
    this.firstScale,
    this.firstWeights,
    this.firstIntercept,
  );

  final List<Float32List> _negatives;
  final double _minSimilarity, _oodMargin;
  static const dimensions = 512;
  static const maxPrototypes = 10;
  final Map<String, List<Float32List>> prototypes;
  final double maxWeight,
      alpha,
      threshold,
      intercept,
      secondaryThreshold,
      firstIntercept;
  final int topK;
  final List<double> mean, scale, weights, firstMean, firstScale, firstWeights;

  static double _half(int bits) {
    final exponent = (bits >> 10) & 31;
    final fraction = bits & 1023;
    if (exponent == 31) return double.nan;
    final sign = (bits & 0x8000) == 0 ? 1 : -1;
    return exponent == 0
        ? sign * fraction * (1 / 16777216)
        : sign * (1 + fraction / 1024) * pow(2, exponent - 15).toDouble();
  }

  factory BgeRankingPolicy.parse(Map<String, dynamic> data, ByteData bytes) {
    if (data['version'] != 4 ||
        data['dimensions'] != dimensions ||
        data['encoding'] != 'float16-le' ||
        data['pooling'] != 'max_top2_blend' ||
        data['max_prototypes'] != maxPrototypes) {
      throw const FormatException('Unsupported BGE prototype index');
    }
    final count = data['prototype_count'] as int;
    if (count < 2 || bytes.lengthInBytes != count * dimensions * 2) {
      throw const FormatException('Invalid BGE prototype byte count');
    }

    final prototypes = <String, List<Float32List>>{};
    var offset = 0;
    for (final group in data['guides'] as List) {
      final id = group['id'] as String;
      final start = group['start'] as int;
      final size = group['count'] as int;
      if (id.isEmpty ||
          prototypes.containsKey(id) ||
          start != offset ||
          size < 1 ||
          size > maxPrototypes ||
          start + size > count) {
        throw const FormatException('Invalid BGE guide range');
      }
      final groupVectors = <Float32List>[];
      for (var j = start; j < start + size; j++) {
        final values = Float32List(dimensions);
        var squaredNorm = 0.0;
        for (var k = 0; k < dimensions; k++) {
          final value = _half(
            bytes.getUint16((j * dimensions + k) * 2, Endian.little),
          );
          if (!value.isFinite) {
            throw const FormatException('Invalid BGE prototype value');
          }
          values[k] = value;
          squaredNorm += value * value;
        }
        if (squaredNorm <= 0 || !squaredNorm.isFinite) {
          throw const FormatException('Invalid BGE prototype norm');
        }
        final norm = sqrt(squaredNorm);
        for (var k = 0; k < dimensions; k++) {
          values[k] /= norm;
        }
        groupVectors.add(values);
      }
      prototypes[id] = groupVectors;
      offset += size;
    }
    if (offset != count || prototypes.length < 2) {
      throw const FormatException('Incomplete BGE prototype groups');
    }

    List<double> nums(dynamic list) =>
        (list as List).map((x) => (x as num).toDouble()).toList();
    final policy = data['policy'] as Map;
    final candidate = policy['candidate'] as Map;
    final c = candidate['classifier'] as Map;
    final first = policy['classifier'] as Map;
    if (candidate['version'] != 1 ||
        candidate['mode'] != 'preserve_calibrated_first') {
      throw const FormatException('Unsupported candidate policy');
    }
    final ood = data['ood'] as Map;
    final raw = Int8List.sublistView(base64Decode(ood['vectors_i8'] as String));
    final floor = (ood['min_similarity'] as num).toDouble();
    final margin = (ood['margin'] as num).toDouble();
    if (ood['version'] != 1 ||
        raw.isEmpty ||
        raw.length % dimensions != 0 ||
        !floor.isFinite ||
        floor < 0 ||
        floor > 1 ||
        !margin.isFinite ||
        margin < 0 ||
        margin > 2) {
      throw const FormatException('Invalid BGE scope policy');
    }
    final negatives = <Float32List>[];
    for (var start = 0; start < raw.length; start += dimensions) {
      final row = Int8List.sublistView(raw, start, start + dimensions);
      final norm = sqrt(row.fold<int>(0, (sum, x) => sum + x * x));
      if (norm == 0) throw const FormatException('Empty OOD prototype');
      negatives.add(Float32List.fromList([for (final x in row) x / norm]));
    }
    final result = BgeRankingPolicy._(
      prototypes,
      negatives,
      floor,
      margin,
      (data['max_weight'] as num).toDouble(),
      (policy['alpha'] as num).toDouble(),
      (policy['probability_threshold'] as num).toDouble(),
      candidate['top_k'] as int,
      nums(c['mean']),
      nums(c['scale']),
      nums(c['weights']),
      (c['intercept'] as num).toDouble(),
      (candidate['secondary_threshold'] as num).toDouble(),
      nums(first['mean']),
      nums(first['scale']),
      nums(first['weights']),
      (first['intercept'] as num).toDouble(),
    );
    if ([
          result.mean,
          result.scale,
          result.weights,
        ].any((v) => v.length != 8 || v.any((x) => !x.isFinite)) ||
        result.scale.any((s) => s <= 0) ||
        [
          result.firstMean,
          result.firstScale,
          result.firstWeights,
        ].any((v) => v.length != 7 || v.any((x) => !x.isFinite)) ||
        result.firstScale.any((s) => s <= 0) ||
        !result.firstIntercept.isFinite ||
        !result.secondaryThreshold.isFinite ||
        result.secondaryThreshold < 0 ||
        result.secondaryThreshold > 1 ||
        !result.intercept.isFinite ||
        !result.maxWeight.isFinite ||
        result.maxWeight < .5 ||
        result.maxWeight > 1 ||
        !result.alpha.isFinite ||
        result.alpha < 0 ||
        result.topK < 1 ||
        result.topK > min(5, prototypes.length) ||
        !result.threshold.isFinite ||
        result.threshold < 0 ||
        result.threshold > 1) {
      throw const FormatException('Invalid BGE ranking policy');
    }
    return result;
  }

  double thresholdFor(BgeDecision decision, String id) =>
      decision.ranked.first.id == id ? threshold : secondaryThreshold;

  List<String> rank(List<double> vector, Map<String, int> sparse) =>
      evaluate(vector, sparse)?.shown ?? [];

  /// Rank distinct guides, then estimate correctness for every shortlisted
  /// candidate using the offline hard-negative-trained classifier.
  BgeDecision? evaluate(List<double> vector, Map<String, int> sparse) {
    if (vector.length != dimensions || vector.any((x) => !x.isFinite)) {
      return null;
    }
    final norm = sqrt(vector.fold<double>(0, (s, x) => s + x * x));
    if (!norm.isFinite || norm <= 0) return null;
    final query = vector.map((x) => x / norm).toList(growable: false);
    final ranked = <BgeGuideScore>[];
    for (final e in prototypes.entries) {
      var best = -double.infinity, second = -double.infinity;
      for (final prototype in e.value) {
        var dot = 0.0;
        for (var i = 0; i < dimensions; i++) {
          dot += query[i] * prototype[i];
        }
        if (dot > best) {
          second = best;
          best = dot;
        } else if (dot > second) {
          second = dot;
        }
      }
      if (e.value.length == 1) second = best;
      final dense = maxWeight * best + (1 - maxWeight) * second;
      final support = (sparse[e.key] ?? 0) / 100;
      ranked.add(BgeGuideScore(e.key, dense, dense + alpha * support, support));
    }
    final order = {for (final (i, id) in prototypes.keys.indexed) id: i};
    ranked.sort((a, b) {
      final cmp = b.fused.compareTo(a.fused);
      return cmp == 0 ? order[a.id]!.compareTo(order[b.id]!) : cmp;
    });
    final probabilities = <String, double>{};
    final positions = <String, int>{};
    for (final (index, candidate) in ranked.take(topK).indexed) {
      positions[candidate.id] = index;
      var otherFused = -double.infinity;
      var otherDense = -double.infinity;
      var otherSparse = -double.infinity;
      for (final other in ranked) {
        if (other.id == candidate.id) continue;
        otherFused = max(otherFused, other.fused);
        otherDense = max(otherDense, other.dense);
        otherSparse = max(otherSparse, other.support);
      }
      final features = [
        candidate.dense,
        candidate.fused,
        candidate.fused - otherFused,
        candidate.dense - otherDense,
        candidate.support,
        candidate.support - otherSparse,
        candidate.support > 0 ? 1.0 : 0.0,
        1.0 / (index + 1),
      ];
      var logit = intercept;
      for (var i = 0; i < features.length; i++) {
        logit += (features[i] - mean[i]) / scale[i] * weights[i];
      }
      probabilities[candidate.id] = 1 / (1 + exp(-logit));
    }
    // Preserve the established first-candidate decision: the original model
    // was already trained specifically on correctness of the top fused guide.
    final first = ranked.first;
    final denseOrder = ranked.map((r) => r.dense).toList()
      ..sort((a, b) => b.compareTo(a));
    final otherSupport = ranked
        .skip(1)
        .fold<double>(0, (a, b) => max(a, b.support));
    final firstFeatures = [
      first.dense,
      first.fused - ranked[1].fused,
      first.dense - denseOrder[1],
      first.support,
      first.support - otherSupport,
      first.support > 0 ? 1.0 : 0.0,
      first.support > 0 && first.support >= otherSupport ? 1.0 : 0.0,
    ];
    var firstLogit = firstIntercept;
    for (var i = 0; i < firstFeatures.length; i++) {
      firstLogit +=
          (firstFeatures[i] - firstMean[i]) / firstScale[i] * firstWeights[i];
    }
    final confidence = 1 / (1 + exp(-firstLogit));
    probabilities[first.id] = confidence;
    final calibrated = probabilities.keys.where((id) => id != first.id).toList()
      ..sort((a, b) {
        final cmp = probabilities[b]!.compareTo(probabilities[a]!);
        return cmp != 0 ? cmp : positions[a]!.compareTo(positions[b]!);
      });
    var nearestNegative = -double.infinity;
    for (final negative in _negatives) {
      var dot = 0.0;
      for (var i = 0; i < dimensions; i++) {
        dot += query[i] * negative[i];
      }
      nearestNegative = max(nearestNegative, dot);
    }
    final outOfScope =
        nearestNegative >= _minSimilarity &&
        nearestNegative - denseOrder.first >= _oodMargin;
    final shown = !outOfScope && confidence >= threshold
        ? [
            first.id,
            ...calibrated
                .where((id) => probabilities[id]! >= secondaryThreshold)
                .take(2),
          ]
        : <String>[];
    return BgeDecision(
      ranked,
      confidence,
      shown,
      probabilities,
      outOfScope,
      nearestNegative,
    );
  }
}

class BgeGuideScore {
  const BgeGuideScore(this.id, this.dense, this.fused, this.support);
  final String id;
  final double dense, fused, support;
}

class BgeDecision {
  const BgeDecision(
    this.ranked,
    this.confidence,
    this.shown,
    this.candidateConfidences,
    this.outOfScope,
    this.nearestNegative,
  );
  final bool outOfScope;
  final double nearestNegative;
  final List<BgeGuideScore> ranked;
  final double confidence;
  final List<String> shown;
  final Map<String, double> candidateConfidences;
}

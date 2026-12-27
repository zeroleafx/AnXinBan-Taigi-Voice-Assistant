import 'dart:math';
import 'dart:typed_data';

/// The on-disk representation is FP16; decoded prototypes are unit-normalized
/// Float32Lists so ranking has a compact, contiguous in-memory representation.
class BgeRankingPolicy {
  BgeRankingPolicy._(
    this.prototypes,
    this.maxWeight,
    this.alpha,
    this.threshold,
    this.margin,
    this.mean,
    this.scale,
    this.weights,
    this.intercept,
  );

  static const dimensions = 512;
  static const maxPrototypes = 10;
  final Map<String, List<Float32List>> prototypes;
  final double maxWeight, alpha, threshold, margin, intercept;
  final List<double> mean, scale, weights;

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
    if (data['version'] != 2 ||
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
    final c = policy['classifier'] as Map;
    final result = BgeRankingPolicy._(
      prototypes,
      (data['max_weight'] as num).toDouble(),
      (policy['alpha'] as num).toDouble(),
      (policy['probability_threshold'] as num).toDouble(),
      (policy['margin'] as num).toDouble(),
      nums(c['mean']),
      nums(c['scale']),
      nums(c['weights']),
      (c['intercept'] as num).toDouble(),
    );
    if ([
          result.mean,
          result.scale,
          result.weights,
        ].any((v) => v.length != 7 || v.any((x) => !x.isFinite)) ||
        result.scale.any((s) => s <= 0) ||
        !result.intercept.isFinite ||
        !result.maxWeight.isFinite ||
        result.maxWeight < .5 ||
        result.maxWeight > 1 ||
        !result.alpha.isFinite ||
        result.alpha < 0 ||
        !result.margin.isFinite ||
        result.margin < 0 ||
        !result.threshold.isFinite ||
        result.threshold < 0 ||
        result.threshold > 1) {
      throw const FormatException('Invalid BGE ranking policy');
    }
    return result;
  }

  List<String> rank(List<double> vector, Map<String, int> sparse) =>
      evaluate(vector, sparse)?.shown ?? [];

  /// Evaluate the same per-guide fusion and seven features as the offline
  /// generator. Pool at guide level, so near ties compare different guides
  /// rather than multiple prototypes belonging to the same guide.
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
    final dense = ranked.map((r) => r.dense).toList()
      ..sort((a, b) => b.compareTo(a));
    final order = {for (final (i, id) in prototypes.keys.indexed) id: i};
    ranked.sort((a, b) {
      final cmp = b.fused.compareTo(a.fused);
      return cmp == 0 ? order[a.id]!.compareTo(order[b.id]!) : cmp;
    });
    final first = ranked.first;
    final other = ranked.skip(1).fold<double>(0, (a, b) => max(a, b.support));
    final features = [
      first.dense,
      first.fused - ranked[1].fused,
      first.dense - dense[1],
      first.support,
      first.support - other,
      first.support > 0 ? 1.0 : 0.0,
      first.support > 0 && first.support >= other ? 1.0 : 0.0,
    ];
    var logit = intercept;
    for (var i = 0; i < features.length; i++) {
      logit += (features[i] - mean[i]) / scale[i] * weights[i];
    }
    final confidence = 1 / (1 + exp(-logit));
    final shown = confidence >= threshold
        ? ranked
              .where((r) => first.fused - r.fused <= margin)
              .take(3)
              .map((r) => r.id)
              .toList()
        : <String>[];
    return BgeDecision(ranked, confidence, shown);
  }
}

class BgeGuideScore {
  const BgeGuideScore(this.id, this.dense, this.fused, this.support);
  final String id;
  final double dense, fused, support;
}

class BgeDecision {
  const BgeDecision(this.ranked, this.confidence, this.shown);
  final List<BgeGuideScore> ranked;
  final double confidence;
  final List<String> shown;
}

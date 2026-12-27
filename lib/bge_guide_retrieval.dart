import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'bge_tokenizer.dart';
import 'bge_ranking_policy.dart';
import 'phone_knowledge.dart';

export 'bge_ranking_policy.dart';

/// Debug-only diagnostic metadata. Never include the transcript, contacts,
/// embeddings or other user-specific values.
void logGuideRetrieval(String message) {
  if (kDebugMode) debugPrint('[GuideRetrieval] $message');
}

/// The assistant uses this only as a guide suggestion, never as an action.
/// Guide ids for a sentence. [shown] are likely enough to offer at once.
/// [related] are the closest ones whatever the confidence, best first, for
/// someone who asks to see them.
typedef GuideMatches = ({
  List<String> shown,
  List<String> related,
  bool outOfScope,
});

const noGuideMatches = (
  shown: <String>[],
  related: <String>[],
  outOfScope: false,
);
const outsideGuideScope = (
  shown: <String>[],
  related: <String>[],
  outOfScope: true,
);

abstract class NeuralGuideRetriever {
  Future<GuideMatches> search(String transcript, Map<String, int> sparse);
}

class BgeGuideRetriever implements NeuralGuideRetriever {
  BgeGuideRetriever({
    Future<List<double>?> Function(List<int>, List<int>)? embed,
  }) : _embed = embed ?? _nativeEmbed;

  final Future<List<double>?> Function(List<int>, List<int>) _embed;
  Future<_BgeAssets>? _loaded;

  static Future<List<double>?> _nativeEmbed(
    List<int> ids,
    List<int> mask,
  ) async {
    if (kIsWeb ||
        (defaultTargetPlatform != TargetPlatform.android &&
            defaultTargetPlatform != TargetPlatform.iOS)) {
      logGuideRetrieval('BGE unavailable: unsupported platform');
      return null;
    }
    final output = await const MethodChannel('anxinban/bge')
        .invokeListMethod<num>('embed', {'ids': ids, 'mask': mask});
    return output?.map((x) => x.toDouble()).toList();
  }

  static Future<_BgeAssets> _load() async {
    final raw = await rootBundle.loadString('assets/bge/index.json');
    final data = jsonDecode(raw) as Map<String, dynamic>;
    final kb = await rootBundle.load('assets/phone_knowledge/guides.json');
    final vectors = await rootBundle.load('assets/bge/prototypes.f16');
    final vocab = await rootBundle.load('assets/bge/vocab.txt');
    if (data['version'] != 4 ||
        data['model'] != 'BAAI/bge-small-zh-v1.5' ||
        data['model_revision'] != '7999e1d3359715c523056ef9478215996d62a620' ||
        sha256.convert(Uint8List.sublistView(kb)).toString() !=
            data['knowledge_sha256'] ||
        sha256.convert(Uint8List.sublistView(vectors)).toString() !=
            data['vectors_sha256'] ||
        sha256.convert(Uint8List.sublistView(vocab)).toString() !=
            data['vocab_sha256']) {
      throw const FormatException('BGE index is stale or invalid');
    }
    final tokenizer = BgeTokenizer(utf8.decode(Uint8List.sublistView(vocab)));
    return _BgeAssets(tokenizer, BgeRankingPolicy.parse(data, vectors));
  }

  @override
  Future<GuideMatches> search(
    String transcript,
    Map<String, int> sparse,
  ) async {
    try {
      final timer = Stopwatch()..start();
      logGuideRetrieval('BGE start; sparse support=${sparse.length}');
      final assets = await (_loaded ??= _load());
      final query = assets.tokenizer.padded(transcript);
      final embedding = await _embed(query.ids, query.mask);
      if (embedding == null) {
        logGuideRetrieval('BGE unavailable: empty native response');
        return noGuideMatches;
      }
      final decision = assets.policy.evaluate(embedding, sparse);
      if (decision == null) {
        logGuideRetrieval('BGE rejected: invalid embedding');
        return noGuideMatches;
      }
      if (decision.outOfScope) {
        logGuideRetrieval('BGE outside tutorial scope');
        return outsideGuideScope;
      }
      final result = decision.shown;
      if (kDebugMode) {
        final top = decision.ranked
            .take(assets.policy.topK)
            .map(
              (r) =>
                  '${r.id}(dense=${r.dense.toStringAsFixed(3)},'
                  'fused=${r.fused.toStringAsFixed(3)},'
                  'p=${decision.candidateConfidences[r.id]?.toStringAsFixed(3)})',
            );
        logGuideRetrieval(
          'BGE top=${top.join(",")} confidence=${decision.confidence.toStringAsFixed(3)} '
          'threshold=${assets.policy.threshold} secondary_threshold=${assets.policy.secondaryThreshold} accepted=${result.isNotEmpty}',
        );
      }
      logGuideRetrieval(
        'BGE result=${result.join(",")} elapsed_ms=${timer.elapsedMilliseconds}',
      );
      return (
        shown: result,
        outOfScope: false,
        related: [for (final r in decision.ranked) r.id],
      );
    } catch (error) {
      // No transcript or user-specific information in logs.
      final code = error is PlatformException ? error.code : error.runtimeType;
      logGuideRetrieval('BGE unavailable: $code');
      return noGuideMatches;
    }
  }
}

class _BgeAssets {
  const _BgeAssets(this.tokenizer, this.policy);
  final BgeTokenizer tokenizer;
  final BgeRankingPolicy policy;
}

/// The controller decides from command resolution, not positive keywords.
/// Only safety/length exclusions apply here; the ranker decides relevance.
bool allowsNeuralGuide(String transcript) =>
    neuralGuideGate(transcript) == 'eligible';

/// A fixed reason code, safe to include in debug logs.
String neuralGuideGate(String transcript) =>
    PhoneKnowledgeBase.allowsNeuralFallback(transcript)
    ? 'eligible'
    : 'blocked_by_safety_or_length';

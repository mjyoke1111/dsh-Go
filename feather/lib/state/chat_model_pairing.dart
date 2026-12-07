import 'package:dsh_client/dsh_client.dart';

/// Resolves the active [ModelInfo] from [catalog] using the explicit
/// [currentProvider]/[currentModel] or falling back to `catalog.defaultSelection`.
ModelInfo? resolveActiveModelInfo({
  required ModelCatalog? catalog,
  required String? currentProvider,
  required String? currentModel,
}) {
  if (catalog == null) return null;

  final providerId = currentProvider ?? catalog.defaultSelection?.provider;
  final modelId = currentModel ?? catalog.defaultSelection?.model;
  if (modelId == null || modelId.isEmpty) return null;

  if (providerId != null && providerId.isNotEmpty) {
    for (final group in catalog.groups) {
      if (group.id != providerId) continue;
      for (final model in group.models) {
        if (model.id == modelId) return model;
      }
    }
  }
  for (final model in catalog.models) {
    if (model.id == modelId) return model;
  }
  return null;
}

/// Returns all other models belonging to the same provider group as [active].
List<ModelInfo> sameProviderSiblingModels(ModelCatalog? catalog, ModelInfo active) {
  if (catalog == null) return const [];
  for (final group in catalog.groups) {
    if (group.id == active.provider) {
      return [
        for (final model in group.models)
          if (model.id != active.id) model,
      ];
    }
  }
  return [
    for (final model in catalog.models)
      if (model.provider == active.provider && model.id != active.id) model,
  ];
}

/// Returns `true` when [modelId] denotes a dedicated reasoning/thinking model.
bool isReasonerModelId(String modelId) {
  final lower = modelId.toLowerCase();
  return lower.contains('reasoner') || lower.contains('-r1') || lower.contains('thinking');
}

/// Strips common chat/reasoner variant suffixes so sibling models can be paired.
String stripModelPairingSuffix(String modelId) {
  var lower = modelId.toLowerCase();
  for (final suffix in const ['-reasoner', '-thinking', '-r1', '-chat']) {
    if (lower.endsWith(suffix) && lower.length > suffix.length) {
      lower = lower.substring(0, lower.length - suffix.length);
      break;
    }
  }
  return lower;
}

/// Finds the complementary DeepThink sibling model for [active] within the same provider.
ModelInfo? findPairedDeepThinkModel(ModelCatalog? catalog, ModelInfo active) {
  if (isReasonerModelId(active.id)) {
    return findPairedNonReasonerModel(catalog, active);
  }
  return findPairedReasonerModel(catalog, active);
}

/// Finds a sibling reasoning model paired with a non-reasoner [active] model.
ModelInfo? findPairedReasonerModel(ModelCatalog? catalog, ModelInfo active) {
  final candidates = [
    for (final model in sameProviderSiblingModels(catalog, active))
      if (isReasonerModelId(model.id)) model,
  ];
  if (candidates.isEmpty) return null;

  final stem = stripModelPairingSuffix(active.id);
  for (final suffix in const ['-reasoner', '-r1', '-thinking']) {
    final target = '$stem$suffix';
    for (final candidate in candidates) {
      if (candidate.id.toLowerCase() == target) return candidate;
    }
  }
  for (final candidate in candidates) {
    final id = candidate.id.toLowerCase();
    if (id.startsWith('$stem-') || id.startsWith('$stem/')) return candidate;
  }
  final slashIdx = active.id.indexOf('/');
  if (slashIdx > 0) {
    final vendorPrefix = active.id.substring(0, slashIdx + 1).toLowerCase();
    for (final candidate in candidates) {
      if (candidate.id.toLowerCase().startsWith(vendorPrefix)) return candidate;
    }
  }
  return candidates.first;
}

/// Finds a sibling non-reasoner model paired with a reasoning [active] model.
ModelInfo? findPairedNonReasonerModel(
  ModelCatalog? catalog,
  ModelInfo active, {
  bool requireCanDisableReasoning = false,
}) {
  final allNonReasoners = [
    for (final model in sameProviderSiblingModels(catalog, active))
      if (!isReasonerModelId(model.id)) model,
  ];
  if (allNonReasoners.isEmpty) return null;

  final disableable = [
    for (final model in allNonReasoners)
      if (model.efforts.isEmpty || model.efforts.any((e) => e.id == 'off')) model,
  ];
  final candidates = disableable.isNotEmpty
      ? disableable
      : (requireCanDisableReasoning ? const <ModelInfo>[] : allNonReasoners);
  if (candidates.isEmpty) return null;

  final stem = stripModelPairingSuffix(active.id);
  for (final candidate in candidates) {
    if (candidate.id.toLowerCase() == stem) return candidate;
  }
  final chatTarget = '$stem-chat';
  for (final candidate in candidates) {
    if (candidate.id.toLowerCase() == chatTarget) return candidate;
  }
  for (final candidate in candidates) {
    final id = candidate.id.toLowerCase();
    if (id.startsWith('$stem-') || id.startsWith('$stem/')) return candidate;
  }
  final slashIdx = active.id.indexOf('/');
  if (slashIdx > 0) {
    final vendorPrefix = active.id.substring(0, slashIdx + 1).toLowerCase();
    for (final candidate in candidates) {
      if (candidate.id.toLowerCase().startsWith(vendorPrefix)) return candidate;
    }
  }
  for (final candidate in candidates) {
    if (candidate.id.toLowerCase().contains('chat')) return candidate;
  }
  return candidates.first;
}

/// Chooses the preferred enabled reasoning effort for [model].
String pickEnableReasoningEffort(ModelInfo model, List<ReasoningEffort> nonOffEfforts) {
  if (nonOffEfforts.any((e) => e.id == 'medium')) return 'medium';
  final defaultEffort = model.defaultEffort;
  if (defaultEffort != null && defaultEffort.isNotEmpty && defaultEffort != 'off') {
    return defaultEffort;
  }
  return nonOffEfforts.first.id;
}

/// Default reasoning effort when switching onto a DeepThink-enabled [model].
String? defaultOnReasoningEffortFor(ModelInfo model) {
  final nonOff = [
    for (final effort in model.efforts)
      if (effort.id.isNotEmpty && effort.id != 'off') effort,
  ];
  if (nonOff.isEmpty) return model.defaultEffort;
  return pickEnableReasoningEffort(model, nonOff);
}

/// Default reasoning effort when switching DeepThink off on [model].
String? defaultOffReasoningEffortFor(ModelInfo model) {
  if (model.efforts.any((e) => e.id == 'off')) return 'off';
  return null;
}

/// Whether the current model supports toggling DeepThink via effort or sibling pairing.
///
/// Delegates directly to [computeDeepThinkToggleTarget] so the UI never renders
/// an interactive DeepThink pill that cannot toggle to a valid target.
bool canToggleDeepThinkFor({
  required ModelCatalog? catalog,
  required String? currentProvider,
  required String? currentModel,
  String? currentReasoningEffort,
}) =>
    computeDeepThinkToggleTarget(
      catalog: catalog,
      currentProvider: currentProvider,
      currentModel: currentModel,
      currentReasoningEffort: currentReasoningEffort,
    ) !=
    null;

/// Whether DeepThink is currently active for the selected model & reasoning effort.
bool isDeepThinkActiveFor({
  required ModelCatalog? catalog,
  required String? currentProvider,
  required String? currentModel,
  required String? currentReasoningEffort,
}) {
  final activeModel = resolveActiveModelInfo(
    catalog: catalog,
    currentProvider: currentProvider,
    currentModel: currentModel,
  );
  if (activeModel != null && activeModel.efforts.isNotEmpty) {
    final effort = currentReasoningEffort ?? activeModel.defaultEffort;
    return effort != null && effort.isNotEmpty && effort != 'off';
  }
  final modelId = activeModel?.id ?? currentModel ?? catalog?.defaultSelection?.model;
  if (modelId != null && modelId.isNotEmpty) {
    return isReasonerModelId(modelId);
  }
  return false;
}

/// Computes the target `(provider, model, reasoningEffort)` for toggling DeepThink,
/// or `null` when toggling is not supported for the current model.
({String provider, String model, String? reasoningEffort})? computeDeepThinkToggleTarget({
  required ModelCatalog? catalog,
  required String? currentProvider,
  required String? currentModel,
  required String? currentReasoningEffort,
}) {
  final activeModel = resolveActiveModelInfo(
    catalog: catalog,
    currentProvider: currentProvider,
    currentModel: currentModel,
  );
  if (activeModel == null) return null;

  final isActive = isDeepThinkActiveFor(
    catalog: catalog,
    currentProvider: currentProvider,
    currentModel: currentModel,
    currentReasoningEffort: currentReasoningEffort,
  );

  final nonOffEfforts = [
    for (final effort in activeModel.efforts)
      if (effort.id.isNotEmpty && effort.id != 'off') effort,
  ];

  if (nonOffEfforts.isNotEmpty) {
    if (isActive) {
      final hasOff = activeModel.efforts.any((e) => e.id == 'off');
      if (hasOff) {
        return (
          provider: activeModel.provider,
          model: activeModel.id,
          reasoningEffort: 'off',
        );
      }
      final pairedNonReasoner = findPairedNonReasonerModel(
        catalog,
        activeModel,
        requireCanDisableReasoning: !isReasonerModelId(activeModel.id),
      );
      if (pairedNonReasoner != null) {
        return (
          provider: pairedNonReasoner.provider,
          model: pairedNonReasoner.id,
          reasoningEffort: defaultOffReasoningEffortFor(pairedNonReasoner),
        );
      }
      return null;
    }

    final targetEffort = pickEnableReasoningEffort(activeModel, nonOffEfforts);
    return (
      provider: activeModel.provider,
      model: activeModel.id,
      reasoningEffort: targetEffort,
    );
  }

  final paired = findPairedDeepThinkModel(catalog, activeModel);
  if (paired == null) return null;

  final switchingToReasoner = isReasonerModelId(paired.id);
  final pairedEffort = switchingToReasoner
      ? defaultOnReasoningEffortFor(paired)
      : defaultOffReasoningEffortFor(paired);
  return (
    provider: paired.provider,
    model: paired.id,
    reasoningEffort: pairedEffort,
  );
}

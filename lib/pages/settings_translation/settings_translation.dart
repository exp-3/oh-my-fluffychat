// SPDX-FileCopyrightText: 2026 The Oh-My-FluffyChat Project
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:async';

import 'package:fluffychat/l10n/l10n.dart';
import 'package:fluffychat/utils/translation/translation_languages.dart';
import 'package:fluffychat/utils/translation/translation_models.dart';
import 'package:fluffychat/utils/translation/translation_provider_clipboard.dart';
import 'package:fluffychat/utils/translation/translation_roaming.dart';
import 'package:fluffychat/utils/translation/translation_runtime.dart';
import 'package:fluffychat/widgets/adaptive_dialogs/adaptive_dialog_action.dart';
import 'package:fluffychat/widgets/adaptive_dialogs/show_ok_cancel_alert_dialog.dart';
import 'package:fluffychat/widgets/future_loading_dialog.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:uuid/uuid.dart';

import 'cache_provider_draft.dart';
import 'settings_translation_batch_view.dart';
import 'settings_translation_provider_view.dart';
import 'settings_translation_providers.dart';
import 'settings_translation_view.dart';
import 'translation_provider_delete_dialog.dart';
import 'translation_test_feedback.dart';
import 'translation_unsaved_changes_dialog.dart';

class SettingsTranslation extends StatefulWidget {
  const SettingsTranslation({super.key});

  @override
  State<SettingsTranslation> createState() => SettingsTranslationController();
}

class SettingsTranslationController extends State<SettingsTranslation> {
  final runtime = TranslationRuntime.instance;
  late String sourceLanguage;
  late String targetLanguage;
  Future<void> _languageSave = Future.value();
  bool _cacheBusy = false;
  bool _filterSaveBusy = false;

  @override
  void initState() {
    super.initState();
    sourceLanguage = runtime.sourceLanguage;
    targetLanguage = runtime.targetLanguage;
  }

  void _saveLanguages() {
    final source = sourceLanguage;
    final target = targetLanguage;
    _languageSave = _languageSave
        .then((_) => runtime.setLanguages(source: source, target: target))
        .onError(_showSaveError);
  }

  String languageLabel(String code, L10n l10n) {
    if (code == 'auto') return l10n.translationAutoDetect;
    for (final language in translationLanguages) {
      if (language.code == code) return language.name;
    }
    return code;
  }

  void _showSaveError(Object error, StackTrace stackTrace) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(L10n.of(context).oopsSomethingWentWrong)),
    );
  }

  Future<void> toggleEnabled(bool value) async {
    if (value) {
      final l10n = L10n.of(context);
      final result = await showOkCancelAlertDialog(
        context: context,
        title: l10n.translation,
        message:
            '${l10n.translationPrivacyDetails}\n'
            '${l10n.translationFallbackPrivacyNotice}',
        okLabel: l10n.ok,
        cancelLabel: l10n.cancel,
      );
      if (result != OkCancelResult.ok || !mounted) return;
      await runtime.acceptPrivacyNotice();
    }
    if (!mounted) return;
    final changed = await runtime.setEnabled(value);
    if (changed || !mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(L10n.of(context).oopsSomethingWentWrong)),
    );
  }

  Future<void> cleanCache() async {
    if (_cacheBusy) return;
    setState(() => _cacheBusy = true);
    try {
      final operation = await showFutureLoadingDialog(
        context: context,
        future: runtime.cleanInvalidCache,
        delay: false,
      );
      if (!mounted) return;
      final result = operation.asValue?.value;
      if (result == null) return;
      final message = result.cacheExisted
          ? L10n.of(context).translationCacheCleanupResult(
              result.checked,
              result.retained,
              result.deleted,
            )
          : L10n.of(context).noTranslationCache;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(message)));
    } finally {
      if (mounted) setState(() => _cacheBusy = false);
    }
  }

  Future<void> clearCache() async {
    if (_cacheBusy) return;
    setState(() => _cacheBusy = true);
    try {
      final l10n = L10n.of(context);
      final result = await showOkCancelAlertDialog(
        context: context,
        title: l10n.clearTranslationCache,
        message: l10n.clearTranslationCacheWarning,
        okLabel: l10n.clearTranslationCache,
        cancelLabel: l10n.cancel,
        isDestructive: true,
      );
      if (result != OkCancelResult.ok || !mounted) return;
      final operation = await showFutureLoadingDialog(
        context: context,
        future: runtime.clearCache,
        delay: false,
      );
      if (!mounted || operation.isError) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(L10n.of(context).translationCacheCleared)),
      );
    } finally {
      if (mounted) setState(() => _cacheBusy = false);
    }
  }

  bool get cacheBusy => _cacheBusy;
  bool get filterSaveBusy => _filterSaveBusy;

  Future<void> changeSkipUnnecessaryTranslation(bool value) async {
    if (_filterSaveBusy) return;
    setState(() => _filterSaveBusy = true);
    try {
      await runtime.setSkipUnnecessaryTranslation(value);
    } catch (error, stackTrace) {
      _showSaveError(error, stackTrace);
    } finally {
      if (mounted) setState(() => _filterSaveBusy = false);
    }
  }

  void changeSourceLanguage(String? value) {
    if (value == null) return;
    setState(() => sourceLanguage = value);
    _saveLanguages();
  }

  void changeTargetLanguage(String? value) {
    if (value == null) return;
    setState(() => targetLanguage = value);
    _saveLanguages();
  }

  void openProviders() => context.go(SettingsTranslationProviders.location);

  void openInput() => context.go('/rooms/settings/translation/input');

  void changeScope(TranslationScope? value) {
    if (value == null) return;
    unawaited(runtime.setScope(value));
  }

  void changePreferRoomLanguage(bool? value) {
    if (value == null) return;
    unawaited(runtime.setPreferRoomLanguageForSource(value));
  }

  void changeBilingual(bool value) => unawaited(
    runtime.setDisplayMode(
      value
          ? TranslationDisplayMode.bilingual
          : TranslationDisplayMode.translatedOnly,
    ),
  );

  void changeBilingualColor(TranslationBilingualColor? value) {
    if (value == null) return;
    unawaited(runtime.setBilingualColor(value));
  }

  void changeBilingualStyle(TranslationBilingualStyle? value) {
    if (value == null) return;
    unawaited(runtime.setBilingualStyle(value));
  }

  @override
  Widget build(BuildContext context) => SettingsTranslationView(this);
}

typedef _ProviderDraftSnapshot = ({
  String name,
  String endpoint,
  String model,
  String maxRetries,
  String responseTimeout,
  TranslationProviderApiType apiType,
  TranslationReasoningEffort reasoningEffort,
  TranslationProviderPurpose purpose,
  TranslationBatchSettings batchSettings,
  bool enabled,
  bool streamResponses,
  bool useFullEndpoint,
  bool applyBatchSettingsToOthers,
});

class SettingsTranslationProvider extends StatefulWidget {
  final String? providerId;
  final TranslationRuntime? runtime;
  final Future<TranslationProviderClipboard?>? clipboardRead;

  const SettingsTranslationProvider({
    this.providerId,
    this.runtime,
    this.clipboardRead,
    super.key,
  });

  @override
  State<SettingsTranslationProvider> createState() =>
      SettingsTranslationProviderController();
}

class SettingsTranslationProviderController
    extends State<SettingsTranslationProvider> {
  TranslationRuntime get runtime =>
      widget.runtime ?? TranslationRuntime.instance;
  late final TranslationProviderConfig? existing;
  late final String providerId;
  late final TextEditingController name;
  late final TextEditingController endpoint;
  late final TextEditingController model;
  late final TextEditingController authentication;
  late final TextEditingController maxRetries;
  late final TextEditingController responseTimeout;
  late TranslationProviderApiType apiType;
  late TranslationReasoningEffort reasoningEffort;
  late TranslationProviderPurpose purpose;
  late TranslationBatchSettings batchSettings;
  late bool enabled;
  late bool streamResponses;
  late bool useFullEndpoint;
  late final CacheProviderDraft cache;
  bool applyBatchSettingsToOthers = false;
  bool testing = false;
  bool saving = false;
  bool deleting = false;
  bool _loadingCredentials = false;
  bool _credentialLoadFailed = false;
  bool _validationRequested = false;
  bool _authenticationVisible = false;
  bool _dialogOpen = false;
  bool _leaving = false;
  bool _hasEditedDraft = false;
  late final _ProviderDraftSnapshot _initialValues;
  final uploadTooltip = GlobalKey<TooltipState>();
  String _initialAuthentication = '';
  ScaffoldFeatureController<SnackBar, SnackBarClosedReason>? _testFeedback;

  bool get _busy => testing || saving || deleting;

  _ProviderDraftSnapshot get _formValues => (
    name: name.text,
    endpoint: endpoint.text,
    model: model.text,
    maxRetries: maxRetries.text,
    responseTimeout: responseTimeout.text,
    apiType: apiType,
    reasoningEffort: reasoningEffort,
    purpose: purpose,
    batchSettings: batchSettings,
    enabled: enabled,
    streamResponses: streamResponses,
    useFullEndpoint: useFullEndpoint,
    applyBatchSettingsToOthers: applyBatchSettingsToOthers,
  );

  bool get _dirty =>
      _formValues != _initialValues || _authenticationChanged || cache.isDirty;

  bool get _authenticationChanged =>
      authentication.text != _initialAuthentication;

  @override
  void initState() {
    super.initState();
    existing = _findProvider(widget.providerId);
    providerId = existing?.id ?? const Uuid().v4();
    name = TextEditingController(text: existing?.name ?? '');
    final savedModel = existing?.isCache == false ? existing : null;
    endpoint = TextEditingController(
      text: savedModel?.endpoint.toString() ?? '',
    );
    model = TextEditingController(text: existing?.model ?? '');
    authentication = TextEditingController();
    maxRetries = TextEditingController(
      text:
          (savedModel?.maxRetries ??
                  TranslationProviderConfig.defaultMaxRetries)
              .toString(),
    );
    responseTimeout = TextEditingController(
      text:
          (savedModel?.responseTimeoutSeconds ??
                  TranslationProviderConfig.defaultResponseTimeoutSeconds)
              .toString(),
    );
    apiType = existing?.apiType ?? TranslationProviderApiType.chatCompletions;
    reasoningEffort =
        existing?.reasoningEffort ?? TranslationReasoningEffort.unspecified;
    purpose = savedModel?.purpose ?? TranslationProviderPurpose.all;
    batchSettings =
        savedModel?.batchSettings ?? runtime.preferences.legacyBatchSettings;
    enabled = existing?.enabled ?? true;
    streamResponses =
        savedModel?.streamResponses ??
        TranslationProviderConfig.defaultStreamResponses;
    useFullEndpoint = savedModel?.useFullEndpoint ?? false;
    cache = CacheProviderDraft(
      existing?.cacheConfig ?? const TranslationRoamingConfig(),
    );
    _initialValues = _formValues;
    if (existing != null) {
      _loadingCredentials = true;
      unawaited(loadCredentials());
      return;
    }
    if (widget.providerId != null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_offerClipboardImport());
    });
  }

  bool get _canOfferClipboardImport =>
      mounted &&
      !_leaving &&
      !_busy &&
      !_dialogOpen &&
      !_hasEditedDraft &&
      _isCurrentPage;

  bool get _isCurrentPage {
    var route = ModalRoute.of(context);
    if (route == null) return false;
    while (route != null) {
      final navigator = route.navigator;
      if (!route.isCurrent || navigator == null) return false;
      route = ModalRoute.of(navigator.context);
    }
    return true;
  }

  Future<void> _offerClipboardImport() async {
    if (!_canOfferClipboardImport) return;
    final clipboardRead =
        widget.clipboardRead ?? TranslationProviderClipboard.read();
    final clipboard = await clipboardRead;
    if (!mounted || clipboard == null || !_canOfferClipboardImport) return;
    final provider = clipboard.provider;
    final l10n = L10n.of(context);
    if (!supportsApiType(provider.apiType)) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(l10n.translationRoamingWebUnsupported)),
      );
      return;
    }
    _dialogOpen = true;
    final bool? accepted;
    try {
      accepted = await showAdaptiveDialog<bool>(
        context: context,
        builder: (context) => AlertDialog.adaptive(
          title: Text(l10n.translationImportProviderConfig),
          scrollable: true,
          content: Text(l10n.translationImportProviderConfirm(provider.name)),
          actions: [
            AdaptiveDialogAction(
              onPressed: () => Navigator.of(context).pop(false),
              child: Text(l10n.cancel),
            ),
            AdaptiveDialogAction(
              onPressed: () => Navigator.of(context).pop(true),
              child: Text(l10n.importNow),
            ),
          ],
        ),
      );
    } finally {
      _dialogOpen = false;
    }
    if (accepted != true || !_canOfferClipboardImport) return;
    _fillClipboardDraft(clipboard);
    formChanged();
  }

  void _fillClipboardDraft(TranslationProviderClipboard clipboard) {
    final provider = clipboard.provider;
    name.text = provider.name;
    enabled = provider.enabled;
    apiType = provider.apiType;
    authentication.text = clipboard.authentication;
    final cacheConfig = provider.cacheConfig;
    if (cacheConfig != null) {
      cache.fillConnection(cacheConfig);
      cache.psk.text = clipboard.preSharedKey;
      return;
    }
    endpoint.text = provider.endpoint.toString();
    model.text = provider.model;
    maxRetries.text = provider.maxRetries.toString();
    responseTimeout.text = provider.responseTimeoutSeconds.toString();
    reasoningEffort = provider.reasoningEffort;
    purpose = provider.purpose;
    batchSettings = provider.batchSettings;
    streamResponses = provider.streamResponses;
    useFullEndpoint = provider.useFullEndpoint;
  }

  Future<void> loadCredentials() async {
    if (!_loadingCredentials) setState(() => _loadingCredentials = true);
    try {
      final savedCacheType = existing?.apiType.cacheType;
      if (savedCacheType != null) {
        final value = await runtime.readCacheSecrets(providerId);
        if (!mounted) return;
        cache.setSavedKey(value.preSharedKey);
        final savedAuthentication = switch (savedCacheType) {
          TranslationRoamingType.redis => value.redisPassword,
          TranslationRoamingType.upstash => value.restToken,
        };
        authentication.text = _initialAuthentication = savedAuthentication;
        _credentialLoadFailed = false;
        return;
      }
      final value = await runtime.preferences.readAuthentication(providerId);
      if (!mounted) return;
      authentication.text = _initialAuthentication = value ?? '';
      _credentialLoadFailed = false;
    } catch (_) {
      if (!mounted) return;
      _credentialLoadFailed = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(L10n.of(context).oopsSomethingWentWrong)),
        );
      });
    } finally {
      if (mounted) setState(() => _loadingCredentials = false);
    }
  }

  TranslationProviderConfig? _findProvider(String? id) {
    if (id == null) return null;
    for (final provider in runtime.providers) {
      if (provider.id == id) return provider;
    }
    return null;
  }

  @override
  void dispose() {
    name.dispose();
    endpoint.dispose();
    model.dispose();
    authentication.dispose();
    maxRetries.dispose();
    responseTimeout.dispose();
    cache.dispose();
    super.dispose();
  }

  TranslationProviderConfig? get _draftConfig {
    final cacheType = apiType.cacheType;
    final priority = existing?.priority;
    if (cacheType != null) {
      final cacheConfig = cache.config(cacheType, enabled: enabled);
      if (cacheConfig == null) return null;
      return TranslationProviderConfig.cache(
        id: providerId,
        name: name.text.trim(),
        cacheConfig: cacheConfig,
        enabled: enabled,
        priority: priority,
      );
    }
    final uri = Uri.tryParse(endpoint.text.trim());
    if (uri == null) return null;
    return TranslationProviderConfig(
      id: providerId,
      name: name.text.trim(),
      endpoint: uri,
      useFullEndpoint: useFullEndpoint,
      protocol: apiType.protocol!,
      reasoningEffort: reasoningEffort,
      model: model.text.trim(),
      maxRetries: int.tryParse(maxRetries.text.trim()) ?? -1,
      responseTimeoutSeconds: int.tryParse(responseTimeout.text.trim()) ?? -1,
      purpose: purpose,
      batchSettings: batchSettings,
      enabled: enabled,
      streamResponses: streamResponses,
      priority: priority,
    );
  }

  TranslationProviderConfig? get config {
    if (!isCache && (!retriesValid || !timeoutValid)) return null;
    final value = _draftConfig;
    if (value == null || !value.isValid) return null;
    final cacheConfig = value.cacheConfig;
    if (cacheConfig != null &&
        enabled &&
        cacheConfig.supportedOnPlatform &&
        (!cacheConfig.isValid ||
            !_cacheSecrets(cacheConfig.type).isValidFor(cacheConfig))) {
      return null;
    }
    return value;
  }

  TranslationRoamingSecrets _cacheSecrets(TranslationRoamingType type) =>
      TranslationRoamingSecrets(
        redisPassword: type == TranslationRoamingType.redis
            ? authentication.text
            : '',
        restToken: type == TranslationRoamingType.upstash
            ? authentication.text
            : '',
        preSharedKey: cache.psk.text.trim(),
      );

  void formChanged() {
    _hasEditedDraft = true;
    _clearTestFeedback();
    setState(() {});
  }

  void _returnToProviders() {
    if (!mounted || _leaving) return;
    _leaving = true;
    context.go(SettingsTranslationProviders.location);
  }

  Future<void> requestExit() async {
    if (_busy || _dialogOpen || _leaving) return;
    if (!_dirty) {
      _returnToProviders();
      return;
    }
    _dialogOpen = true;
    final TranslationUnsavedChangesAction? action;
    try {
      action = await showTranslationUnsavedChangesDialog(context);
    } finally {
      _dialogOpen = false;
    }
    if (!mounted) return;
    switch (action) {
      case TranslationUnsavedChangesAction.save:
        await save();
      case TranslationUnsavedChangesAction.discard:
        _returnToProviders();
      case null:
        break;
    }
  }

  void _clearTestFeedback() {
    _testFeedback?.close();
    _testFeedback = null;
  }

  void _showTestFeedback({required String message, Object? error}) {
    final feedback = showTranslationTestFeedback(
      context,
      message: message,
      error: error,
      secrets: [authentication.text, cache.psk.text],
    );
    _testFeedback = feedback;
    unawaited(
      feedback.closed.then((_) {
        if (identical(_testFeedback, feedback)) _testFeedback = null;
      }),
    );
  }

  Future<void> test() async {
    if (!canTest) return;
    _clearTestFeedback();
    final value = config;
    final cacheConfig = value?.cacheConfig;
    if (value == null ||
        (!isCache && _modelKeyRequired) ||
        (cacheConfig != null &&
            (!cacheConfig.isValid ||
                !_cacheSecrets(cacheConfig.type).isValidFor(cacheConfig)))) {
      _showTestFeedback(message: _validationMessage);
      return;
    }
    setState(() => testing = true);
    try {
      switch (cacheConfig) {
        case null:
          await runtime.testProvider(value, authentication.text);
        case final TranslationRoamingConfig cacheConfig:
          await runtime.testRoaming(
            cacheConfig,
            _cacheSecrets(cacheConfig.type),
          );
      }
      if (!mounted) return;
      _showTestFeedback(
        message: isCache
            ? L10n.of(context).translationRoamingTestPassed
            : L10n.of(context).translationProviderTestPassed,
      );
    } catch (error) {
      if (!mounted) return;
      _showTestFeedback(
        message: L10n.of(context).oopsSomethingWentWrong,
        error: error,
      );
    } finally {
      if (mounted) setState(() => testing = false);
    }
  }

  Future<void> save() async {
    if (_busy || _dialogOpen || _leaving) return;
    if (_loadingCredentials) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(L10n.of(context).loadingPleaseWait)),
      );
      return;
    }
    final value = config;
    if (value == null || !_canSaveCredentials) {
      if (isCache) setState(() => _validationRequested = true);
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(_validationMessage)));
      return;
    }
    setState(() => saving = true);
    try {
      if (!value.isCache &&
          value.endpoint.scheme == 'http' &&
          (existing?.isCache != false ||
              value.requestEndpoint != existing!.requestEndpoint)) {
        final l10n = L10n.of(context);
        _dialogOpen = true;
        final OkCancelResult? result;
        try {
          result = await showOkCancelAlertDialog(
            context: context,
            title: l10n.warning,
            message: l10n.translationProviderHttpWarning,
            okLabel: l10n.translationProviderHttpSaveAnyway,
            cancelLabel: l10n.cancel,
          );
        } finally {
          _dialogOpen = false;
        }
        if (result != OkCancelResult.ok || !mounted) return;
      }
      final cacheType = value.apiType.cacheType;
      final cacheSecrets =
          cacheType != null &&
              !_credentialLoadFailed &&
              (_authenticationChanged || cache.keyChanged)
          ? _cacheSecrets(cacheType)
          : null;
      await runtime.saveProvider(
        value,
        apiKey: !value.isCache && _authenticationChanged
            ? authentication.text
            : null,
        cacheSecrets: cacheSecrets,
        applyBatchSettingsToOthers:
            !value.isCache && applyBatchSettingsToOthers,
      );
      if (!mounted) return;
      _returnToProviders();
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(L10n.of(context).oopsSomethingWentWrong)),
      );
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  Future<void> delete() async {
    final provider = existing;
    if (provider == null || _busy || _dialogOpen || _leaving) return;
    final l10n = L10n.of(context);
    _dialogOpen = true;
    final bool confirmed;
    try {
      confirmed = await confirmTranslationProviderDeletion(
        context,
        provider.name,
      );
    } finally {
      _dialogOpen = false;
    }
    if (!confirmed || !mounted) return;
    setState(() => deleting = true);
    try {
      await runtime.deleteProvider(provider.id);
      if (!mounted) return;
      _returnToProviders();
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.oopsSomethingWentWrong)));
    } finally {
      if (mounted) setState(() => deleting = false);
    }
  }

  bool get canSave =>
      !_busy &&
      !_loadingCredentials &&
      _canSaveCredentials &&
      (isCache || config != null);

  bool get _canSaveCredentials => isCache
      ? !_credentialLoadFailed || (!enabled && apiType == existing?.apiType)
      : !_modelKeyRequired;

  bool get canTest =>
      !_busy &&
      !_loadingCredentials &&
      (!isCache || (enabled && !unsupportedCache && !_credentialLoadFailed));

  bool get _modelKeyRequired =>
      existing?.isCache != false && authentication.text.trim().isEmpty;

  String get _validationMessage => isCache
      ? L10n.of(context).invalidInput
      : L10n.of(context).translationProviderIncomplete;

  bool get busy => _busy;
  bool get loadingCredentials => _loadingCredentials;
  bool get credentialLoadFailed => isCache && _credentialLoadFailed;
  bool get invalidCacheInput => _validationRequested && config == null;
  bool get authenticationVisible => _authenticationVisible;
  bool get authenticationEnabled =>
      !_busy && !_loadingCredentials && !credentialLoadFailed;
  bool get isCache => apiType.cacheType != null;
  bool get unsupportedCache => !supportsApiType(apiType);
  bool get cacheFieldsDisabled =>
      _busy || _loadingCredentials || _credentialLoadFailed;
  Set<TranslationProviderPurpose> get availablePurposes =>
      apiType.supportedPurposes;
  TranslationProviderPurpose get displayedPurpose =>
      availablePurposes.length == 1 ? availablePurposes.single : purpose;
  TranslationProtocol get protocol => apiType.protocol!;
  bool get providerMissing => widget.providerId != null && existing == null;
  bool get retriesValid => _numberInRange(
    maxRetries.text,
    0,
    TranslationProviderConfig.maxAllowedRetries,
  );
  bool get timeoutValid => _numberInRange(
    responseTimeout.text,
    TranslationProviderConfig.minResponseTimeoutSeconds,
    TranslationProviderConfig.maxResponseTimeoutSeconds,
  );

  bool _numberInRange(String text, int min, int max) {
    final value = int.tryParse(text.trim());
    return value != null && value >= min && value <= max;
  }

  Uri? get previewEndpoint {
    if (isCache) return null;
    final draft = _draftConfig;
    if (draft == null ||
        !draft.endpoint.hasScheme ||
        draft.endpoint.host.isEmpty) {
      return null;
    }
    return draft.requestEndpoint;
  }

  void changeUseFullEndpoint(bool? value) {
    if (value == null) return;
    useFullEndpoint = value;
    formChanged();
  }

  bool supportsApiType(TranslationProviderApiType value) =>
      value.cacheType != TranslationRoamingType.redis ||
      const TranslationRoamingConfig().supportedOnPlatform;

  void changeApiType(TranslationProviderApiType? value) {
    if (value == null || value == apiType) return;
    if (!supportsApiType(value) && existing?.apiType != value) return;
    apiType = value;
    _authenticationVisible = false;
    if (isCache) cache.prepareKey();
    formChanged();
  }

  void changePurpose(TranslationProviderPurpose? value) {
    if (value == null || value == purpose) return;
    purpose = value;
    formChanged();
  }

  void changeEnabled(bool value) {
    enabled = value;
    formChanged();
  }

  void changeStreamResponses(bool value) {
    streamResponses = value;
    formChanged();
  }

  void changeCacheTls(bool? value) {
    if (value == null) return;
    cache.tls = value;
    formChanged();
  }

  void changeCacheReadOnly(bool? value) {
    if (value == null) return;
    cache.readOnly = value;
    formChanged();
  }

  void toggleCacheKeyVisibility() =>
      setState(() => cache.pskVisible = !cache.pskVisible);

  void generateCacheKey() {
    cache.psk.text = TranslationRoamingCrypto.generatePreSharedKey();
    formChanged();
  }

  Future<void> copyCacheKey() async {
    try {
      await Clipboard.setData(ClipboardData(text: cache.psk.text.trim()));
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(L10n.of(context).copiedToClipboard)),
      );
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(L10n.of(context).oopsSomethingWentWrong)),
      );
    }
  }

  bool get uploadNeedsSave => _dirty || !cache.hasSavedKey;

  void showUploadHint() => uploadTooltip.currentState?.ensureTooltipVisible();

  bool get canUpload =>
      !cacheFieldsDisabled &&
      !unsupportedCache &&
      enabled &&
      !cache.readOnly &&
      !uploadNeedsSave &&
      runtime.canUploadLocalTranslationsTo(providerId);

  void openUpload() => unawaited(
    context.push(
      SettingsTranslationProviders.providerLocation(providerId, upload: true),
    ),
  );

  Future<void> editBatchSettings() async {
    if (_busy || _dialogOpen || _leaving) return;
    _dialogOpen = true;
    final TranslationBatchDraft? result;
    try {
      result = await showDialog<TranslationBatchDraft>(
        context: context,
        builder: (_) => SettingsTranslationBatch(
          settings: batchSettings,
          applyToOthers: applyBatchSettingsToOthers,
        ),
      );
    } finally {
      _dialogOpen = false;
    }
    if (result == null || !mounted) return;
    batchSettings = result.settings;
    applyBatchSettingsToOthers = result.applyToOthers;
    formChanged();
  }

  void changeReasoningEffort(TranslationReasoningEffort? value) {
    if (value == null) return;
    reasoningEffort = value;
    formChanged();
  }

  void toggleAuthenticationVisibility() =>
      setState(() => _authenticationVisible = !_authenticationVisible);

  void onPopInvoked(bool didPop, Object? result) {
    if (!didPop) unawaited(requestExit());
  }

  @override
  Widget build(BuildContext context) => SettingsTranslationProviderView(this);
}

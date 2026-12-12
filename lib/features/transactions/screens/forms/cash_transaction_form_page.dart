import 'package:flutter/material.dart';

import 'package:moneyfy/components/formatters/thousands_input_formatter.dart';
import 'package:moneyfy/design_system/context_extensions.dart';
import 'package:moneyfy/db/app_database.dart';
import 'package:moneyfy/features/portfolio/models/asset_item.dart';
import 'package:moneyfy/features/portfolio/services/market_data_service.dart';
import 'package:moneyfy/features/sync/services/sync_service.dart';
import 'package:moneyfy/utils/display_currency.dart';
import 'package:moneyfy/utils/input_validators.dart';
import 'package:moneyfy/components/forms/form_design.dart';
import 'package:moneyfy/components/section_card.dart';

const _cashTransactionTypes = ['입금', '출금', '환전', '이체'];

class _CashLedgerCopy {
  const _CashLedgerCopy({required this.amountLabel});

  final String amountLabel;
}

class CashTransactionFormPage extends StatefulWidget {
  const CashTransactionFormPage({
    super.key,
    required this.assetId,
    required this.holdingId,
    this.holdingClientId,
    this.item,
    this.defaultName,
    this.defaultType,
    this.assetsFutureForTesting,
    this.exchangeRateLoaderForTesting,
  });

  final int assetId;
  final int holdingId;
  final String? holdingClientId;
  final TransactionItem? item;
  final String? defaultName;
  final String? defaultType;
  final Future<List<AssetItem>>? assetsFutureForTesting;
  final Future<double?> Function()? exchangeRateLoaderForTesting;

  @override
  State<CashTransactionFormPage> createState() =>
      _CashTransactionFormPageState();
}

class _CashTransactionFormPageState extends State<CashTransactionFormPage> {
  late final TextEditingController dateController;
  late final TextEditingController typeController;
  late final TextEditingController amountController;
  late final TextEditingController exchangeRateController;
  List<_CashAccountOption> cashAccountOptions = const [];
  late int selectedSourceHoldingId;
  int? selectedTransferTargetHoldingId;
  int? selectedExchangeTargetHoldingId;
  late bool includeInCalculations;
  bool isSaving = false;
  String? selectedTransferTargetClientId;
  final _inputErrors = <TextEditingController, String>{};
  Map<int, double> _originalCashDeltas = const {};
  bool _hasLoadedCashAccountOptions = false;
  bool _isLoadingExchangeRate = false;
  bool _hasEditedExchangeRate = false;

  @override
  void initState() {
    super.initState();
    final item = widget.item;
    final defaultType = widget.defaultType;
    dateController = TextEditingController(text: item?.date ?? _todayText());
    typeController = TextEditingController(
      text:
          item?.type ??
          (_cashTransactionTypes.contains(defaultType) ? defaultType : '입금'),
    );
    final amount = item?.amount ?? '';
    amountController = TextEditingController(
      text: ThousandsInputFormatter.format(
        item?.ledgerAction == 'fx_in'
            ? ''
            : item?.type == '환전' || item?.type == '이체'
            ? amount.replaceFirst(RegExp(r'^-'), '')
            : amount,
      ),
    );
    exchangeRateController = TextEditingController();
    amountController.addListener(_handlePreviewInputChanged);
    exchangeRateController.addListener(_handlePreviewInputChanged);
    selectedSourceHoldingId = item?.holdingId ?? widget.holdingId;
    includeInCalculations = item?.includeInCalculations ?? true;
    _loadCashAccountOptions();
  }

  Future<double?> _fetchCurrentExchangeRate() async {
    try {
      final rate = await MarketDataService.instance.refreshUsdKrwRate();
      if (rate != null && rate.isFinite && rate > 0) return rate;
    } catch (_) {
      // Keep the last stored rate available when the refresh fails.
    }
    return AppDatabase.instance.fetchLatestExchangeRate();
  }

  Future<void> _fillDefaultExchangeRate() async {
    if (!_hasLoadedCashAccountOptions ||
        typeController.text.trim() != '환전' ||
        !includeInCalculations ||
        _isLoadingExchangeRate ||
        _hasEditedExchangeRate ||
        exchangeRateController.text.isNotEmpty) {
      return;
    }

    _isLoadingExchangeRate = true;
    try {
      final loader =
          widget.exchangeRateLoaderForTesting ?? _fetchCurrentExchangeRate;
      final rate = await loader();
      if (mounted &&
          !_hasEditedExchangeRate &&
          rate != null &&
          rate.isFinite &&
          rate > 0) {
        exchangeRateController.text = ThousandsInputFormatter.format(
          _numberText(rate),
        );
      }
    } catch (_) {
      // The rate can still be entered manually.
    } finally {
      _isLoadingExchangeRate = false;
    }
  }

  String _todayText() {
    final now = DateTime.now();
    final year = now.year.toString().padLeft(4, '0');
    final month = now.month.toString().padLeft(2, '0');
    final day = now.day.toString().padLeft(2, '0');
    return '$year.$month.$day';
  }

  @override
  void dispose() {
    dateController.dispose();
    typeController.dispose();
    amountController.removeListener(_handlePreviewInputChanged);
    amountController.dispose();
    exchangeRateController.removeListener(_handlePreviewInputChanged);
    exchangeRateController.dispose();
    super.dispose();
  }

  void _handlePreviewInputChanged() {
    if (mounted) {
      setState(() {});
    }
  }

  Widget _inputField(
    TextEditingController controller,
    String label, {
    String? unit,
    TextInputType? keyboardType,
    bool groupThousands = false,
  }) {
    return MoneyfyFormField(
      label: label,
      unit: unit,
      controller: controller,
      keyboardType: keyboardType,
      groupThousands: groupThousands,
      errorText: _inputErrors[controller],
      onChanged: (_) {
        if (_inputErrors.containsKey(controller)) {
          setState(() => _inputErrors.remove(controller));
        }
      },
    );
  }

  Future<void> _save() async {
    if (isSaving || typeController.text.trim().isEmpty) return;
    final transactionType = typeController.text.trim();
    final dateValidation = MoneyfyInputValidators.date(dateController.text);
    final amountValidation = MoneyfyInputValidators.decimal(
      amountController.text,
      fieldName: '금액',
      allowZero: false,
    );
    final errors = <TextEditingController, String>{
      dateController: ?dateValidation.message,
      amountController: ?amountValidation.message,
    };
    if (errors.isNotEmpty) {
      if (transactionType == '이자') {
        setState(() => _inputErrors.addAll(errors));
      } else {
        _showValidationMessage(errors.values.first);
      }
      return;
    }

    if (includeInCalculations &&
        transactionType == '이체' &&
        selectedTransferTargetHoldingId == null) {
      _showValidationMessage('이체할 현금 계좌를 선택해 주세요.');
      return;
    }

    InputValidationResult<double>? exchangeRateValidation;
    if (includeInCalculations && transactionType == '환전') {
      exchangeRateValidation = MoneyfyInputValidators.decimal(
        exchangeRateController.text,
        fieldName: '환율',
        allowZero: false,
      );
      if (!exchangeRateValidation.isValid) {
        _showValidationMessage(exchangeRateValidation.message!);
        return;
      }
    }

    final amountText = _numberText(amountValidation.value!);
    final exchangeRateText = exchangeRateValidation == null
        ? ''
        : _numberText(exchangeRateValidation.value!);
    final displayAmount = ThousandsInputFormatter.format(amountText);
    final displayExchangeRate = ThousandsInputFormatter.format(
      exchangeRateText,
    );

    if (dateController.text.trim() != dateValidation.value ||
        amountController.text.trim() != displayAmount ||
        (exchangeRateValidation != null &&
            exchangeRateController.text.trim() != displayExchangeRate)) {
      setState(() {
        dateController.text = dateValidation.value!;
        amountController.text = displayAmount;
        if (exchangeRateValidation != null) {
          exchangeRateController.text = displayExchangeRate;
        }
      });
    }

    setState(() {
      isSaving = true;
    });

    try {
      final currentSourceOption = _selectedSourceOption;
      final currentHoldingId = await _resolveCurrentHoldingId();
      final currentAssetId = currentSourceOption?.assetId ?? widget.assetId;
      final transferTargetHoldingId =
          includeInCalculations && transactionType == '이체'
          ? await _resolveTransferTargetHoldingId()
          : null;
      final exchangeTarget = includeInCalculations && transactionType == '환전'
          ? _exchangeTargetAccount(_exchangeTargetOptions(currentSourceOption))
          : null;
      final exchangeTargetHoldingId = exchangeTarget == null
          ? null
          : await AppDatabase.instance.resolveCashHoldingId(
              holdingId: exchangeTarget.holdingId,
              clientId: exchangeTarget.clientId,
            );
      if (exchangeTarget != null && exchangeTargetHoldingId == null) {
        throw StateError('환전 대상 현금 계좌를 찾을 수 없습니다.');
      }
      final item = widget.item;
      final name =
          (item?.name ?? currentSourceOption?.name ?? widget.defaultName ?? '')
              .trim();
      final transactionName = name.isEmpty ? transactionType : name;
      if (!includeInCalculations && item == null) {
        await AppDatabase.instance.createTransaction(
          assetId: currentAssetId,
          holdingId: currentHoldingId,
          date: dateValidation.value!,
          type: transactionType,
          name: transactionName,
          amount: amountText,
          quantity: '',
          includeInCalculations: false,
        );
      } else if (item == null && transactionType == '이체') {
        await AppDatabase.instance.createCashTransfer(
          assetId: currentAssetId,
          sourceHoldingId: currentHoldingId,
          targetHoldingId: transferTargetHoldingId!,
          date: dateValidation.value!,
          name: transactionName,
          amount: amountText,
        );
      } else if (item == null && transactionType == '환전') {
        await AppDatabase.instance.createCashExchange(
          assetId: currentAssetId,
          sourceHoldingId: currentHoldingId,
          targetHoldingId: exchangeTargetHoldingId,
          date: dateValidation.value!,
          name: transactionName,
          amount: amountText,
          exchangeRate: exchangeRateValidation!.value!,
        );
      } else if (item == null) {
        await AppDatabase.instance.createTransaction(
          assetId: currentAssetId,
          holdingId: currentHoldingId,
          date: dateValidation.value!,
          type: transactionType,
          name: transactionName,
          amount: amountText,
          quantity: '',
          includeInCalculations: includeInCalculations,
        );
      } else {
        await AppDatabase.instance.updateTransactionItem(
          TransactionItem(
            id: item.id,
            clientId: item.clientId,
            assetId: currentAssetId,
            holdingId: currentHoldingId,
            date: dateValidation.value!,
            type: transactionType,
            name: transactionName,
            amount: amountText,
            quantity: transactionType == '환전' ? exchangeRateText : '',
            counterpartyHoldingId:
                transferTargetHoldingId ?? exchangeTargetHoldingId,
            ledgerEventId: item.ledgerEventId,
            ledgerLineId: item.ledgerLineId,
            ledgerKind: item.ledgerKind,
            ledgerAction: item.ledgerAction,
            legacySourceTable: item.legacySourceTable,
            legacySourceId: item.legacySourceId,
            includeInCalculations: includeInCalculations,
            flowCategory: item.flowCategory,
          ),
        );
      }

      if (SyncService.instance.canSync) {
        await SyncService.instance.syncNow(
          reason: 'cash_transaction_form_save',
        );
      }

      if (!mounted) return;
      Navigator.of(context).pop(true);
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('저장에 실패했습니다: $error')));
    } finally {
      if (mounted) {
        setState(() {
          isSaving = false;
        });
      }
    }
  }

  String _numberText(double value) {
    return value % 1 == 0 ? value.toStringAsFixed(0) : value.toString();
  }

  double? get _previewAmount {
    final amount = _parseFormNumber(amountController.text);
    return amount != null && amount.isFinite && amount > 0 ? amount : null;
  }

  double? _cashExchangeDepositAmount(double? amount, String? currencyCode) {
    final rate = _parseFormNumber(exchangeRateController.text);
    if (amount == null || rate == null || !rate.isFinite || rate <= 0) {
      return null;
    }

    final depositAmount = switch (currencyCode) {
      'KRW' => amount / rate,
      'USD' => amount * rate,
      _ => 0.0,
    };
    return depositAmount.isFinite && depositAmount > 0 ? depositAmount : null;
  }

  double? _parseFormNumber(String value) {
    return double.tryParse(value.replaceAll(',', '').trim());
  }

  double _balanceBeforeTransaction(_CashAccountOption account) {
    final originalDelta = _originalCashDeltas[account.holdingId];
    if (originalDelta != null) return account.balance - originalDelta;

    final item = widget.item;
    if (item == null ||
        !item.includeInCalculations ||
        item.ledgerEventId != null ||
        item.holdingId != account.holdingId) {
      return account.balance;
    }
    final existingAmount = _parseFormNumber(item.amount)?.abs() ?? 0;
    return switch (item.type.trim()) {
      '출금' ||
      'withdraw' ||
      'withdrawal' ||
      '이체' ||
      'transfer' ||
      '환전' ||
      'exchange' => account.balance + existingAmount,
      '입금' ||
      'deposit' ||
      '이자' ||
      'interest' => account.balance - existingAmount,
      _ => account.balance,
    };
  }

  void _showValidationMessage(String message) {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  Future<int> _resolveCurrentHoldingId() async {
    final selectedById = await AppDatabase.instance.resolveCashHoldingId(
      holdingId: selectedSourceHoldingId,
      clientId: _selectedSourceOption?.clientId,
    );
    if (selectedById != null) return selectedById;

    final holdingById = await AppDatabase.instance.resolveCashHoldingId(
      holdingId: widget.holdingId,
      clientId: widget.holdingClientId,
    );
    if (holdingById != null) return holdingById;

    final clientId = widget.holdingClientId;
    if (clientId != null && clientId.trim().isNotEmpty) {
      final holdingByClientId = await AppDatabase.instance
          .fetchHoldingByClientId(clientId);
      if (holdingByClientId?.id != null) return holdingByClientId!.id!;
    }

    throw StateError('현금 계좌를 찾을 수 없습니다.');
  }

  Future<int> _resolveTransferTargetHoldingId() async {
    final selectedId = selectedTransferTargetHoldingId;
    if (selectedId == null) {
      throw StateError('이체 대상 현금 계좌를 선택해 주세요.');
    }
    final selectedOption = cashAccountOptions
        .where((option) => option.holdingId == selectedId)
        .firstOrNull;
    final resolvedId = await AppDatabase.instance.resolveCashHoldingId(
      holdingId: selectedId,
      clientId: selectedOption?.clientId ?? selectedTransferTargetClientId,
    );
    if (resolvedId != null) return resolvedId;
    throw StateError('이체 대상 현금 계좌를 찾을 수 없습니다.');
  }

  Future<void> _loadCashAccountOptions() async {
    HoldingItem? loadedSourceHolding;
    final clientId = widget.holdingClientId;
    if (widget.assetsFutureForTesting == null) {
      loadedSourceHolding = await AppDatabase.instance.fetchHoldingById(
        widget.holdingId,
      );
      if (loadedSourceHolding == null &&
          clientId != null &&
          clientId.trim().isNotEmpty) {
        loadedSourceHolding = await AppDatabase.instance.fetchHoldingByClientId(
          clientId,
        );
      }
    }
    final assets = widget.assetsFutureForTesting == null
        ? await AppDatabase.instance.fetchAssetsForTrading()
        : await widget.assetsFutureForTesting!;
    final options = assets
        .expand(
          (asset) => asset.holdings
              .where((holding) => (holding.id ?? 0) < 0)
              .map(
                (holding) => _CashAccountOption(
                  assetId: holding.assetId ?? asset.id ?? widget.assetId,
                  holdingId: holding.id!,
                  clientId: holding.clientId,
                  name: holding.name,
                  assetName: asset.displayName,
                  currencyCode: holding.currencyCode,
                  exchangeRate: holding.exchangeRate,
                  balance: holding.quantity,
                ),
              ),
        )
        .toList(growable: false);

    var initialSourceSelection = loadedSourceHolding?.id ?? widget.holdingId;
    double? originalExchangeSourceAmount;
    int? initialSelection;
    int? initialExchangeTarget;
    if (widget.item != null && widget.item!.id != null) {
      if (widget.item!.type.trim() == '이체') {
        initialSourceSelection =
            await AppDatabase.instance.fetchLinkedCashTransferSourceHoldingId(
              widget.item!.id!.abs(),
            ) ??
            initialSourceSelection;
        initialSelection = await AppDatabase.instance
            .fetchLinkedCashTransferCounterpartyHoldingId(
              widget.item!.id!.abs(),
            );
      }
      if (widget.item!.type.trim() == '환전') {
        final eventId = widget.item!.ledgerEventId ?? widget.item!.id!.abs();
        final accounts = await AppDatabase.instance.fetchCashExchangeAccounts(
          eventId,
        );
        initialExchangeTarget = accounts?.targetHoldingId;
        if (widget.item!.ledgerAction == 'fx_in') {
          initialSourceSelection =
              accounts?.sourceHoldingId ?? initialSourceSelection;
          originalExchangeSourceAmount = accounts?.sourceAmount;
        }
        final exchangeRate = await AppDatabase.instance
            .fetchLinkedCashExchangeRate(eventId);
        if (mounted &&
            !_hasEditedExchangeRate &&
            exchangeRate != null &&
            exchangeRate > 0) {
          exchangeRateController.text = ThousandsInputFormatter.format(
            exchangeRate.toString(),
          );
        }
      }
    }
    final initialTargetClientId = initialSelection == null
        ? null
        : options
              .where((option) => option.holdingId == initialSelection)
              .firstOrNull
              ?.clientId;
    final eventId = widget.item?.ledgerEventId;
    final originalCashDeltas =
        eventId != null && widget.item!.includeInCalculations
        ? await AppDatabase.instance.fetchLedgerCashDeltas(eventId)
        : const <int, double>{};

    if (!mounted) return;
    setState(() {
      _hasLoadedCashAccountOptions = true;
      cashAccountOptions = options;
      _originalCashDeltas = originalCashDeltas;
      selectedSourceHoldingId = initialSourceSelection;
      selectedTransferTargetHoldingId = initialSelection;
      selectedTransferTargetClientId = initialTargetClientId;
      selectedExchangeTargetHoldingId = initialExchangeTarget;
      if (originalExchangeSourceAmount != null &&
          amountController.text.isEmpty) {
        amountController.text = ThousandsInputFormatter.format(
          _numberText(originalExchangeSourceAmount),
        );
      }
      if (initialSelection != null) {
        typeController.text = '이체';
      }
    });
    _fillDefaultExchangeRate();
  }

  _CashAccountOption? get _selectedSourceOption {
    for (final option in cashAccountOptions) {
      if (option.holdingId == selectedSourceHoldingId) return option;
    }
    return null;
  }

  List<_CashAccountOption> _transferTargetOptions() {
    final sourceOption = _selectedSourceOption;
    return cashAccountOptions
        .where(
          (option) =>
              option.holdingId != selectedSourceHoldingId &&
              (sourceOption == null ||
                  option.currencyCode == sourceOption.currencyCode),
        )
        .toList(growable: false);
  }

  String? _exchangeTargetCurrency(_CashAccountOption? source) =>
      switch (source?.currencyCode) {
        'KRW' => 'USD',
        'USD' => 'KRW',
        _ => null,
      };

  List<_CashAccountOption> _exchangeTargetOptions(_CashAccountOption? source) {
    final currency = _exchangeTargetCurrency(source);
    if (source == null || currency == null) return const [];

    // The first eligible account matches the exchange save query's default.
    return cashAccountOptions
        .where(
          (account) =>
              account.assetId == source.assetId &&
              account.currencyCode == currency,
        )
        .toList(growable: false);
  }

  _CashAccountOption? _exchangeTargetAccount(
    List<_CashAccountOption> options,
  ) =>
      options
          .where(
            (account) => account.holdingId == selectedExchangeTargetHoldingId,
          )
          .firstOrNull ??
      options.firstOrNull;

  String _formatCashAccountBalance(_CashAccountOption option) =>
      MoneyfyDisplayCurrencySettings.formatAmountFromSource(
        option.balance,
        sourceCurrency: option.currencyCode,
        exchangeRate: option.exchangeRate,
      );

  String _formatCashAccountSubtitle(_CashAccountOption option) =>
      '${option.currencyCode} · ${_formatCashAccountBalance(option)}';

  MoneyfyFlowEndpoint _accountSummary(
    BuildContext context,
    _CashAccountOption? account, {
    String placeholder = '—',
    String? placeholderDetails,
    bool alignRight = false,
    bool canSelect = false,
    bool showAssetInName = false,
    double? balanceChange,
    String? pendingAssetName,
    String? pendingCurrency,
  }) {
    final textAlign = alignRight ? TextAlign.right : TextAlign.left;
    final title = account?.name ?? placeholder;
    final assetName = showAssetInName
        ? account?.assetName ?? pendingAssetName
        : null;
    final name = MoneyfyAssetTitle(
      name: title,
      assetName: assetName,
      textAlign: textAlign,
    );
    final currency = account?.currencyCode ?? pendingCurrency;
    final initialBalance = account == null
        ? 0.0
        : _balanceBeforeTransaction(account);
    final showsBalancePreview =
        balanceChange != null &&
        currency != null &&
        (initialBalance + balanceChange).isFinite;
    final details = switch (account) {
      null => placeholderDetails,
      _CashAccountOption option when !showAssetInName =>
        '${option.assetName} · ${_formatCashAccountSubtitle(option)}',
      _CashAccountOption option when !showsBalancePreview =>
        _formatCashAccountBalance(option),
      _ => null,
    };
    final summary = Column(
      crossAxisAlignment: alignRight
          ? CrossAxisAlignment.end
          : CrossAxisAlignment.start,
      children: [
        if (canSelect)
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.expand_more_rounded, size: 16),
              SizedBox(width: context.spacing.xs),
              Flexible(child: name),
            ],
          )
        else
          name,
        if (details != null)
          Text(details, style: context.typography.meta, textAlign: textAlign),
      ],
    );
    return (
      summary: summary,
      equation: showsBalancePreview
          ? MoneyfyBalanceEquation(
              balance: initialBalance,
              change: balanceChange,
              currency: currency,
              alignment: alignRight
                  ? Alignment.centerRight
                  : Alignment.centerLeft,
            )
          : null,
    );
  }

  MoneyfyFlowEndpoint _transferTargetField(
    BuildContext context,
    double? balanceChange,
  ) {
    final account = cashAccountOptions
        .where((option) => option.holdingId == selectedTransferTargetHoldingId)
        .firstOrNull;
    final options = _transferTargetOptions();
    return _targetAccountField(
      context,
      label: '이체 대상 선택',
      options: options,
      account: account,
      balanceChange: balanceChange,
      onChanged: (value) {
        final selected = cashAccountOptions
            .where((option) => option.holdingId == value)
            .firstOrNull;
        setState(() {
          selectedTransferTargetHoldingId = value;
          selectedTransferTargetClientId = selected?.clientId;
        });
      },
    );
  }

  MoneyfyFlowEndpoint _targetAccountField(
    BuildContext context, {
    required String label,
    required List<_CashAccountOption> options,
    required _CashAccountOption? account,
    required ValueChanged<int> onChanged,
    double? balanceChange,
  }) {
    final target = _accountSummary(
      context,
      account,
      placeholder: label,
      alignRight: true,
      canSelect: options.isNotEmpty,
      showAssetInName: true,
      balanceChange: balanceChange,
    );
    return (
      summary: MoneyfySelectionField<int>(
        label: label,
        options: [
          for (final option in options)
            MoneyfySelectionOption<int>(
              value: option.holdingId,
              title: option.title,
              subtitle: _formatCashAccountSubtitle(option),
              meta: option.currencyCode,
            ),
        ],
        value: account?.holdingId,
        trigger: Semantics(label: '대상 현금 계좌', child: target.summary),
        onChanged: onChanged,
      ),
      equation: target.equation,
    );
  }

  MoneyfyFlowEndpoint _exchangeTargetSummary(
    BuildContext context,
    _CashAccountOption? source,
    double? balanceChange,
  ) {
    final currency = _exchangeTargetCurrency(source);
    final options = includeInCalculations
        ? _exchangeTargetOptions(source)
        : const <_CashAccountOption>[];
    final target = _exchangeTargetAccount(options);
    if (options.length > 1) {
      return _targetAccountField(
        context,
        label: '환전 대상 선택',
        options: options,
        account: target,
        balanceChange: balanceChange,
        onChanged: (value) =>
            setState(() => selectedExchangeTargetHoldingId = value),
      );
    }
    final placeholder = !includeInCalculations
        ? '입금 없음'
        : currency == null
        ? '—'
        : '$currency 현금 계좌';
    final endpoint = _accountSummary(
      context,
      target,
      placeholder: placeholder,
      alignRight: true,
      showAssetInName: true,
      balanceChange: balanceChange,
      pendingCurrency: currency,
      pendingAssetName: includeInCalculations && currency != null
          ? source?.assetName
          : null,
      placeholderDetails: includeInCalculations && currency != null
          ? '저장 시 생성'
          : null,
    );
    return (
      summary: Semantics(label: '대상 현금 계좌', child: endpoint.summary),
      equation: endpoint.equation,
    );
  }

  _CashLedgerCopy _ledgerCopyFor(String type) {
    return switch (type) {
      '입금' => const _CashLedgerCopy(amountLabel: '입금 금액'),
      '이자' => const _CashLedgerCopy(amountLabel: '이자 금액'),
      '출금' => const _CashLedgerCopy(amountLabel: '출금 금액'),
      '이체' => const _CashLedgerCopy(amountLabel: '이체 금액'),
      '환전' => const _CashLedgerCopy(amountLabel: '환전할 원천 금액'),
      _ => const _CashLedgerCopy(amountLabel: '금액'),
    };
  }

  @override
  Widget build(BuildContext context) {
    final transactionType = typeController.text.trim();
    final isFixedEdit =
        widget.item != null && _cashTransactionTypes.contains(transactionType);
    final isFixedEntry =
        widget.item == null &&
        _cashTransactionTypes.contains(widget.defaultType);
    final showsTypePicker = !isFixedEdit && !isFixedEntry;
    final isInterest = transactionType == '이자';
    final isTransfer = transactionType == '이체';
    final isExchange = transactionType == '환전';
    final ledgerCopy = _ledgerCopyFor(transactionType);
    final sourceOption = _selectedSourceOption;
    final balanceAmount = includeInCalculations ? _previewAmount : null;
    final sourceBalanceChange = switch (transactionType) {
      '입금' => balanceAmount,
      '출금' || '이체' || '환전' => balanceAmount == null ? null : -balanceAmount,
      _ => null,
    };
    final exchangeDepositAmount = isExchange
        ? _cashExchangeDepositAmount(balanceAmount, sourceOption?.currencyCode)
        : null;
    final source = _accountSummary(
      context,
      sourceOption,
      showAssetInName: _cashTransactionTypes.contains(transactionType),
      balanceChange: sourceBalanceChange,
    );
    final sourceSummary = Semantics(label: '원천 현금 계좌', child: source.summary);
    return MoneyfyFormScaffold(
      title: isFixedEdit
          ? '$transactionType 수정'
          : isFixedEntry
          ? '$transactionType 추가'
          : widget.item == null
          ? '현금 거래 추가'
          : '현금 거래 수정',
      actionLabel: isInterest ? '이자 기록 저장' : '저장',
      actionEnabled:
          widget.item?.ledgerAction != 'fx_in' || _hasLoadedCashAccountOptions,
      isSaving: isSaving,
      onSave: _save,
      children: [
        MoneyfyFormSection(
          title: showsTypePicker ? '거래 설정' : null,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (showsTypePicker) ...[
                MoneyfyChoiceWrap<String>(
                  options: [
                    ..._cashTransactionTypes,
                    if (widget.item?.type.trim() == '이자') '이자',
                  ],
                  value: typeController.text.trim(),
                  labelBuilder: (type) => type,
                  onChanged: (value) {
                    setState(() {
                      typeController.text = value;
                      _inputErrors.clear();
                      if (value != '이체') {
                        selectedTransferTargetHoldingId = null;
                        selectedTransferTargetClientId = null;
                      }
                    });
                    _fillDefaultExchangeRate();
                  },
                ),
                SizedBox(height: context.spacing.sm + context.spacing.xs / 4),
              ],
              _CashCalculationToggle(
                value: includeInCalculations,
                onChanged: (value) {
                  setState(() {
                    includeInCalculations = value;
                  });
                  _fillDefaultExchangeRate();
                },
              ),
            ],
          ),
        ),
        Padding(
          padding: EdgeInsets.only(bottom: context.spacing.md),
          child: SectionCard(
            dense: true,
            child: isTransfer || isExchange
                ? MoneyfyFlowRow(
                    source: (summary: sourceSummary, equation: source.equation),
                    target: isTransfer
                        ? _transferTargetField(context, balanceAmount)
                        : _exchangeTargetSummary(
                            context,
                            sourceOption,
                            exchangeDepositAmount,
                          ),
                  )
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      sourceSummary,
                      if (source.equation case final equation?) ...[
                        SizedBox(height: context.spacing.xs),
                        equation,
                      ],
                    ],
                  ),
          ),
        ),
        MoneyfyFormSection(
          title: '거래 내용',
          child: Column(
            children: [
              _inputField(dateController, '날짜'),
              _inputField(
                amountController,
                ledgerCopy.amountLabel,
                unit: isInterest ? sourceOption?.currencyCode : null,
                groupThousands: true,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
              ),
              if (includeInCalculations && isExchange)
                MoneyfyFormField(
                  label: '환율',
                  controller: exchangeRateController,
                  groupThousands: true,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  onChanged: (_) => _hasEditedExchangeRate = true,
                ),
            ],
          ),
        ),
      ],
    );
  }
}

class _CashCalculationToggle extends StatelessWidget {
  const _CashCalculationToggle({required this.value, required this.onChanged});

  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    return SwitchListTile.adaptive(
      value: value,
      onChanged: onChanged,
      contentPadding: EdgeInsets.zero,
      title: Text(
        '포트폴리오 계산에 반영',
        style: Theme.of(context).textTheme.titleMedium,
      ),
      subtitle: Text(
        value ? '현금 잔액과 연결 거래에 반영됩니다.' : '거래 내역에만 기록되고 현금 잔액은 변하지 않습니다.',
      ),
    );
  }
}

class _CashAccountOption {
  const _CashAccountOption({
    required this.assetId,
    required this.holdingId,
    required this.clientId,
    required this.name,
    required this.assetName,
    required this.currencyCode,
    required this.exchangeRate,
    required this.balance,
  });

  final int assetId;
  final int holdingId;
  final String? clientId;
  final String name;
  final String assetName;
  final String currencyCode;
  final double exchangeRate;
  final double balance;

  String get title => '$assetName · $name';
}

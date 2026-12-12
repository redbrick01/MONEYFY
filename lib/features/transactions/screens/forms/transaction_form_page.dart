import 'package:moneyfy/navigation/moneyfy_navigation.dart';
import 'package:moneyfy/components/forms/market_search_field.dart';
import 'package:moneyfy/components/formatters/thousands_input_formatter.dart';

import 'package:flutter/material.dart';

import 'package:moneyfy/features/portfolio/services/market_instrument_search.dart';
import 'package:moneyfy/design_system/context_extensions.dart';
import 'package:moneyfy/db/app_database.dart';
import 'package:moneyfy/features/portfolio/models/asset_item.dart';
import 'package:moneyfy/features/portfolio/services/market_data_service.dart';

import 'package:moneyfy/features/sync/services/sync_service.dart';
import 'package:moneyfy/utils/display_currency.dart';
import 'package:moneyfy/utils/input_validators.dart';
import 'package:moneyfy/utils/number_formatters.dart';
import 'package:moneyfy/components/forms/form_design.dart';
import 'package:moneyfy/components/section_card.dart';

const _transactionTypes = ['매수', '매도', '배당', '이자'];
const _incomeTransactionTypes = {'배당', '이자'};

class _InvestmentLedgerCopy {
  const _InvestmentLedgerCopy({
    required this.amountLabel,
    required this.quantityLabel,
  });

  final String amountLabel;
  final String quantityLabel;
}

enum InstrumentTradeSide {
  buy('매수'),
  sell('매도');

  const InstrumentTradeSide(this.label);
  final String label;
}

class TransactionFormPage extends StatefulWidget {
  const TransactionFormPage({
    super.key,
    required int this.assetId,
    required this.holdingId,
    this.holdingClientId,
    this.item,
    this.defaultName,
    this.defaultType,
    this.assetBuyMode = false,
    this.lockHolding = false,
    this.assetsFutureForTesting,
    this.buyFxRateLoaderForTesting,
  }) : fixedInstrument = null,
       tradeSide = null;

  const TransactionFormPage.forInstrument({
    super.key,
    required MarketSearchResult instrument,
    required InstrumentTradeSide side,
    this.assetId,
    this.holdingId,
    this.holdingClientId,
    this.assetsFutureForTesting,
    this.buyFxRateLoaderForTesting,
  }) : fixedInstrument = instrument,
       tradeSide = side,
       item = null,
       assetBuyMode = false,
       lockHolding = false,
       defaultName = null,
       defaultType = null;

  final MarketSearchResult? fixedInstrument;
  final InstrumentTradeSide? tradeSide;
  final int? assetId;
  final int? holdingId;
  final String? holdingClientId;
  final TransactionItem? item;
  final String? defaultName;
  final String? defaultType;
  final bool assetBuyMode;
  final bool lockHolding;
  final Future<List<AssetItem>>? assetsFutureForTesting;
  final Future<double?> Function()? buyFxRateLoaderForTesting;

  @override
  State<TransactionFormPage> createState() => _TransactionFormPageState();
}

class _TransactionFormPageState extends State<TransactionFormPage> {
  late Future<List<AssetItem>> _assetsFuture;
  late final TextEditingController dateController;
  late final TextEditingController typeController;
  late final TextEditingController amountController;
  late final TextEditingController quantityController;
  late final TextEditingController buyFxRateController;
  late final TextEditingController realizedProfitController;
  late final TextEditingController searchController;
  int? selectedHoldingId;
  int? selectedIncomeAccount;
  late bool includeInCalculations;
  late bool useManualRealizedProfit;
  bool isSaving = false;
  String? searchMessage;
  MarketSearchResult? _selectedMarketResult;
  MarketSearchResult? _requestedUnitPriceFor;
  double? _loadedUnitPrice;
  bool _hasEditedAmount = false;
  Map<int, double> _originalCashDeltas = const {};
  int? selectedMarketAssetId;
  bool _hasFilledBuyFxRate = false;
  bool _didRequestBuyFxRate = false;
  double? _defaultBuyFxRate;
  String? _defaultBuyFxRateSource;
  final _inputErrors = <TextEditingController, String>{};
  late final _inputFocusNodes = {
    for (final controller in [
      dateController,
      amountController,
      quantityController,
      buyFxRateController,
      realizedProfitController,
    ])
      controller: FocusNode(),
  };

  @override
  void initState() {
    super.initState();
    final item = widget.item;
    _selectedMarketResult = widget.fixedInstrument;
    selectedMarketAssetId = widget.assetId;
    dateController = TextEditingController(text: item?.date ?? _todayText());
    typeController = TextEditingController(
      text:
          widget.tradeSide?.label ??
          (widget.assetBuyMode
              ? '매수'
              : item?.type ??
                    (_transactionTypes.contains(widget.defaultType)
                        ? widget.defaultType
                        : '매수')),
    );
    amountController = TextEditingController(
      text: ThousandsInputFormatter.format(item?.amount ?? ''),
    );
    quantityController = TextEditingController(
      text: ThousandsInputFormatter.format(item?.quantity ?? ''),
    );
    buyFxRateController = TextEditingController(
      text: item?.fxRate == null
          ? ''
          : ThousandsInputFormatter.format(_numberText(item!.fxRate!)),
    );
    realizedProfitController = TextEditingController(
      text:
          item?.realizedProfitSource == 'manual' &&
              item?.realizedProfitAmount != null
          ? ThousandsInputFormatter.format(
              _numberText(item!.realizedProfitAmount!),
            )
          : '',
    );
    searchController = TextEditingController();
    amountController.addListener(_handlePreviewInputChanged);
    quantityController.addListener(_handlePreviewInputChanged);
    buyFxRateController.addListener(_handleBuyFxRateChanged);
    selectedHoldingId = item?.holdingId ?? widget.holdingId;
    if (item != null && _incomeTransactionTypes.contains(item.type.trim())) {
      selectedIncomeAccount = item.counterpartyHoldingId?.abs() ?? 0;
    }
    includeInCalculations = item?.includeInCalculations ?? true;
    useManualRealizedProfit = item?.realizedProfitSource == 'manual';
    _assetsFuture = _loadAssets();
  }

  Future<List<AssetItem>> _loadAssets() async {
    final assets =
        await (widget.assetsFutureForTesting ??
            AppDatabase.instance.fetchAssetsForTrading());
    final item = widget.item;
    final eventId = item?.ledgerEventId;
    if (eventId != null && item!.includeInCalculations) {
      _originalCashDeltas = await AppDatabase.instance.fetchLedgerCashDeltas(
        eventId,
      );
    }
    return assets;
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
    for (final node in _inputFocusNodes.values) {
      node.dispose();
    }
    dateController.dispose();
    typeController.dispose();
    amountController.removeListener(_handlePreviewInputChanged);
    quantityController.removeListener(_handlePreviewInputChanged);
    buyFxRateController.removeListener(_handleBuyFxRateChanged);
    amountController.dispose();
    quantityController.dispose();
    buyFxRateController.dispose();
    realizedProfitController.dispose();
    searchController.dispose();
    super.dispose();
  }

  void _handlePreviewInputChanged() {
    if (mounted) {
      setState(() {});
    }
  }

  void _handleBuyFxRateChanged() {
    if (buyFxRateController.text.isNotEmpty) _hasFilledBuyFxRate = true;
    _handlePreviewInputChanged();
  }

  void _showInputErrors(Map<TextEditingController, String> errors) {
    setState(() => _inputErrors.addAll(errors));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final controller = errors.keys.first;
      final field = GlobalObjectKey(controller).currentContext;
      if (field != null) {
        _inputFocusNodes[controller]?.requestFocus();
        Scrollable.ensureVisible(field, alignment: 0.35);
      }
    });
  }

  void _clearInputError(TextEditingController controller) {
    if (_inputErrors.containsKey(controller)) {
      setState(() => _inputErrors.remove(controller));
    }
  }

  Widget _inputField(
    TextEditingController controller,
    String label, {
    String? unit,
    String? helperText,
    String? errorText,
    TextInputType? keyboardType,
    bool groupThousands = false,
  }) {
    return MoneyfyFormField(
      key: GlobalObjectKey(controller),
      label: label,
      unit: unit,
      helperText: helperText,
      controller: controller,
      focusNode: _inputFocusNodes[controller],
      errorText: _inputErrors[controller] ?? errorText,
      onChanged: (_) {
        if (controller == amountController) _hasEditedAmount = true;
        _clearInputError(controller);
      },
      keyboardType: keyboardType,
      groupThousands: groupThousands,
    );
  }

  InputValidationResult<double>? _validateBuyFxRate(HoldingItem? holding) {
    if (!_requiresBuyFxRate(holding) ||
        (!includeInCalculations && buyFxRateController.text.trim().isEmpty)) {
      return null;
    }
    return MoneyfyInputValidators.decimal(
      buyFxRateController.text,
      fieldName: '매수 환율',
      allowZero: false,
    );
  }

  InputValidationResult<double>? _validateManualRealizedProfit() {
    if (typeController.text.trim() != '매도' || !useManualRealizedProfit) {
      return null;
    }
    return MoneyfyInputValidators.decimal(
      realizedProfitController.text,
      fieldName: '실현손익',
      allowNegative: true,
    );
  }

  String? _sellQuantityError(HoldingItem? holding, double? requested) {
    if (!includeInCalculations ||
        holding == null ||
        requested == null ||
        !requested.isFinite ||
        requested <= 0) {
      return null;
    }
    final available = _sellableQuantityFor(holding);
    return exceedsAvailableQuantity(requested: requested, available: available)
        ? '매도 가능 수량을 초과했습니다 (최대 ${formatPlainQuantity(available)}).'
        : null;
  }

  Future<void> _selectIncomeAccount(int value) async {
    if (!mounted) return;
    if (value == 0 && selectedIncomeAccount != 0) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('수입만 기록'),
          content: const Text('이 금액을 현금 계좌에 이미 입금으로 기록했나요?'),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('취소'),
            ),
            TextButton(
              onPressed: () => Navigator.of(context).pop(true),
              child: const Text('이미 기록했어요'),
            ),
          ],
        ),
      );
      if (!mounted || confirmed != true) return;
    }
    setState(() => selectedIncomeAccount = value);
  }

  Future<void> _save(
    String transactionType,
    HoldingItem? displayedHolding,
    int? incomeAccountId,
  ) async {
    if (isSaving || transactionType.isEmpty) return;
    final requiresQuantity = transactionType == '매수' || transactionType == '매도';
    final dateValidation = MoneyfyInputValidators.date(dateController.text);
    final amountValidation =
        requiresQuantity && amountController.text.trim().isEmpty
        ? const InputValidationResult<double>.invalid('단가를 입력해 주세요.')
        : MoneyfyInputValidators.decimal(
            amountController.text,
            fieldName: requiresQuantity ? '단가' : '금액',
            allowZero: false,
          );
    final quantityValidation = MoneyfyInputValidators.decimal(
      quantityController.text,
      fieldName: '수량',
      allowZero: false,
    );
    final fxValidation = _validateBuyFxRate(displayedHolding);
    final realizedProfitValidation = _validateManualRealizedProfit();
    final errors = <TextEditingController, String>{
      dateController: ?dateValidation.message,
      amountController: ?amountValidation.message,
      if (requiresQuantity)
        quantityController:
            ?(quantityValidation.message ??
            (transactionType == '매도'
                ? _sellQuantityError(displayedHolding, quantityValidation.value)
                : null)),
      buyFxRateController: ?fxValidation?.message,
      realizedProfitController: ?realizedProfitValidation?.message,
    };
    if (errors.isNotEmpty) {
      _showInputErrors(errors);
      return;
    }
    final tracksIncome =
        includeInCalculations &&
        _incomeTransactionTypes.contains(transactionType);
    if (tracksIncome && incomeAccountId == null) {
      _showValidationMessage('수입 입금 계좌를 선택해 주세요.');
      return;
    }

    final amountText = _numberText(amountValidation.value!);
    final displayAmount = ThousandsInputFormatter.format(amountText);
    final quantityText = requiresQuantity
        ? _numberText(quantityValidation.value!)
        : '';

    if (dateController.text.trim() != dateValidation.value ||
        amountController.text.trim() != displayAmount) {
      setState(() {
        dateController.text = dateValidation.value!;
        amountController.text = displayAmount;
      });
    }

    final manualRealizedProfitAmount = realizedProfitValidation?.value;
    if (manualRealizedProfitAmount != null) {
      final realizedProfitText = ThousandsInputFormatter.format(
        _numberText(manualRealizedProfitAmount),
      );
      if (realizedProfitController.text.trim() != realizedProfitText) {
        setState(() {
          realizedProfitController.text = realizedProfitText;
        });
      }
    }

    setState(() {
      isSaving = true;
    });

    try {
      final item = widget.item;
      final fixed = widget.fixedInstrument != null;
      final displayedAssets = await _assetsFuture;
      final assets = fixed
          ? await AppDatabase.instance.fetchAssetsForTrading()
          : displayedAssets;
      if (fixed && widget.holdingId == null) {
        final displayed = _assetForMarketResult(
          displayedAssets,
          widget.fixedInstrument!,
        );
        final latest = _assetForMarketResult(assets, widget.fixedInstrument!);
        if (displayed?.id == null ||
            displayed!.id != latest?.id ||
            displayed.clientId != latest?.clientId) {
          throw StateError('거래할 자산군을 다시 확인해 주세요.');
        }
      }
      final currentHolding = await _resolveCurrentHolding(assets);
      final selectedMarketResult = _selectedMarketResult;
      final name =
          (item?.name ??
                  selectedMarketResult?.name ??
                  currentHolding?.name ??
                  widget.defaultName ??
                  '')
              .trim();
      final transactionName = name.isEmpty ? transactionType : name;
      final marketAsset = selectedMarketResult == null
          ? null
          : _assetForMarketResult(assets, selectedMarketResult);
      if (currentHolding == null &&
          selectedMarketResult != null &&
          transactionType != '매수') {
        _showValidationMessage('새 종목은 최초 매수로 추가해 주세요.');
        return;
      }
      final currentAssetId =
          currentHolding?.assetId ?? marketAsset?.id ?? widget.assetId;
      if (currentAssetId == null) throw StateError('거래할 자산군을 선택해 주세요.');
      int? savedHoldingId = currentHolding?.id;
      if (!mounted) return;
      final validatedFxRate = _validateBuyFxRate(currentHolding);
      if (validatedFxRate?.message case final message?) {
        _showInputErrors({buyFxRateController: message});
        return;
      }
      final tradeFxRate = validatedFxRate?.value;
      if (tradeFxRate != null) {
        final fxRateText = ThousandsInputFormatter.format(
          _numberText(tradeFxRate),
        );
        if (buyFxRateController.text.trim() != fxRateText) {
          setState(() {
            buyFxRateController.text = fxRateText;
          });
        }
      }
      if (item == null) {
        if (currentHolding == null && selectedMarketResult != null) {
          final initialQuote =
              _selectedQuotePrice(selectedMarketResult) ??
              (await MarketDataService.instance.fetchSnapshot(
                selectedMarketResult.asMarketQuote(),
              )).currentPriceValue;
          if (!mounted) return;
          savedHoldingId = await AppDatabase.instance
              .createHoldingWithInitialBuy(
                assetId: currentAssetId,
                currencyCode: selectedMarketResult.currencyCode,
                exchangeCode: selectedMarketResult.currencyCode == 'USD'
                    ? selectedMarketResult.exchangeCode
                    : '',
                holdingName: selectedMarketResult.name,
                symbol: selectedMarketResult.symbol,
                currentPrice: initialQuote ?? 0,
                note: '',
                date: dateValidation.value!,
                transactionName: transactionName,
                amount: amountText,
                quantity: quantityText,
                includeInCalculations: includeInCalculations,
                tradeFxRate: tradeFxRate,
              );
        } else {
          final currentHoldingId = currentHolding?.id;
          if (currentHoldingId == null) {
            throw StateError('보유 종목 정보를 찾을 수 없습니다.');
          }
          await AppDatabase.instance.createTransaction(
            assetId: currentAssetId,
            holdingId: currentHoldingId,
            incomeCashAccountId: tracksIncome && (incomeAccountId ?? 0) > 0
                ? incomeAccountId
                : null,
            date: dateValidation.value!,
            type: transactionType,
            name: transactionName,
            amount: amountText,
            quantity: quantityText,
            includeInCalculations: includeInCalculations,
            manualRealizedProfitAmount: manualRealizedProfitAmount,
            tradeFxRate: tradeFxRate,
          );
        }
      } else {
        final currentHoldingId = currentHolding?.id;
        if (currentHoldingId == null) {
          throw StateError('보유 종목 정보를 찾을 수 없습니다.');
        }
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
            quantity: quantityText,
            unitPrice: item.unitPrice,
            quantityValue: item.quantityValue,
            grossAmount: item.grossAmount,
            cashFlowAmount: item.cashFlowAmount,
            realizedProfitAmount:
                manualRealizedProfitAmount ?? item.realizedProfitAmount,
            realizedProfitSource: manualRealizedProfitAmount == null
                ? 'auto'
                : 'manual',
            fxRate: tradeFxRate,
            counterpartyHoldingId: -(incomeAccountId ?? 0),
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

      final savedHolding = fixed
          ? await AppDatabase.instance.fetchHoldingById(savedHoldingId!)
          : null;
      if (SyncService.instance.canSync) {
        await SyncService.instance.syncNow(reason: 'transaction_form_save');
      }

      if (!mounted) return;
      if (fixed) {
        Navigator.of(context).pop(savedHolding);
      } else {
        Navigator.of(context).pop(true);
      }
    } on InsufficientSellQuantityError catch (error) {
      if (mounted) _showInputErrors({quantityController: error.message});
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

  _InvestmentLedgerCopy _ledgerCopyFor(String type) {
    return switch (type) {
      '매수' => const _InvestmentLedgerCopy(
        amountLabel: '매수 단가',
        quantityLabel: '매수 수량',
      ),
      '매도' => const _InvestmentLedgerCopy(
        amountLabel: '매도 단가',
        quantityLabel: '매도 수량',
      ),
      '배당' => const _InvestmentLedgerCopy(
        amountLabel: '배당 금액',
        quantityLabel: '수량',
      ),
      '이자' => const _InvestmentLedgerCopy(
        amountLabel: '이자 금액',
        quantityLabel: '수량',
      ),
      _ => const _InvestmentLedgerCopy(amountLabel: '금액', quantityLabel: '수량'),
    };
  }

  String _numberText(double value) {
    return value % 1 == 0 ? value.toStringAsFixed(0) : value.toString();
  }

  double? _parseFormNumber(String value) {
    return double.tryParse(value.replaceAll(',', '').trim());
  }

  double? _selectedQuotePrice(MarketSearchResult? result) {
    final price = result?.currentPrice;
    if (price != null && price.isFinite && price > 0) return price;
    return identical(_requestedUnitPriceFor, result) ? _loadedUnitPrice : null;
  }

  void _updateDefaultAmount(HoldingItem? holding, {required bool isTrade}) {
    if (widget.item != null || _hasEditedAmount) return;
    final result = _selectedMarketResult;
    final price = isTrade
        ? [_selectedQuotePrice(result), holding?.currentPrice]
              .whereType<double>()
              .where((price) => price.isFinite && price > 0)
              .firstOrNull
        : null;
    final text = price == null
        ? ''
        : ThousandsInputFormatter.format(_numberText(price));
    final lookup =
        isTrade &&
        price == null &&
        result != null &&
        !identical(_requestedUnitPriceFor, result);
    if (amountController.text == text && !lookup) return;

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          _hasEditedAmount ||
          !identical(result, _selectedMarketResult)) {
        return;
      }
      if (amountController.text != text) {
        amountController.text = text;
        if (text.isNotEmpty) _clearInputError(amountController);
      }
      if (lookup) _loadTradeUnitPrice(result);
    });
  }

  Future<void> _loadTradeUnitPrice(MarketSearchResult result) async {
    if (identical(_requestedUnitPriceFor, result)) return;
    _requestedUnitPriceFor = result;
    _loadedUnitPrice = null;
    final quote = await MarketDataService.instance.fetchSnapshot(
      result.asMarketQuote(),
    );
    if (!mounted ||
        !identical(_selectedMarketResult, result) ||
        !identical(_requestedUnitPriceFor, result) ||
        !quote.hasPrice) {
      return;
    }
    setState(() => _loadedUnitPrice = quote.currentPriceValue);
  }

  bool _requiresBuyFxRate(HoldingItem? holding) {
    final currencyCode =
        holding?.currencyCode ?? _selectedMarketResult?.currencyCode;
    return typeController.text.trim() == '매수' && currencyCode == 'USD';
  }

  Future<({double? rate, String source})> _fetchBuyFxRate() async {
    try {
      final rate = await MarketDataService.instance.refreshUsdKrwRate();
      if (rate != null && rate.isFinite && rate > 0) {
        return (rate: rate, source: '현재 조회 환율');
      }
    } catch (_) {
      // The stored rate is still available when the refresh fails.
    }
    return (
      rate: await AppDatabase.instance.fetchLatestExchangeRate(),
      source: '마지막 저장 환율',
    );
  }

  Future<void> _ensureDefaultBuyFxRate() async {
    if (!mounted || _hasFilledBuyFxRate) return;
    final defaultRate = _defaultBuyFxRate;
    if (defaultRate != null) {
      buyFxRateController.text = ThousandsInputFormatter.format(
        _numberText(defaultRate),
      );
      _clearInputError(buyFxRateController);
      return;
    }
    if (_didRequestBuyFxRate) return;
    _didRequestBuyFxRate = true;
    try {
      final loadRate = widget.buyFxRateLoaderForTesting;
      final result = loadRate == null
          ? await _fetchBuyFxRate()
          : (rate: await loadRate(), source: '현재 조회 환율');
      final rate = result.rate;
      if (mounted &&
          !_hasFilledBuyFxRate &&
          rate != null &&
          rate.isFinite &&
          rate > 0) {
        setState(() {
          _defaultBuyFxRate = rate;
          _defaultBuyFxRateSource = result.source;
        });
      }
    } catch (_) {
      // The field remains available for manual entry.
    }
  }

  HoldingItem? _settlementCashHoldingFor(
    List<AssetItem> assets,
    int? assetId,
    String? currencyCode,
  ) {
    if (assetId == null || currencyCode == null) return null;
    for (final asset in assets) {
      if (asset.id != assetId) continue;
      return asset.holdings
          .where(
            (candidate) =>
                (candidate.id ?? 0) < 0 &&
                candidate.currencyCode == currencyCode,
          )
          .firstOrNull;
    }
    return null;
  }

  double? _settlementAmount() {
    final unitPrice = _parseFormNumber(amountController.text);
    final quantity = _parseFormNumber(quantityController.text);
    if (unitPrice == null ||
        !unitPrice.isFinite ||
        unitPrice <= 0 ||
        quantity == null ||
        !quantity.isFinite ||
        quantity <= 0) {
      return null;
    }
    final amount = estimateTradeSettlementAmount(
      unitPrice: unitPrice,
      quantity: quantity,
    );
    return amount.isFinite && amount > 0 ? amount : null;
  }

  double _settlementStartingBalance(
    HoldingItem? account,
    HoldingItem? holding,
  ) {
    if (account == null) return 0;
    final originalDelta = _originalCashDeltas[account.id];
    if (originalDelta != null) return account.quantity - originalDelta;

    final item = widget.item;
    if (item == null ||
        !item.includeInCalculations ||
        item.ledgerEventId != null ||
        holding == null ||
        item.holdingId != holding.id) {
      return account.quantity;
    }
    final amount = item.displayTotalAmount.abs();
    return switch (item.type.trim()) {
      '매수' => account.quantity + amount,
      '매도' => account.quantity - amount,
      '배당' when item.counterpartyHoldingId?.abs() != account.id?.abs() =>
        account.quantity,
      _ => account.quantity - (item.cashFlowAmount ?? 0),
    };
  }

  MoneyfyBalanceEquation? _dividendDepositEquation(
    HoldingItem? account,
    HoldingItem? holding,
  ) {
    if (account == null) return null;
    final amount = _parseFormNumber(amountController.text);
    if (amount == null || !amount.isFinite || amount <= 0) return null;
    final balance = _settlementStartingBalance(account, holding);
    if (!(balance + amount).isFinite) return null;
    return MoneyfyBalanceEquation(
      balance: balance,
      change: amount,
      currency: account.currencyCode,
      alignment: Alignment.centerRight,
    );
  }

  MoneyfyFlowEndpoint _settlementAccountSummary(
    BuildContext context, {
    required HoldingItem? account,
    required HoldingItem? holding,
    required String? assetName,
    required String currency,
    required bool isSell,
  }) {
    final amount = _settlementAmount();
    final balance = _settlementStartingBalance(account, holding);
    final change = amount == null
        ? null
        : isSell
        ? amount
        : -amount;
    final hasPreview = change != null && (balance + change).isFinite;
    return (
      summary: _flowEndpoint(
        context,
        name: account?.name ?? '$currency 현금 계좌',
        assetName: assetName,
        alignRight: isSell,
        details: [
          currency,
          if (!hasPreview && account != null)
            MoneyfyDisplayCurrencySettings.formatAmountFromSource(
              balance,
              sourceCurrency: currency,
              exchangeRate: account.exchangeRate,
            ),
        ].join(' · '),
      ),
      equation: hasPreview
          ? MoneyfyBalanceEquation(
              balance: balance,
              change: change,
              currency: currency,
              alignment: isSell ? Alignment.centerRight : Alignment.centerLeft,
            )
          : null,
    );
  }

  Widget _flowEndpoint(
    BuildContext context, {
    required String name,
    required String? assetName,
    required String details,
    required bool alignRight,
    bool canSelect = false,
  }) {
    final textAlign = alignRight ? TextAlign.right : TextAlign.left;
    final title = MoneyfyAssetTitle(
      name: name,
      assetName: assetName,
      textAlign: textAlign,
    );
    return Column(
      crossAxisAlignment: alignRight
          ? CrossAxisAlignment.end
          : CrossAxisAlignment.start,
      children: [
        if (canSelect)
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (alignRight) const Icon(Icons.expand_more_rounded, size: 16),
              Flexible(child: title),
              if (!alignRight) const Icon(Icons.expand_more_rounded, size: 16),
            ],
          )
        else
          title,
        if (details.isNotEmpty)
          Text(details, style: context.typography.meta, textAlign: textAlign),
      ],
    );
  }

  double _sellableQuantityFor(HoldingItem? holding) {
    final quantity = _quantityBeforeTransaction(holding);
    return quantity <= moneyfyQuantityTolerance ? 0 : quantity;
  }

  double _quantityBeforeTransaction(HoldingItem? holding) {
    if (holding == null || holding.isCashLike) return 0;
    final item = widget.item;
    if (item == null ||
        !item.includeInCalculations ||
        item.holdingId != holding.id) {
      return holding.quantity;
    }

    final existingQuantity = _parseFormNumber(item.quantity)?.abs() ?? 0;
    return switch (item.type.trim()) {
      '매도' ||
      'sell' ||
      '출금' ||
      'withdraw' ||
      'withdrawal' => holding.quantity + existingQuantity,
      '초기' ||
      'initial' ||
      '매수' ||
      'buy' ||
      '입금' ||
      'deposit' => holding.quantity - existingQuantity,
      _ => holding.quantity,
    };
  }

  HoldingItem? _currentHolding(List<AssetItem> assets) {
    final fixed = widget.fixedInstrument;
    if (fixed != null) {
      if (widget.holdingId != null) {
        for (final asset in assets) {
          for (final holding in asset.holdings) {
            final matches = widget.holdingClientId?.isNotEmpty == true
                ? holding.clientId == widget.holdingClientId
                : holding.id == widget.holdingId;
            if (matches &&
                !holding.isCashLike &&
                marketSearchAssetTypes(
                  holding.assetType ?? asset.assetType,
                ).contains(fixed.assetType) &&
                holding.symbol == fixed.symbol &&
                holding.currencyCode == fixed.currencyCode) {
              return holding;
            }
          }
        }
        return null;
      }
      final asset = _assetForMarketResult(assets, fixed);
      return asset?.id == null
          ? null
          : _existingHoldingForMarketResult(assets, fixed, assetId: asset!.id!);
    }
    if (_selectedMarketResult != null) return null;
    for (final asset in assets) {
      for (final holding in asset.holdings) {
        if (!holding.isCashLike && holding.id == selectedHoldingId) {
          return holding;
        }
      }
    }
    final clientId = widget.holdingClientId;
    if (clientId != null && clientId.trim().isNotEmpty) {
      for (final asset in assets) {
        for (final holding in asset.holdings) {
          if (!holding.isCashLike && holding.clientId == clientId) {
            return holding;
          }
        }
      }
    }
    if (widget.lockHolding ||
        (typeController.text.trim() == '배당' && selectedHoldingId != null)) {
      return null;
    }
    for (final asset in assets) {
      for (final holding in asset.holdings) {
        if (!holding.isCashLike) return holding;
      }
    }
    return null;
  }

  void _selectMarketResult(List<AssetItem> assets, MarketSearchResult result) {
    setState(() {
      _selectedMarketResult = result;
      selectedMarketAssetId = _defaultAssetIdForMarketResult(assets, result);
      searchController.text = '${result.name} (${result.symbol})';
      searchMessage = '선택됨: ${result.symbol}';
    });
    FocusScope.of(context).unfocus();
  }

  int? _defaultAssetIdForMarketResult(
    List<AssetItem> assets,
    MarketSearchResult result,
  ) {
    for (final asset in assets) {
      if (asset.id == widget.assetId && asset.assetType != '현금') {
        return asset.id;
      }
    }
    for (final asset in assets) {
      if (asset.assetType != '현금' && asset.id != null) {
        return asset.id;
      }
    }
    return null;
  }

  AssetItem? _assetForMarketSearch(List<AssetItem> assets) {
    for (final asset in assets) {
      if (asset.id == widget.assetId && asset.assetType != '현금') {
        return asset;
      }
    }
    for (final asset in assets) {
      for (final holding in asset.holdings) {
        if (holding.id == selectedHoldingId && asset.assetType != '현금') {
          return asset;
        }
      }
    }
    for (final asset in assets) {
      if (asset.assetType != '현금') return asset;
    }
    return null;
  }

  Set<String> _searchableAssetTypes(List<AssetItem> assets) {
    if (widget.assetBuyMode) {
      final asset = _assetForMarketSearch(assets);
      return asset == null ? const {} : marketSearchAssetTypes(asset.assetType);
    }
    return {
      for (final asset in assets)
        if (asset.assetType != '현금') ...marketSearchAssetTypes(asset.assetType),
    };
  }

  AssetItem? _assetForMarketResult(
    List<AssetItem> assets,
    MarketSearchResult result,
  ) {
    if (widget.fixedInstrument != null) {
      final eligible = assets.where(
        (asset) =>
            asset.id != null &&
            marketSearchAssetTypes(asset.assetType).contains(result.assetType),
      );
      if (selectedMarketAssetId != null) {
        return eligible.where((a) => a.id == selectedMarketAssetId).firstOrNull;
      }
      return eligible.length == 1 ? eligible.single : null;
    }
    if (widget.assetBuyMode) {
      for (final asset in assets) {
        if (asset.id == widget.assetId && asset.assetType != '현금') {
          return asset;
        }
      }
      return null;
    }
    final selectedAssetId = selectedMarketAssetId;
    if (selectedAssetId != null) {
      for (final asset in assets) {
        if (asset.id == selectedAssetId && asset.assetType != '현금') {
          return asset;
        }
      }
    }
    for (final asset in assets) {
      if (asset.id == widget.assetId && asset.assetType != '현금') {
        return asset;
      }
    }
    for (final asset in assets) {
      if (asset.assetType != '현금') return asset;
    }
    return null;
  }

  void _showValidationMessage(String message) {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  Future<HoldingItem?> _resolveCurrentHolding(List<AssetItem> assets) async {
    if (widget.fixedInstrument != null) {
      final holding = _currentHolding(assets);
      if (widget.holdingId != null && holding == null) {
        throw StateError('선택한 보유 종목을 찾을 수 없습니다.');
      }
      return holding;
    }
    final selectedMarketResult = _selectedMarketResult;
    if (selectedMarketResult != null && widget.item == null) {
      final asset = _assetForMarketResult(assets, selectedMarketResult);
      if (asset?.id == null) {
        throw StateError('자산군을 선택해 주세요.');
      }
      final assetId = asset!.id!;
      final existingHolding = _existingHoldingForMarketResult(
        assets,
        selectedMarketResult,
        assetId: assetId,
      );
      if (existingHolding?.id != null) return existingHolding!;
      return null;
    }

    final selectedId = selectedHoldingId;
    if (selectedId != null) {
      final selectedById = await AppDatabase.instance.fetchHoldingById(
        selectedId,
      );
      if (selectedById?.id != null && !selectedById!.isCashLike) {
        return selectedById;
      }
    }

    final widgetHoldingId = widget.holdingId;
    if (widgetHoldingId != null) {
      final holdingById = await AppDatabase.instance.fetchHoldingById(
        widgetHoldingId,
      );
      if (holdingById?.id != null && !holdingById!.isCashLike) {
        return holdingById;
      }
    }

    final clientId = widget.holdingClientId;
    if (clientId != null && clientId.trim().isNotEmpty) {
      final holdingByClientId = await AppDatabase.instance
          .fetchHoldingByClientId(clientId);
      if (holdingByClientId?.id != null && !holdingByClientId!.isCashLike) {
        return holdingByClientId;
      }
    }

    throw StateError('보유 종목 정보를 찾을 수 없습니다.');
  }

  HoldingItem? _existingHoldingForMarketResult(
    List<AssetItem> assets,
    MarketSearchResult result, {
    required int assetId,
  }) {
    final targetSymbol = result.symbol.trim().toUpperCase();
    for (final asset in assets) {
      if (asset.id != assetId) continue;
      for (final holding in asset.holdings) {
        if (holding.isCashLike || holding.id == null) continue;
        if (holding.currencyCode != result.currencyCode) continue;
        if (holding.currencyCode == 'USD' &&
            holding.exchangeCode.isNotEmpty &&
            result.exchangeCode.isNotEmpty &&
            holding.exchangeCode != result.exchangeCode) {
          continue;
        }
        if (holding.symbol.trim().toUpperCase() == targetSymbol) {
          return holding;
        }
      }
    }
    return null;
  }

  List<MoneyfySelectionOption<int>> _marketAssetOptions(
    List<AssetItem> assets,
    MarketSearchResult? result,
  ) {
    if (result == null) return const [];
    return [
      for (final asset in assets)
        if (asset.id != null &&
            asset.assetType != '현금' &&
            (widget.fixedInstrument == null ||
                marketSearchAssetTypes(
                  asset.assetType,
                ).contains(result.assetType)))
          MoneyfySelectionOption<int>(
            value: asset.id!,
            title: asset.displayName,
            subtitle: [
              asset.assetType,
              asset.currencyCode,
              asset.quantityValue,
            ].join(' · '),
            meta: asset.currencyCode,
          ),
    ];
  }

  String? _dividendHoldingDetails(HoldingItem holding) {
    final exchange = holding.exchangeCode.trim();
    final market = exchange.isNotEmpty
        ? exchange
        : holding.currencyCode == 'KRW' &&
              (holding.assetType == '주식' || holding.assetType == '펀드')
        ? 'KRX'
        : '';
    final details = [
      if (holding.symbol.trim().isNotEmpty) holding.symbol,
      if (market.isNotEmpty) market,
    ].join(' · ');
    return details.isEmpty ? null : details;
  }

  List<MoneyfySelectionOption<int>> _holdingOptions(
    List<AssetItem> assets, {
    required bool isDividend,
  }) {
    return [
      for (final asset in assets)
        if (!widget.assetBuyMode || asset.id == widget.assetId)
          for (final holding in asset.holdings)
            if (!holding.isCashLike && holding.id != null)
              MoneyfySelectionOption<int>(
                value: holding.id!,
                title: holding.name,
                assetName: asset.displayName,
                subtitle: isDividend
                    ? _dividendHoldingDetails(holding)
                    : [
                        if (holding.symbol.trim().isNotEmpty) holding.symbol,
                        holding.currencyCode,
                        holding.quantityMetricValue,
                      ].join(' · '),
                meta: holding.currencyCode,
              ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<List<AssetItem>>(
      future: _assetsFuture,
      builder: (context, snapshot) {
        final assets = snapshot.data ?? const <AssetItem>[];
        final currentHolding = _currentHolding(assets);
        final assetType =
            _selectedMarketResult?.assetType ??
            currentHolding?.assetType ??
            assets
                .where(
                  (asset) =>
                      asset.id == (currentHolding?.assetId ?? widget.assetId),
                )
                .firstOrNull
                ?.assetType;
        final canSelectInterest = assetType != null && assetType != '주식';
        final isStockInterestEdit =
            assetType == '주식' && widget.item?.type.trim() == '이자';
        final selectedType = typeController.text.trim();
        final transactionType =
            selectedType == '이자' && !canSelectInterest && !isStockInterestEdit
            ? ''
            : selectedType;
        final isDividendEntry =
            widget.item == null && widget.defaultType == '배당';
        final isFixedEdit =
            widget.item != null &&
            (transactionType == '매수' ||
                transactionType == '매도' ||
                transactionType == '배당' ||
                isStockInterestEdit);
        final showsTypePicker = !isDividendEntry && !isFixedEdit;
        final requiresQuantity =
            transactionType == '매수' || transactionType == '매도';
        final ledgerCopy = _ledgerCopyFor(transactionType);
        final isDividend = transactionType == '배당';
        final holdingOptions = _holdingOptions(assets, isDividend: isDividend);
        final marketAssetOptions = _marketAssetOptions(
          assets,
          _selectedMarketResult,
        );
        _updateDefaultAmount(currentHolding, isTrade: requiresQuantity);
        final isSell = transactionType == '매도';
        final isIncome = _incomeTransactionTypes.contains(transactionType);
        final isUsdBuy = _requiresBuyFxRate(currentHolding);
        final currencyCode =
            currentHolding?.currencyCode ?? _selectedMarketResult?.currencyCode;
        final incomeAccountOptions = [
          const MoneyfySelectionOption<int>(
            value: 0,
            title: '수입만 기록',
            subtitle: '이미 입금으로 기록한 경우',
          ),
          if (isIncome && includeInCalculations)
            for (final asset in assets)
              for (final account in asset.holdings)
                if ((account.id ?? 0) < 0 &&
                    account.currencyCode == currentHolding?.currencyCode)
                  MoneyfySelectionOption<int>(
                    value: account.id!.abs(),
                    title: account.name,
                    assetName: asset.displayName,
                    subtitle: account.currencyCode,
                  ),
        ];
        if (widget.item == null &&
            _requiresBuyFxRate(currentHolding) &&
            !_hasFilledBuyFxRate &&
            (!_didRequestBuyFxRate || _defaultBuyFxRate != null)) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            _ensureDefaultBuyFxRate();
          });
        }
        final sellableQuantity = isSell
            ? _sellableQuantityFor(currentHolding)
            : 0.0;
        final marketResult = _selectedMarketResult;
        final marketAsset = marketResult == null
            ? null
            : _assetForMarketResult(assets, marketResult);
        final settlementAssetId = currentHolding != null
            ? currentHolding.assetId ?? widget.assetId
            : marketAsset?.id;
        final assetName = settlementAssetId == null
            ? null
            : assets
                  .where((asset) => asset.id == settlementAssetId)
                  .firstOrNull
                  ?.displayName;
        final settlementCash =
            requiresQuantity || (isIncome && currentHolding != null)
            ? _settlementCashHoldingFor(assets, settlementAssetId, currencyCode)
            : null;
        final defaultIncomeAccount = settlementCash?.id?.abs();
        final incomeAccountId = isIncome && includeInCalculations
            ? isDividend
                  ? widget.item?.type.trim() == '배당'
                        ? widget.item?.counterpartyHoldingId?.abs() ?? 0
                        : defaultIncomeAccount ?? 0
                  : selectedIncomeAccount ?? defaultIncomeAccount
            : null;
        final incomeAccount = incomeAccountOptions
            .where((option) => option.value == incomeAccountId)
            .firstOrNull;
        final quantityInput = quantityController.text.trim();
        final tradeQuantity = requiresQuantity
            ? _parseFormNumber(quantityInput)
            : null;
        final sellQuantityError = _sellQuantityError(
          currentHolding,
          isSell ? tradeQuantity : null,
        );
        final quantityHolding =
            currentHolding ??
            (marketResult != null && settlementAssetId != null
                ? _existingHoldingForMarketResult(
                    assets,
                    marketResult,
                    assetId: settlementAssetId,
                  )
                : null);
        final startingQuantity = _quantityBeforeTransaction(quantityHolding);
        final quantityChange =
            tradeQuantity != null && tradeQuantity.isFinite && tradeQuantity > 0
            ? double.tryParse(
                formatPlainQuantity(isSell ? -tradeQuantity : tradeQuantity),
              )
            : null;
        final showsSettlement =
            includeInCalculations &&
            requiresQuantity &&
            settlementAssetId != null &&
            currencyCode != null;
        final instrumentOnRight = showsSettlement && !isSell;
        final holdingQuantityPreview =
            includeInCalculations &&
                settlementAssetId != null &&
                (!isSell || quantityHolding != null) &&
                quantityChange != null &&
                quantityChange != 0 &&
                (startingQuantity + quantityChange).isFinite
            ? MoneyfyBalanceEquation(
                balance: startingQuantity,
                change: quantityChange,
                changeMagnitudeText: ThousandsInputFormatter.format(
                  quantityInput.startsWith('+')
                      ? quantityInput.substring(1)
                      : quantityInput,
                ),
                alignment: instrumentOnRight
                    ? Alignment.centerRight
                    : Alignment.centerLeft,
              )
            : null;
        final fxRate = isUsdBuy
            ? _validateBuyFxRate(currentHolding)?.value
            : null;

        final fixed = widget.fixedInstrument;
        final fixedAsset = fixed == null ? null : marketAsset;
        Widget holdingField({Widget? trigger}) => MoneyfySelectionField<int>(
          label: '보유 종목',
          options: holdingOptions,
          value: currentHolding?.id ?? selectedHoldingId,
          placeholder: '보유 종목 선택',
          trigger: trigger,
          onChanged: (value) {
            setState(() {
              _selectedMarketResult = null;
              searchMessage = null;
              selectedMarketAssetId = null;
              selectedHoldingId = value;
              _inputErrors.remove(quantityController);
              if (value != currentHolding?.id) selectedIncomeAccount = null;
            });
          },
        );

        Widget incomeField({Widget? trigger}) => MoneyfySelectionField<int>(
          label: '수입 입금 계좌',
          options: incomeAccountOptions,
          value: incomeAccount?.value,
          placeholder: '입금 계좌 선택',
          trigger: trigger,
          onChanged: _selectIncomeAccount,
        );

        final showsIncomeDeposit = (incomeAccount?.value ?? 0) > 0;
        final dividendAccount = isDividend && showsIncomeDeposit
            ? assets
                  .expand((asset) => asset.holdings)
                  .where((account) => account.id == -incomeAccount!.value)
                  .firstOrNull
            : null;
        final canSelectInstrument = !widget.lockHolding && !isDividend;
        final canPickHolding =
            canSelectInstrument &&
            marketResult == null &&
            currentHolding != null;
        final instrumentSummary = _flowEndpoint(
          context,
          name: marketResult?.name ?? currentHolding?.name ?? '보유 종목 없음',
          assetName: assetName,
          details:
              (requiresQuantity
                  ? marketResult?.symbolAndMarket
                  : marketResult?.marketLabel) ??
              (currentHolding == null
                  ? ''
                  : isDividend
                  ? _dividendHoldingDetails(currentHolding) ?? ''
                  : currentHolding.symbol),
          alignRight: instrumentOnRight,
          canSelect: canPickHolding,
        );
        Widget? accountFlow;
        if (showsSettlement || showsIncomeDeposit) {
          final instrument = (
            summary: canPickHolding
                ? holdingField(
                    trigger: Semantics(
                      label: '보유 종목',
                      child: instrumentSummary,
                    ),
                  )
                : instrumentSummary,
            equation: holdingQuantityPreview,
          );
          final MoneyfyFlowEndpoint cash;
          if (showsIncomeDeposit) {
            final summary = Semantics(
              label: '수입 입금 계좌',
              child: _flowEndpoint(
                context,
                name: incomeAccount!.title,
                assetName: incomeAccount.assetName,
                details: incomeAccount.subtitle ?? '',
                alignRight: true,
                canSelect: !isDividend,
              ),
            );
            cash = (
              summary: isDividend ? summary : incomeField(trigger: summary),
              equation: _dividendDepositEquation(
                dividendAccount,
                currentHolding,
              ),
            );
          } else {
            cash = _settlementAccountSummary(
              context,
              account: settlementCash,
              holding: currentHolding,
              assetName: assetName,
              currency: currencyCode!,
              isSell: isSell,
            );
          }
          accountFlow = instrumentOnRight
              ? MoneyfyFlowRow(source: cash, target: instrument)
              : MoneyfyFlowRow(source: instrument, target: cash);
        }
        return MoneyfyFormScaffold(
          title: fixed != null
              ? '종목 ${widget.tradeSide!.label}'
              : widget.assetBuyMode
              ? '종목 매수'
              : isDividendEntry
              ? '배당 추가'
              : isFixedEdit
              ? '$transactionType 수정'
              : widget.item == null
              ? '거래 추가'
              : '거래 수정',
          actionLabel: requiresQuantity || isIncome
              ? '$transactionType 기록 저장'
              : '저장',
          isSaving: isSaving,
          onSave: () =>
              _save(transactionType, currentHolding, incomeAccount?.value),
          actionEnabled:
              transactionType.isNotEmpty &&
              (fixed != null
                  ? (widget.holdingId != null
                            ? currentHolding != null
                            : fixedAsset != null) &&
                        (widget.tradeSide != InstrumentTradeSide.sell ||
                            sellableQuantity > 0)
                  : canSelectInstrument
                  ? holdingOptions.isNotEmpty || _selectedMarketResult != null
                  : currentHolding != null),
          children: [
            if (!widget.assetBuyMode && fixed == null && !isDividendEntry)
              MoneyfyFormSection(
                title: showsTypePicker ? '거래 설정' : null,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (showsTypePicker) ...[
                      MoneyfyChoiceWrap<String>(
                        options: [
                          for (final type in _transactionTypes)
                            if (type != '이자' || canSelectInterest) type,
                        ],
                        value: transactionType,
                        labelBuilder: (type) => type,
                        onChanged: (value) {
                          setState(() {
                            typeController.text = value;
                            if (value == '배당' &&
                                _selectedMarketResult != null) {
                              _selectedMarketResult = null;
                              selectedMarketAssetId = null;
                              searchController.clear();
                              searchMessage = null;
                            }
                            _inputErrors.remove(quantityController);
                            _inputErrors.remove(realizedProfitController);
                          });
                        },
                      ),
                      SizedBox(
                        height: context.spacing.sm + context.spacing.xs / 4,
                      ),
                    ],
                    _CalculationToggle(
                      value: includeInCalculations,
                      onChanged: (value) {
                        setState(() {
                          includeInCalculations = value;
                          _inputErrors.remove(quantityController);
                        });
                      },
                    ),
                  ],
                ),
              ),
            if (fixed != null)
              MoneyfyFormSection(
                title: '거래 종목',
                child: SectionCard(
                  dense: true,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (accountFlow != null)
                        accountFlow
                      else ...[
                        MoneyfyAssetTitle(
                          name: fixed.name,
                          assetName: assetName,
                        ),
                        Text(
                          fixed.symbolAndMarket,
                          style: context.typography.meta,
                        ),
                      ],
                      if (widget.holdingId == null &&
                          widget.assetId == null &&
                          snapshot.connectionState == ConnectionState.done) ...[
                        SizedBox(height: context.spacing.sm),
                        if (marketAssetOptions.isEmpty)
                          TextButton(
                            onPressed: () async {
                              if (await context.openAssetCreate() == true &&
                                  mounted) {
                                setState(
                                  () => _assetsFuture = AppDatabase.instance
                                      .fetchAssetsForTrading(),
                                );
                              }
                            },
                            child: Text('${fixed.assetType} 자산군 추가'),
                          )
                        else
                          MoneyfySelectionField<int>(
                            label: '거래할 자산군',
                            options: marketAssetOptions,
                            value: fixedAsset?.id,
                            placeholder: '자산군 선택',
                            onChanged: (value) =>
                                setState(() => selectedMarketAssetId = value),
                          ),
                      ],
                      if (accountFlow == null && holdingQuantityPreview != null)
                        Padding(
                          padding: EdgeInsets.only(top: context.spacing.sm),
                          child: holdingQuantityPreview,
                        ),
                    ],
                  ),
                ),
              )
            else
              MoneyfyFormSection(
                title: canSelectInstrument ? '대상 보유' : '거래 종목',
                child: SectionCard(
                  dense: true,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (canSelectInstrument) ...[
                        Text(
                          widget.assetBuyMode
                              ? '매수할 기존 종목을 선택하거나 새 종목을 검색해 주세요.'
                              : '매수, 매도, 배당, 이자를 기록할 보유 종목을 선택해 주세요.',
                          style: context.typography.meta,
                        ),
                        SizedBox(height: context.spacing.sm),
                      ],
                      if (marketResult == null)
                        accountFlow ??
                            (canSelectInstrument
                                ? holdingField()
                                : instrumentSummary),
                      if (includeInCalculations &&
                          isIncome &&
                          !showsIncomeDeposit)
                        if (isDividend)
                          Text(
                            incomeAccount?.title ?? '입금 계좌 없음',
                            style: context.typography.meta,
                          )
                        else
                          incomeField(),
                      if (widget.item == null && canSelectInstrument) ...[
                        if (_selectedMarketResult == null)
                          SizedBox(height: context.spacing.sm),
                        MarketSearchField<MarketSearchResult>(
                          label: '새 종목 검색',
                          controller: searchController,
                          message: searchMessage,
                          localSearch: (query) => searchMarketLocally(
                            assets,
                            _searchableAssetTypes(assets),
                            query,
                          ),
                          verify: (query, local) async {
                            final types = _searchableAssetTypes(assets);
                            final primary = _assetForMarketSearch(
                              assets,
                            )?.assetType;
                            if (primary == null || types.isEmpty) return local;
                            final result = await verifyMarketSymbol(
                              primaryAssetType: primary,
                              searchableAssetTypes: types,
                              query: query,
                              localResults: local,
                            );
                            return result == null
                                ? local
                                : mergeMarketResults(result, local);
                          },
                          itemBuilder: (_, item) =>
                              _SearchResultTile(result: item, onTap: null),
                          selected: marketResult == null
                              ? null
                              : accountFlow == null
                              ? _SelectedTransactionMarketResultView(
                                  result: marketResult,
                                  assetName: assetName,
                                )
                              : Padding(
                                  padding: EdgeInsets.only(
                                    top: context.spacing.sm,
                                  ),
                                  child: accountFlow,
                                ),
                          onEdited: () {
                            if (_selectedMarketResult == null) return;
                            setState(() {
                              _selectedMarketResult = null;
                              searchMessage = null;
                              selectedMarketAssetId = null;
                            });
                          },
                          onSelected: (result) =>
                              _selectMarketResult(assets, result),
                        ),
                        if (_selectedMarketResult != null &&
                            !widget.assetBuyMode) ...[
                          SizedBox(height: context.spacing.sm),
                          MoneyfySelectionField<int>(
                            label: '자산군',
                            options: marketAssetOptions,
                            value: selectedMarketAssetId,
                            placeholder: '자산군 선택',
                            onChanged: (value) {
                              setState(() {
                                selectedMarketAssetId = value;
                              });
                            },
                          ),
                        ],
                      ],
                      if (accountFlow == null && holdingQuantityPreview != null)
                        Padding(
                          padding: EdgeInsets.only(top: context.spacing.sm),
                          child: holdingQuantityPreview,
                        ),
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
                    unit: currencyCode,
                    groupThousands: true,
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                  ),
                  if (requiresQuantity) ...[
                    _inputField(
                      quantityController,
                      ledgerCopy.quantityLabel,
                      groupThousands: true,
                      helperText: isSell && currentHolding != null
                          ? '매도 가능 수량 ${ThousandsInputFormatter.format(formatPlainQuantity(sellableQuantity))}'
                          : null,
                      errorText: sellQuantityError,
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                      ),
                    ),
                    if (isUsdBuy)
                      _inputField(
                        buyFxRateController,
                        '매수 환율',
                        unit: '원/USD',
                        groupThousands: true,
                        helperText:
                            fxRate != null && fxRate == _defaultBuyFxRate
                            ? _defaultBuyFxRateSource
                            : null,
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                        ),
                      ),
                  ],
                  if (isSell)
                    _RealizedProfitInput(
                      manualField: useManualRealizedProfit
                          ? _inputField(
                              realizedProfitController,
                              '실현손익 금액',
                              unit: currencyCode,
                              groupThousands: true,
                              keyboardType:
                                  const TextInputType.numberWithOptions(
                                    signed: true,
                                    decimal: true,
                                  ),
                            )
                          : null,
                      onModeChanged: (value) {
                        setState(() {
                          useManualRealizedProfit = value;
                          _inputErrors.remove(realizedProfitController);
                        });
                      },
                    ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}

class _CalculationToggle extends StatelessWidget {
  const _CalculationToggle({required this.value, required this.onChanged});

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
        value ? '보유 수량, 평단, 현금 흐름에 반영됩니다.' : '거래 내역에만 기록되고 현재 포트폴리오는 변하지 않습니다.',
      ),
    );
  }
}

class _RealizedProfitInput extends StatelessWidget {
  const _RealizedProfitInput({
    required this.manualField,
    required this.onModeChanged,
  });

  final Widget? manualField;
  final ValueChanged<bool> onModeChanged;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(
        bottom: context.spacing.sm + context.spacing.xs / 4,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (manualField == null)
                Text(
                  '실현손익 자동 계산',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: context.colors.neutralTextMuted,
                    fontWeight: AppFontWeights.semibold,
                  ),
                ),
              TextButton(
                onPressed: () => onModeChanged(manualField == null),
                child: Text(manualField == null ? '직접 입력' : '자동 계산으로 되돌리기'),
              ),
            ],
          ),
          ?manualField,
        ],
      ),
    );
  }
}

class _SearchResultTile extends StatelessWidget {
  const _SearchResultTile({
    required this.result,
    required this.onTap,
    this.assetName,
  });

  final MarketSearchResult result;
  final VoidCallback? onTap;
  final String? assetName;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(context.radius.rMd),
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: context.spacing.sm + context.spacing.xs / 4,
          vertical: context.spacing.sm,
        ),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  MoneyfyAssetTitle(
                    name: result.name,
                    assetName: assetName,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: context.colors.neutralText,
                      fontWeight: AppFontWeights.semibold,
                    ),
                  ),
                  SizedBox(height: context.spacing.xs / 2 - 1),
                  Text(
                    result.subtitle,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: context.colors.neutralTextMuted,
                      fontWeight: AppFontWeights.semibold,
                    ),
                  ),
                ],
              ),
            ),
            SizedBox(width: context.spacing.sm),
            Text(
              result.priceLabel,
              style: theme.textTheme.bodySmall?.copyWith(
                color: context.colors.primary,
                fontWeight: AppFontWeights.semibold,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SelectedTransactionMarketResultView extends StatelessWidget {
  const _SelectedTransactionMarketResultView({
    required this.result,
    required this.assetName,
  });

  final MarketSearchResult result;
  final String? assetName;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: EdgeInsets.all(context.spacing.sm + context.spacing.xs / 4),
      decoration: BoxDecoration(
        color: context.colors.primaryContainer,
        borderRadius: BorderRadius.circular(context.radius.rMd),
        border: Border.all(
          color: context.colors.primary.withValues(alpha: 0.2),
        ),
      ),
      child: _SearchResultTile(
        result: result,
        onTap: () {},
        assetName: assetName,
      ),
    );
  }
}

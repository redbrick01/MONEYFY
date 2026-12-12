import 'package:flutter/material.dart';

import 'package:moneyfy/components/formatters/thousands_input_formatter.dart';
import 'package:moneyfy/components/forms/form_design.dart';
import 'package:moneyfy/components/section_card.dart';
import 'package:moneyfy/db/app_database.dart';
import 'package:moneyfy/design_system/context_extensions.dart';
import 'package:moneyfy/features/portfolio/models/asset_item.dart';
import 'package:moneyfy/features/sync/services/sync_service.dart';
import 'package:moneyfy/utils/display_currency.dart';
import 'package:moneyfy/utils/number_formatters.dart';

class HoldingMoveFormPage extends StatefulWidget {
  const HoldingMoveFormPage({super.key, required this.holding});

  final HoldingItem holding;

  @override
  State<HoldingMoveFormPage> createState() => _HoldingMoveFormPageState();
}

class _HoldingMoveFormPageState extends State<HoldingMoveFormPage> {
  final _database = AppDatabase.instance;
  late HoldingItem _source = widget.holding;
  late double _quantity = _source.quantity;
  late final _quantityController = TextEditingController(
    text: _formatQuantity(_source.quantity),
  );
  List<AssetItem>? _destinations;
  int? _destinationId;
  bool _saving = false;
  bool _editedQuantity = false;
  String? _notice;

  static String _formatQuantity(double quantity) =>
      ThousandsInputFormatter.format(formatPlainQuantity(quantity));

  @override
  void initState() {
    super.initState();
    _loadAssets();
  }

  @override
  void dispose() {
    _quantityController.dispose();
    super.dispose();
  }

  Future<void> _loadAssets({bool reviewAgain = false}) async {
    try {
      final groups = await _database.fetchAssetsForTrading();
      if (!mounted) return;
      final source = groups
          .where((group) => group.id == _source.assetId)
          .expand((group) => group.holdings)
          .where(
            (holding) =>
                holding.id == _source.id &&
                holding.clientId == _source.clientId &&
                holding.quantity > 0,
          )
          .firstOrNull;
      if (source == null) {
        setState(() {
          _destinations = [];
          _notice = '이동할 보유 종목이 바뀌었습니다. 종목 상세에서 다시 확인해 주세요.';
        });
        return;
      }
      final destinations = groups
          .where(
            (group) =>
                group.id != null &&
                group.id != source.assetId &&
                !group.isHidden &&
                group.assetType != '현금',
          )
          .toList();
      if (!reviewAgain && !_editedQuantity) {
        _quantity = source.quantity;
        _quantityController.text = _formatQuantity(_quantity);
      }
      setState(() {
        _source = source;
        _destinations = destinations;
        _notice = destinations.isEmpty
            ? '이동할 수 있는 다른 자산군이 없습니다.'
            : reviewAgain
            ? '보유 정보가 바뀌었습니다. 수량과 목적지를 다시 확인해 주세요.'
            : null;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _destinations = [];
        _notice = '자산군을 불러오지 못했습니다. 다시 시도해 주세요.';
      });
    }
  }

  String? get _quantityError {
    if (!_quantity.isFinite || _quantity <= moneyfyQuantityTolerance) {
      return '0보다 큰 수량을 입력해 주세요.';
    }
    if (exceedsAvailableQuantity(
      requested: _quantity,
      available: _source.quantity,
    )) {
      return '보유 수량 이하로 입력해 주세요.';
    }
    return null;
  }

  Future<void> _save(AssetItem destination, HoldingItem? mergeTarget) async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      await _database.moveHolding(
        holdingId: _source.id!,
        sourceAssetId: _source.assetId!,
        destinationAssetId: destination.id!,
        expectedSource: _source,
        expectedMergeTarget: mergeTarget,
        quantity: _quantity,
      );
    } on HoldingMoveChangedError {
      await _loadAssets(reviewAgain: true);
      if (mounted) setState(() => _saving = false);
      return;
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _notice = error is StateError
            ? error.message
            : '종목을 이동하지 못했습니다. 다시 시도해 주세요.';
      });
      return;
    }
    SyncService.instance.syncInBackground(reason: 'holding_move');
    if (!mounted) return;
    Navigator.of(context).pop(
      mergeTarget == null
          ? '${destination.displayName}(으)로 이동했습니다.'
          : '${destination.displayName}의 기존 보유분에 합쳤습니다.',
    );
  }

  @override
  Widget build(BuildContext context) {
    final destinations = _destinations ?? const <AssetItem>[];
    final destination = destinations
        .where((group) => group.id == _destinationId)
        .firstOrNull;
    final matches = destination?.holdings
        .where(_source.matchesMergeInstrument)
        .toList();
    final ambiguous = matches != null && matches.length > 1;
    final target = matches?.singleOrNull;
    final quantityError = _quantityError;
    final notice = ambiguous ? '같은 종목이 여러 건 있어 합칠 보유분을 확인할 수 없습니다.' : _notice;
    final sourceSummary = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        MoneyfyAssetTitle(name: _source.name, assetName: _source.assetTitle),
        if (_source.symbol.isNotEmpty)
          Text(_source.symbol, style: context.typography.meta),
      ],
    );

    return PopScope(
      canPop: !_saving,
      child: MoneyfyFormScaffold(
        title: '자산군 이동',
        actionLabel: target == null ? '이동 기록 저장' : '합치기 기록 저장',
        isSaving: _saving,
        actionEnabled:
            destination != null && !ambiguous && quantityError == null,
        onSave: () => _save(destination!, target),
        children: [
          MoneyfyFormSection(
            title: '이동 종목',
            child: SectionCard(
              dense: true,
              child: destinations.isEmpty
                  ? sourceSummary
                  : MoneyfyFlowRow(
                      source: (summary: sourceSummary, equation: null),
                      target: (
                        summary: AbsorbPointer(
                          absorbing: _saving,
                          child: MoneyfySelectionField<int>(
                            label: '이동할 자산군',
                            value: destination?.id,
                            options: [
                              for (final group in destinations)
                                MoneyfySelectionOption(
                                  value: group.id!,
                                  title: group.displayName,
                                  subtitle: group.assetType,
                                ),
                            ],
                            trigger: Semantics(
                              label: '이동할 자산군',
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  const Icon(
                                    Icons.expand_more_rounded,
                                    size: 16,
                                  ),
                                  Flexible(
                                    child: MoneyfyAssetTitle(
                                      name:
                                          destination?.displayName ?? '자산군 선택',
                                      textAlign: TextAlign.right,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            onChanged: (id) => setState(() {
                              _destinationId = id;
                              _notice = null;
                            }),
                          ),
                        ),
                        equation: null,
                      ),
                    ),
            ),
          ),
          if (_destinations == null)
            const Center(child: CircularProgressIndicator())
          else if (destinations.isNotEmpty)
            MoneyfyFormSection(
              title: '이동 내용',
              child: AbsorbPointer(
                absorbing: _saving,
                child: MoneyfyFormField(
                  label: '이동 수량',
                  controller: _quantityController,
                  helperText: '보유 수량 ${_formatQuantity(_source.quantity)}',
                  errorText: _editedQuantity || notice != null
                      ? quantityError
                      : null,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  groupThousands: true,
                  onChanged: (value) => setState(() {
                    _editedQuantity = true;
                    _quantity =
                        double.tryParse(value.replaceAll(',', '').trim()) ??
                        double.nan;
                  }),
                ),
              ),
            ),
          if (notice != null)
            MoneyfyFormSection(title: null, child: Text(notice)),
          if (target != null && quantityError == null)
            MoneyfyFormSection(
              title: '기존 보유분에 합치기',
              child: _mergePreview(target),
            ),
        ],
      ),
    );
  }

  Widget _mergePreview(HoldingItem target) {
    final mergedQuantity = target.quantity + _quantity;
    final averagePrice =
        (target.purchaseAmount + _source.averagePrice * _quantity) /
        mergedQuantity;
    final averagePriceText = MoneyfyDisplayCurrencySettings.formatAmountFromKrw(
      averagePrice,
    );
    final averagePriceSource =
        ((target.averagePriceSource ?? 0) * target.quantity +
            (_source.averagePriceSource ?? 0) * _quantity) /
        mergedQuantity;
    return SectionCard(
      dense: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('합친 뒤 수량 ${_formatQuantity(mergedQuantity)}'),
          Text('가중평균단가 $averagePriceText'),
          if (_source.currencyCode == 'USD')
            Text(
              '달러 평균단가 ${MoneyfyDisplayCurrencySettings.formatAmountFromSource(averagePriceSource, sourceCurrency: _source.currencyCode, exchangeRate: _source.exchangeRate)}',
            ),
        ],
      ),
    );
  }
}

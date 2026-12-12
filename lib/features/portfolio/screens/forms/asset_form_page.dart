import 'package:flutter/material.dart';

import 'package:moneyfy/components/panels/app_sheet_surface.dart';
import 'package:moneyfy/design_system/context_extensions.dart';
import 'package:moneyfy/design_system/spec.dart';
import 'package:moneyfy/db/app_database.dart';
import 'package:moneyfy/features/portfolio/models/asset_group_icon.dart';
import 'package:moneyfy/features/portfolio/models/asset_item.dart';
import 'package:moneyfy/utils/display_currency.dart';
import 'package:moneyfy/features/sync/services/sync_service.dart';
import 'package:moneyfy/components/forms/form_design.dart';

enum _AssetTypePreset {
  stock(
    label: '주식',
    currencyCode: 'KRW',
    quantityLabel: '보유 종목',
    averageLabel: '평균 수익률',
  ),
  fund(
    label: '펀드',
    currencyCode: 'KRW',
    quantityLabel: '보유 펀드',
    averageLabel: '평균 수익률',
  ),
  coin(
    label: '코인',
    currencyCode: 'KRW',
    quantityLabel: '보유 코인',
    averageLabel: '평균 수익률',
  ),
  cash(
    label: '현금',
    currencyCode: 'KRW',
    quantityLabel: '예치 계좌',
    averageLabel: '가용 현금',
  ),
  custom(
    label: '기타',
    currencyCode: 'KRW',
    quantityLabel: '보유 항목',
    averageLabel: '평균 수익률',
  );

  const _AssetTypePreset({
    required this.label,
    required this.currencyCode,
    required this.quantityLabel,
    required this.averageLabel,
  });

  final String label;
  final String currencyCode;
  final String quantityLabel;
  final String averageLabel;

  IconData get icon => AssetGroupIcon.defaultForType(label).icon;

  Set<String> get defaultCashCurrencies =>
      this == coin ? const {'KRW'} : const {'KRW', 'USD'};
}

class AssetFormPage extends StatefulWidget {
  const AssetFormPage({super.key, this.item});

  final AssetItem? item;

  @override
  State<AssetFormPage> createState() => _AssetFormPageState();
}

class _AssetFormPageState extends State<AssetFormPage> {
  late final TextEditingController aliasController;
  late final TextEditingController noteController;
  _AssetTypePreset selectedType = _AssetTypePreset.stock;
  IconData? selectedIcon;
  late bool usesDefaultAlias;
  bool isSaving = false;

  @override
  void initState() {
    super.initState();
    final item = widget.item;
    usesDefaultAlias = item == null;
    noteController = TextEditingController(text: item?.note ?? '');
    aliasController = TextEditingController(
      text: item?.displayName ?? selectedType.label,
    );
  }

  @override
  void dispose() {
    aliasController.dispose();
    noteController.dispose();
    super.dispose();
  }

  IconData get _defaultIcon => AssetGroupIcon.defaultForType(
    widget.item?.assetType ?? selectedType.label,
  ).icon;

  IconData get _displayIcon =>
      selectedIcon ?? widget.item?.icon ?? _defaultIcon;

  Future<void> _chooseIcon() async {
    final defaultIcon = _defaultIcon;
    final icon = await showModalBottomSheet<IconData>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: VisualSpec.surface.transparent,
      builder: (context) => _AssetGroupIconSheet(
        currentIcon: _displayIcon,
        defaultIcon: defaultIcon,
      ),
    );
    if (!mounted || icon == null) return;
    setState(() {
      selectedIcon = widget.item == null && icon == defaultIcon ? null : icon;
    });
  }

  Future<void> _save() async {
    if (isSaving) return;

    setState(() {
      isSaving = true;
    });

    final item = widget.item;
    final valueText = MoneyfyDisplayCurrencySettings.formatAmountFromKrw(0);
    const changeText = '0.0%';
    final alias = aliasController.text.trim();

    if (item == null) {
      final groupName = alias.isEmpty ? selectedType.label : alias;
      await AppDatabase.instance.createAsset(
        assetType: selectedType.label,
        title: groupName,
        alias: groupName,
        hidden: item?.isHidden ?? false,
        currencyCode: selectedType.currencyCode,
        value: valueText,
        change: changeText,
        icon: _displayIcon,
        quantityLabel: selectedType.quantityLabel,
        quantityValue: '',
        averageLabel: selectedType.averageLabel,
        averageValue: '',
        note: noteController.text.trim(),
        defaultCashCurrencies: selectedType.defaultCashCurrencies,
      );
    } else {
      final currentItem = item.id == null
          ? null
          : await AppDatabase.instance.fetchAssetById(item.id!);
      final asset =
          currentItem ??
          (item.clientId == null
              ? null
              : await AppDatabase.instance.fetchAssetByClientId(
                  item.clientId!,
                )) ??
          item;
      if (asset.id == null) {
        throw StateError('자산군 정보를 찾을 수 없습니다.');
      }
      final groupName = alias.isEmpty ? asset.assetType : alias;
      await AppDatabase.instance.updateAssetItem(
        AssetItem(
          id: asset.id,
          clientId: asset.clientId,
          assetType: asset.assetType,
          title: groupName,
          alias: groupName,
          isHidden: asset.isHidden,
          currencyCode: asset.currencyCode,
          value: asset.holdings.isEmpty ? valueText : asset.value,
          change: asset.holdings.isEmpty ? changeText : asset.change,
          icon: selectedIcon ?? asset.icon,
          quantityLabel: asset.quantityLabel,
          quantityValue: asset.holdings.isEmpty ? '' : asset.quantityValue,
          averageLabel: asset.averageLabel,
          averageValue: asset.holdings.isEmpty ? '' : asset.averageValue,
          note: noteController.text.trim(),
          holdings: asset.holdings,
          transactions: asset.transactions,
        ),
        updateIcon: selectedIcon != null,
      );
    }

    if (SyncService.instance.canSync) {
      await SyncService.instance.syncNow(reason: 'asset_form_save');
    }

    if (!mounted) return;
    Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    return MoneyfyFormScaffold(
      title: widget.item == null ? '자산 추가' : '자산 수정',
      actionLabel: '저장',
      isSaving: isSaving,
      onSave: _save,
      children: [
        if (widget.item == null)
          MoneyfyFormSection(
            title: '자산군 타입',
            child: MoneyfyChoiceWrap<_AssetTypePreset>(
              options: _AssetTypePreset.values,
              value: selectedType,
              labelBuilder: (type) => type.label,
              iconBuilder: (type) =>
                  Icon(type.icon, size: VisualSpec.icon.sizeSmall),
              onChanged: (type) {
                if (type == selectedType) return;
                if (usesDefaultAlias) aliasController.text = type.label;
                setState(() => selectedType = type);
              },
            ),
          ),
        MoneyfyFormSection(
          title: '기본 정보',
          child: Column(
            children: [
              MoneyfyFormField(
                label: '별명',
                controller: aliasController,
                onChanged: (_) => usesDefaultAlias = false,
              ),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: OutlinedButton.icon(
                  onPressed: isSaving ? null : _chooseIcon,
                  icon: Icon(_displayIcon, size: VisualSpec.icon.sizeSmall),
                  label: const Text('아이콘 변경'),
                ),
              ),
              SizedBox(height: context.spacing.sm),
              MoneyfyFormField(
                label: '메모',
                controller: noteController,
                maxLines: 4,
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _AssetGroupIconSheet extends StatelessWidget {
  const _AssetGroupIconSheet({
    required this.currentIcon,
    required this.defaultIcon,
  });

  final IconData currentIcon;
  final IconData defaultIcon;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final labelStyle = context.typography.caption;
    final labelHeight =
        MediaQuery.textScalerOf(
          context,
        ).scale(labelStyle.fontSize ?? context.fontSizes.s12) *
        (labelStyle.height ?? 1.3);
    final tileHeight =
        VisualSpec.icon.sizeDefault +
        context.spacing.sm * 2 +
        context.spacing.xs / 2 +
        labelHeight * 2;

    return AppSheetSurface(
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(
          context.contentHorizontalPadding,
          context.spacing.sm,
          context.contentHorizontalPadding,
          context.spacing.lg,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Center(child: AppSheetHandle()),
            SizedBox(height: context.spacing.md),
            Text('자산군 아이콘', style: context.typography.sectionTitle),
            SizedBox(height: context.spacing.sm),
            GridView.count(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              crossAxisCount: 4,
              crossAxisSpacing: context.spacing.xs,
              mainAxisSpacing: context.spacing.xs,
              mainAxisExtent: tileHeight,
              children: [
                for (final option in AssetGroupIcon.values)
                  Semantics(
                    button: true,
                    selected: currentIcon == option.icon,
                    child: InkWell(
                      borderRadius: BorderRadius.circular(context.radius.rMd),
                      onTap: () => Navigator.of(context).pop(option.icon),
                      child: Ink(
                        decoration: BoxDecoration(
                          color: currentIcon == option.icon
                              ? colors.primaryContainer
                              : colors.neutralSurfaceBase,
                          borderRadius: BorderRadius.circular(
                            context.radius.rMd,
                          ),
                          border: Border.all(
                            color: currentIcon == option.icon
                                ? colors.primary
                                : colors.neutralOutline,
                          ),
                        ),
                        child: Padding(
                          padding: EdgeInsets.symmetric(
                            horizontal: context.spacing.xs / 2,
                          ),
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Icon(
                                option.icon,
                                size: VisualSpec.icon.sizeDefault,
                              ),
                              SizedBox(height: context.spacing.xs / 2),
                              Text(
                                option.label,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                textAlign: TextAlign.center,
                                style: labelStyle,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
            SizedBox(height: context.spacing.xs),
            TextButton(
              onPressed: () => Navigator.of(context).pop(defaultIcon),
              child: const Text('기본 아이콘으로 되돌리기'),
            ),
          ],
        ),
      ),
    );
  }
}

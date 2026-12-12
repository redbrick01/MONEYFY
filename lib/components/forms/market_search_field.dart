import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_typeahead/flutter_typeahead.dart';
import 'package:moneyfy/design_system/context_extensions.dart';
import 'package:moneyfy/design_system/spec.dart';

/// Shows local matches while the quote service verifies the symbol.
class MarketSearchField<T> extends StatefulWidget {
  const MarketSearchField({
    super.key,
    required this.controller,
    required this.label,
    required this.localSearch,
    required this.verify,
    required this.itemBuilder,
    required this.onSelected,
    required this.onEdited,
    this.selected,
    this.message,
  });

  final TextEditingController controller;
  final String label;
  final FutureOr<List<T>> Function(String) localSearch;
  final Future<List<T>> Function(String, List<T>) verify;
  final Widget Function(BuildContext, T) itemBuilder;
  final ValueChanged<T> onSelected;
  final VoidCallback onEdited;
  final Widget? selected;
  final String? message;

  @override
  State<MarketSearchField<T>> createState() => _MarketSearchFieldState<T>();
}

class _MarketSearchFieldState<T> extends State<MarketSearchField<T>> {
  final suggestions = SuggestionsController<T>();
  int generation = 0;
  bool verifying = false;

  Future<List<T>> search(String raw) async {
    final ticket = ++generation;
    final query = raw.trim();
    if (query.isEmpty || widget.selected != null) return [];
    final local = await widget.localSearch(query);
    if (!mounted || ticket != generation || raw != widget.controller.text) {
      return [];
    }
    setState(() => verifying = true);
    // Let TypeAhead publish the local suggestions before applying the remote result.
    unawaited(
      Future<void>(() async {
        if (!mounted || ticket != generation) return;
        try {
          final matches = await widget.verify(query, local);
          if (mounted &&
              ticket == generation &&
              raw == widget.controller.text) {
            suggestions.suggestions = matches;
          }
        } catch (error) {
          if (mounted && ticket == generation && local.isEmpty) {
            suggestions.error = error;
          }
        } finally {
          if (mounted && ticket == generation) {
            setState(() => verifying = false);
          }
        }
      }),
    );
    return local;
  }

  void submit() {
    suggestions.open();
    suggestions.refresh();
  }

  void _handleEdited() {
    generation++;
    suggestions.error = null;
    suggestions.suggestions = [];
    setState(() => verifying = false);
    widget.onEdited();
  }

  @override
  void dispose() {
    suggestions.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(widget.label, style: context.typography.meta),
        SizedBox(height: context.spacing.xs),
        TypeAheadField<T>(
          controller: widget.controller,
          suggestionsController: suggestions,
          debounceDuration: const Duration(milliseconds: 300),
          suggestionsCallback: search,
          retainOnLoading: false,
          hideOnEmpty:
              verifying ||
              widget.controller.text.trim().isEmpty ||
              widget.selected != null,
          errorBuilder: (context, _) => Padding(
            padding: EdgeInsets.all(context.spacing.sm),
            child: Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: context.spacing.xs,
              children: [
                const Text('종목을 검색하지 못했어요.'),
                TextButton(onPressed: submit, child: const Text('다시 시도')),
              ],
            ),
          ),
          emptyBuilder: (context) => Padding(
            padding: EdgeInsets.all(context.spacing.sm),
            child: const Text('연관 종목이 없습니다.'),
          ),
          itemBuilder: widget.itemBuilder,
          onSelected: (item) {
            generation++;
            setState(() => verifying = false);
            widget.onSelected(item);
          },
          builder: (context, controller, focusNode) => TextField(
            controller: controller,
            focusNode: focusNode,
            textInputAction: TextInputAction.search,
            onChanged: (_) => _handleEdited(),
            onSubmitted: (_) => submit(),
            decoration: InputDecoration(
              hintText: '종목명 또는 티커',
              prefixIcon: Icon(
                VisualSpec.icon.search,
                size: VisualSpec.icon.sizeSmall,
              ),
              suffixIcon: verifying
                  ? const Align(
                      widthFactor: 1,
                      heightFactor: 1,
                      child: SizedBox.square(
                        dimension: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          semanticsLabel: '종목 검색 중',
                        ),
                      ),
                    )
                  : controller.text.isEmpty
                  ? null
                  : IconButton(
                      tooltip: '검색어 지우기',
                      icon: Icon(
                        VisualSpec.icon.close,
                        size: VisualSpec.icon.sizeSmall,
                      ),
                      onPressed: () {
                        controller.clear();
                        _handleEdited();
                        focusNode.requestFocus();
                      },
                    ),
            ),
          ),
        ),
        ?widget.selected,
        if (widget.message case final message?)
          Text(message, style: context.typography.meta),
      ],
    );
  }
}

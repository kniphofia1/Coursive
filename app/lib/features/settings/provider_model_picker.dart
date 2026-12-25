import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../theme/tokens.dart';
import '../assistant/assistant_controller.dart';
import 'model_meta.dart';
import '../../l10n/l10n.dart';

typedef ModelChoice = Map<String, dynamic>;

class ProviderModelPicker extends StatefulWidget {
  const ProviderModelPicker({
    super.key,
    required this.builtin,
    required this.providerId,
    required this.builtinModels,
    required this.offered,
    required this.source,
    required this.chosen,
    required this.manual,
    required this.canFetch,
    required this.busy,
    required this.error,
    required this.onFetch,
    required this.onCatalog,
    required this.onAdd,
    required this.onSelect,
  });
  final String providerId, source;
  final List<ModelChoice> builtinModels;
  final List<ModelChoice>? offered;
  final Map<String, ModelChoice> chosen;
  final TextEditingController manual;
  final bool builtin, canFetch, busy;
  final String? error;
  final VoidCallback onFetch, onAdd;
  final VoidCallback? onCatalog;
  final void Function(String, ModelChoice?) onSelect;
  @override
  State<ProviderModelPicker> createState() => _ProviderModelPickerState();
}

class _ProviderModelPickerState extends State<ProviderModelPicker> {
  final _q = TextEditingController();
  @override
  void dispose() {
    _q.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      widget.builtin ? _builtinModels(context) : _customModels(context);
  Widget _builtinModels(BuildContext context) {
    final tt = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;
    final a = context.watch<AssistantController>();
    final list = _filter(widget.builtinModels);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _searchField(context),
        const SizedBox(height: Space.sm),
        for (final m in list.take(80))
          ListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: Space.sm),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(Corners.md),
            ),
            selected:
                a.selected?['provider'] == widget.providerId &&
                a.selected?['model'] == m['id'],
            selectedTileColor: cs.secondaryContainer,
            enabled: m['available'] == true,
            title: Text('${m['name']}'),
            subtitle: Padding(
              padding: const EdgeInsets.only(top: 4),
              child: ModelBadges(m: m, dense: true),
            ),
            trailing: Text(
              '${m['id']}' == '${m['name']}' ? '' : '${m['id']}',
              style: tt.labelSmall?.copyWith(color: cs.outline),
            ),
            onTap: () =>
                a.setPrefs({'provider': widget.providerId, 'model': m['id']}),
          ),
        if (list.length > 80)
          Text(l10n.providerMoreModels(list.length - 80), style: tt.bodySmall),
      ],
    );
  }

  List<Map<String, dynamic>> _filter(List<Map<String, dynamic>> l) {
    final q = _q.text.trim().toLowerCase();
    if (q.isEmpty) return l;
    return l
        .where((m) => '${m['id']} ${m['name']}'.toLowerCase().contains(q))
        .toList();
  }

  Widget _searchField(BuildContext context) => TextField(
    controller: _q,
    onChanged: (_) => setState(() {}),
    decoration: InputDecoration(
      isDense: true,
      hintText: l10n.modelsSearch,
      prefixIcon: const Icon(Icons.search_rounded, size: 20),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(Corners.full),
        borderSide: BorderSide.none,
      ),
    ),
  );

  Future<void> _editModelVision(Map<String, dynamic> model) async {
    final value = await showDialog<String>(
      context: context,
      builder: (dialog) => SimpleDialog(
        title: Text(l10n.workspaceModelVision),
        children: [
          for (final entry in {
            'auto': l10n.workspaceAutomatic,
            'on': l10n.workspaceEnabled,
            'off': l10n.workspaceDisabled,
          }.entries)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(dialog, entry.key),
              child: Text(entry.value),
            ),
        ],
      ),
    );
    if (!mounted || value == null) return;
    final next = {...model};
    if (value == 'auto') {
      next.remove('vision');
    } else {
      next['vision'] = value == 'on';
    }
    widget.onSelect(model['id'] as String, next);
  }

  Widget _customModels(BuildContext context) {
    final tt = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;
    final offered = widget.offered == null ? null : _filter(widget.offered!);
    final canFetch = widget.canFetch;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.chosen.isNotEmpty) ...[
          Text(l10n.providerChosen, style: tt.labelLarge),
          const SizedBox(height: Space.xs),
          Wrap(
            spacing: Space.xs,
            runSpacing: Space.xs,
            children: [
              for (final m in widget.chosen.values)
                InputChip(
                  label: Text('${m['id']}'),
                  avatar: m['reasoning'] == true
                      ? const Icon(Icons.psychology_outlined, size: 16)
                      : null,
                  onPressed: () => _editModelVision(m),
                  onDeleted: () => widget.onSelect(m['id'] as String, null),
                ),
            ],
          ),
          const SizedBox(height: Space.md),
        ],
        Wrap(
          spacing: Space.sm,
          runSpacing: Space.sm,
          children: [
            FilledButton.tonalIcon(
              onPressed: widget.busy || !canFetch ? null : widget.onFetch,
              icon: widget.busy
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.cloud_download_outlined, size: 18),
              label: Text(
                canFetch
                    ? l10n.providerFetchModels
                    : l10n.providerFetchNeedsKey,
              ),
            ),
            if (widget.onCatalog != null)
              OutlinedButton.icon(
                onPressed: widget.busy ? null : widget.onCatalog,
                icon: const Icon(Icons.menu_book_outlined, size: 18),
                label: Text(l10n.providerFromCatalog),
              ),
          ],
        ),
        if (widget.error != null) ...[
          const SizedBox(height: Space.sm),
          Text(widget.error!, style: tt.bodySmall?.copyWith(color: cs.error)),
          if (widget.onCatalog != null)
            Text(l10n.providerNoModelList, style: tt.bodySmall),
        ],
        if (offered != null) ...[
          const SizedBox(height: Space.md),
          Row(
            children: [
              Expanded(child: _searchField(context)),
              const SizedBox(width: Space.sm),
              Text(
                l10n.providerOfferedCount(offered.length, widget.source),
                style: tt.labelSmall?.copyWith(color: cs.onSurfaceVariant),
              ),
            ],
          ),
          const SizedBox(height: Space.xs),
          // A Material surface, not a decoration, so the rows' ink stays visible.
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 440),
            child: Material(
              color: cs.surfaceContainerLow,
              borderRadius: BorderRadius.circular(Corners.lg),
              clipBehavior: Clip.antiAlias,
              child: offered.isEmpty
                  ? Padding(
                      padding: const EdgeInsets.all(Space.lg),
                      child: Text(l10n.providerNoMatch, style: tt.bodyMedium),
                    )
                  : ListView.builder(
                      shrinkWrap: true,
                      padding: const EdgeInsets.symmetric(vertical: Space.xs),
                      itemCount: offered.length,
                      itemBuilder: (context, i) {
                        final m = offered[i];
                        final on = widget.chosen.containsKey(m['id']);
                        return CheckboxListTile(
                          dense: true,
                          value: on,
                          controlAffinity: ListTileControlAffinity.leading,
                          title: Text('${m['id']}', style: tt.bodyMedium),
                          subtitle: m['known'] == false
                              ? Text(
                                  l10n.providerNotInCatalog,
                                  style: tt.labelSmall?.copyWith(
                                    color: cs.outline,
                                  ),
                                )
                              : ModelBadges(m: m, dense: true),
                          onChanged: (v) => widget.onSelect(
                            m['id'] as String,
                            v == true ? m : null,
                          ),
                        );
                      },
                    ),
            ),
          ),
        ],
        const SizedBox(height: Space.md),
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: widget.manual,
                onSubmitted: (_) => widget.onAdd(),
                decoration: InputDecoration(
                  isDense: true,
                  labelText: l10n.providerManualModel,
                  hintText: l10n.providerManualModelHint,
                ),
              ),
            ),
            const SizedBox(width: Space.sm),
            IconButton.filledTonal(
              onPressed: widget.onAdd,
              icon: const Icon(Icons.add_rounded),
            ),
          ],
        ),
        const SizedBox(height: Space.xs),
        Text(
          l10n.providerCatalogNote,
          style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
        ),
      ],
    );
  }
}

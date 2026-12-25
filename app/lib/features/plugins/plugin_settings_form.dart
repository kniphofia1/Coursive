import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../theme/tokens.dart';
import '../../widgets/pickers.dart';
import '../../l10n/l10n.dart';

class PluginSettingsForm extends StatefulWidget {
  const PluginSettingsForm({
    super.key,
    required this.schema,
    required this.values,
    required this.onSave,
  });
  final Map<String, dynamic> schema;
  final Map<String, dynamic> values;
  final ValueChanged<Map<String, dynamic>> onSave;
  @override
  State<PluginSettingsForm> createState() => _PluginSettingsFormState();
}

class _PluginSettingsFormState extends State<PluginSettingsForm> {
  late final Map<String, dynamic> _v = {...widget.values};
  final Map<String, TextEditingController> _text = {};
  final Map<String, String?> _errors = {};

  Map<String, Map<String, dynamic>> get _props => {
    for (final e in ((widget.schema['properties'] as Map?) ?? const {}).entries)
      '${e.key}': (e.value as Map).cast<String, dynamic>(),
  };

  @override
  void initState() {
    super.initState();
    for (final MapEntry(:key, :value) in _props.entries) {
      if (value['type'] == 'boolean' || value['enum'] != null) continue;
      final cur = _v[key] ?? value['default'];
      _text[key] = TextEditingController(
        text: cur == null ? '' : (cur is List ? cur.join(', ') : '$cur'),
      );
    }
  }

  @override
  void dispose() {
    for (final c in _text.values) {
      c.dispose();
    }
    super.dispose();
  }

  Object? _parse(Map<String, dynamic> p, String s) {
    s = s.trim();
    switch (p['type']) {
      case 'integer':
        return int.tryParse(s);
      case 'number':
        return num.tryParse(s);
      case 'array':
        final items = s.split(RegExp(r'[,，\s]+')).where((x) => x.isNotEmpty);
        final t = (p['items'] as Map?)?['type'];
        return [
          for (final x in items)
            t == 'string'
                ? x
                : (t == 'integer' ? int.tryParse(x) : num.tryParse(x)),
        ];
      default:
        return s;
    }
  }

  void _save() {
    final out = <String, dynamic>{..._v};
    _errors.clear();
    for (final MapEntry(:key, :value) in _text.entries) {
      final p = _props[key]!;
      final v = _parse(p, value.text);
      if (v == null || (v is List && v.contains(null))) {
        _errors[key] = l10n.pluginsSettingRequired(
          p['type'] == 'string'
              ? l10n.pluginsSettingText
              : l10n.pluginsSettingNumber,
        );
      } else if (v is num &&
          ((p['minimum'] is num && v < p['minimum']) ||
              (p['maximum'] is num && v > p['maximum']))) {
        _errors[key] = l10n.pluginsSettingRange(
          p['minimum'] ?? '',
          p['maximum'] ?? '',
        );
      } else {
        out[key] = v;
      }
    }
    setState(() {});
    if (_errors.isEmpty) widget.onSave(out);
  }

  @override
  Widget build(BuildContext context) {
    final tt = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final MapEntry(:key, value: p) in _props.entries)
          if (p['type'] == 'boolean')
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text('${p['title'] ?? key}'),
              subtitle: p['description'] == null
                  ? null
                  : Text('${p['description']}'),
              value: (_v[key] ?? p['default']) == true,
              onChanged: (v) => setState(() => _v[key] = v),
            )
          else if (p['enum'] is List)
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text('${p['title'] ?? key}'),
              subtitle: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (p['description'] != null) Text('${p['description']}'),
                  const SizedBox(height: Space.sm),
                  Wrap(
                    spacing: Space.sm,
                    runSpacing: Space.sm,
                    children: [
                      for (final o in p['enum'] as List)
                        ChoiceChip(
                          label: Text('$o'),
                          selected: (_v[key] ?? p['default']) == o,
                          onSelected: (_) => setState(() => _v[key] = o),
                        ),
                    ],
                  ),
                ],
              ),
            )
          else
            Padding(
              padding: const EdgeInsets.symmetric(vertical: Space.sm),
              child: TextField(
                controller: _text[key],
                keyboardType: p['type'] == 'string'
                    ? TextInputType.text
                    : TextInputType.number,
                inputFormatters: p['type'] == 'integer'
                    ? [FilteringTextInputFormatter.digitsOnly]
                    : null,
                decoration: InputDecoration(
                  labelText: '${p['title'] ?? key}',
                  helperText: p['description'] == null
                      ? null
                      : '${p['description']}',
                  errorText: _errors[key],
                  suffixIcon: p['format'] == 'path'
                      ? IconButton(
                          tooltip: l10n.pickerChooseFolder,
                          icon: const Icon(Icons.folder_open_outlined),
                          onPressed: () async {
                            final dir = await pickDirectory(
                              context,
                              initial: _text[key]!.text.trim(),
                            );
                            if (dir != null) _text[key]!.text = dir;
                          },
                        )
                      : null,
                ),
              ),
            ),
        const SizedBox(height: Space.sm),
        Align(
          alignment: Alignment.centerRight,
          child: FilledButton.tonal(
            onPressed: _save,
            child: Text(l10n.pluginsSaveSettings, style: tt.labelLarge),
          ),
        ),
      ],
    );
  }
}

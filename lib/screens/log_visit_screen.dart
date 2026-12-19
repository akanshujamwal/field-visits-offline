import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/app_exceptions.dart';
import '../core/app_log.dart';
import '../models/visit.dart';
import '../models/visit_draft.dart';
import '../visits_controller.dart';

/// Screen 2: log one visit. Saving is instant and works with no signal.
class LogVisitScreen extends StatefulWidget {
  const LogVisitScreen({super.key, required this.controller});

  final VisitsController controller;

  @override
  State<LogVisitScreen> createState() => _LogVisitScreenState();
}

class _LogVisitScreenState extends State<LogVisitScreen> {
  final _formKey = GlobalKey<FormState>();
  final _shop = TextEditingController();
  final _note = TextEditingController();
  Outcome? _outcome;
  bool _outcomeMissing = false;
  bool _saving = false;
  bool _saved = false;

  bool get _hasUnsavedInput =>
      !_saved &&
      (_shop.text.trim().isNotEmpty ||
          _note.text.trim().isNotEmpty ||
          _outcome != null);

  @override
  void dispose() {
    _shop.dispose();
    _note.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_saving) return; // a double tap must not save twice
    final fieldsOk = _formKey.currentState!.validate();
    setState(() => _outcomeMissing = _outcome == null);
    if (!fieldsOk || _outcome == null) return;

    setState(() => _saving = true);
    final messenger = ScaffoldMessenger.of(context);
    try {
      await widget.controller.logVisit(
        shopName: _shop.text,
        outcome: _outcome,
        note: _note.text,
      );
      if (!mounted) return;
      _saved = true;
      messenger.showSnackBar(const SnackBar(
        content: Text('Visit saved on your phone. It will sync automatically.'),
      ));
      Navigator.of(context).pop();
    } on AppException catch (e) {
      _showError(messenger, e.userMessage);
    } catch (e, st) {
      AppLog.error('Unexpected error saving a visit', e, st);
      _showError(messenger,
          "Couldn't save the visit. Your text is still here; please try again.");
    }
  }

  void _showError(ScaffoldMessengerState messenger, String message) {
    // Keep the form filled so nothing typed is lost.
    if (mounted) setState(() => _saving = false);
    messenger.showSnackBar(SnackBar(
      content: Text(message),
      backgroundColor: Colors.red.shade800,
      duration: const Duration(seconds: 6),
    ));
  }

  Future<bool> _confirmDiscard() async {
    final discard = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Discard this visit?'),
        content: const Text("What you've typed has not been saved."),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Keep editing'),
          ),
          TextButton(
            key: const Key('discard-visit'),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Discard'),
          ),
        ],
      ),
    );
    return discard ?? false;
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_hasUnsavedInput,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        final navigator = Navigator.of(context);
        if (await _confirmDiscard() && mounted) {
          setState(() => _saved = true); // allow the pop
          navigator.pop();
        }
      },
      child: Scaffold(
        appBar: AppBar(title: const Text('Log a visit')),
        body: SafeArea(
          child: Form(
            key: _formKey,
            onChanged: () => setState(() {}), // refresh canPop
            child: ListView(
              padding: const EdgeInsets.all(16),
              children: [
                TextFormField(
                  key: const Key('shop-name-field'),
                  controller: _shop,
                  autofocus: true,
                  enabled: !_saving,
                  textCapitalization: TextCapitalization.words,
                  textInputAction: TextInputAction.next,
                  maxLength: VisitDraft.shopNameMax,
                  maxLengthEnforcement: MaxLengthEnforcement.enforced,
                  inputFormatters: [
                    FilteringTextInputFormatter.deny(RegExp(r'[\n\r\t]')),
                  ],
                  decoration: const InputDecoration(
                    labelText: 'Shop name',
                    border: OutlineInputBorder(),
                  ),
                  validator: VisitDraft.validateShopName,
                ),
                const SizedBox(height: 8),
                Text('Outcome', style: Theme.of(context).textTheme.titleSmall),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final o in Outcome.values)
                      ChoiceChip(
                        key: Key('outcome-${o.name}'),
                        label: Text(o.label),
                        selected: _outcome == o,
                        onSelected: _saving
                            ? null
                            : (_) => setState(() {
                                  _outcome = o;
                                  _outcomeMissing = false;
                                }),
                      ),
                  ],
                ),
                if (_outcomeMissing)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text('Choose an outcome',
                        style: TextStyle(
                            color: Theme.of(context).colorScheme.error,
                            fontSize: 12)),
                  ),
                const SizedBox(height: 16),
                TextFormField(
                  key: const Key('note-field'),
                  controller: _note,
                  enabled: !_saving,
                  minLines: 3,
                  maxLines: 6,
                  maxLength: VisitDraft.noteMax,
                  maxLengthEnforcement: MaxLengthEnforcement.enforced,
                  textCapitalization: TextCapitalization.sentences,
                  decoration: const InputDecoration(
                    labelText: 'Note (optional)',
                    alignLabelWithHint: true,
                    border: OutlineInputBorder(),
                  ),
                  validator: VisitDraft.validateNote,
                ),
                const SizedBox(height: 16),
                FilledButton.icon(
                  key: const Key('save-visit'),
                  onPressed: _saving ? null : _save,
                  icon: _saving
                      ? const SizedBox.square(
                          dimension: 18,
                          child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.check),
                  label: const Text('Save visit'),
                  style: FilledButton.styleFrom(
                      minimumSize: const Size.fromHeight(52)),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

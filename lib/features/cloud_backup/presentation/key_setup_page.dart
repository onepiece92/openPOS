import 'dart:math';

import 'package:flutter/material.dart';

import 'package:pos_app/features/cloud_backup/crypto/envelope.dart';
import 'package:pos_app/features/cloud_backup/crypto/passphrase_strength.dart';
import 'package:pos_app/features/cloud_backup/state/cloud_controller.dart';

const kKeySetupTitle = 'Set a passphrase';
const kKeySetupBody = 'Your cloud backups are locked with this passphrase on '
    'this device. No one can reset it for you: if you lose both the '
    'passphrase and the recovery words, your cloud backups cannot be '
    'opened by anyone, including us. Backups on this device are not '
    'affected.';
const kKeyWordsTitle = 'Your recovery words';
const kKeyWordsBody = 'Write these 24 words down, in order, and keep them '
    'somewhere safe. They are shown only once.';
const kKeyWordsDone = 'I wrote them down';
const kKeyNoScreenshot = "Write them on paper. Don't take a screenshot or "
    'save them in photos, notes or email: anyone who sees them can open '
    'your backups.';
const kKeyGenerate = 'Generate a passphrase';
const kKeyGeneratedNote = 'Write this passphrase down too. You need it to '
    'unlock your backups on a new device.';
const kKeyCheckTitle = 'Check your words';
const kKeyCreating = 'Making your key. This can take a few seconds…';

/// First-time key setup: passphrase, the 24 recovery words, a check of
/// three of them, then the wrapped key is saved.
class KeySetupPage extends StatefulWidget {
  const KeySetupPage({super.key, required this.controller, Random? random})
      : _random = random;
  final CloudController controller;
  final Random? _random;

  @override
  State<KeySetupPage> createState() => _KeySetupPageState();
}

enum _Step { passphrase, creating, words, check, saving }

class _KeySetupPageState extends State<KeySetupPage> {
  final _pass = TextEditingController();
  final _again = TextEditingController();
  final _checks = List.generate(3, (_) => TextEditingController());
  _Step _step = _Step.passphrase;
  String? _problem;
  bool _show = false;
  PassphraseVerdict _verdict = checkPassphrase('');

  @override
  void initState() {
    super.initState();
    _pass.addListener(() {
      final v = checkPassphrase(_pass.text);
      if (v.score != _verdict.score || v.problem != _verdict.problem) {
        setState(() => _verdict = v);
      }
    });
  }

  void _generate() {
    final p = generatePassphrase(widget._random);
    _pass.text = p;
    _again.text = p;
    setState(() {
      _show = true;
      _problem = null;
    });
  }

  NewKeys? _keys;
  late List<int> _asked;

  @override
  void dispose() {
    _pass.dispose();
    _again.dispose();
    for (final c in _checks) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _create() async {
    final problem = CloudController.passphraseProblem(_pass.text) ??
        (_pass.text != _again.text ? "The passphrases don't match." : null);
    if (problem != null) return setState(() => _problem = problem);
    setState(() {
      _problem = null;
      _step = _Step.creating;
    });
    final keys = await widget.controller.createKeys(_pass.text);
    final r = widget._random ?? Random.secure();
    final picks = <int>{};
    while (picks.length < 3) {
      picks.add(r.nextInt(keys.recoveryWords.length));
    }
    if (!mounted) return;
    setState(() {
      _keys = keys;
      _asked = picks.toList()..sort();
      _step = _Step.words;
    });
  }

  Future<void> _check() async {
    final words = _keys!.recoveryWords;
    for (var i = 0; i < 3; i++) {
      if (_checks[i].text.trim().toLowerCase() != words[_asked[i]]) {
        return setState(() => _problem =
            "Word ${_asked[i] + 1} doesn't match. Look at your list again.");
      }
    }
    setState(() {
      _problem = null;
      _step = _Step.saving;
    });
    await widget.controller.commitKeys(_keys!);
    if (!mounted) return;
    // Another device set it up first: back to the screen, which asks for
    // that device's passphrase.
    if (widget.controller.stage == CloudStage.locked) {
      Navigator.of(context).pop();
      return;
    }
    if (widget.controller.error != null) {
      setState(() {
        _problem = widget.controller.error;
        _step = _Step.check;
      });
      return;
    }
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final tt = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;
    final problem = _problem == null
        ? const SizedBox.shrink()
        : Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(_problem!,
                key: const ValueKey('key-problem'),
                style: tt.bodyMedium?.copyWith(color: cs.error)),
          );
    final List<Widget> body;
    switch (_step) {
      case _Step.passphrase:
        body = [
          Text(kKeySetupBody, style: tt.bodyMedium),
          const SizedBox(height: 16),
          TextField(
            key: const ValueKey('key-pass'),
            controller: _pass,
            obscureText: !_show,
            enableSuggestions: false,
            autocorrect: false,
            decoration: InputDecoration(
                labelText: 'Passphrase',
                helperText: 'At least $kMinPassphraseLength characters: '
                    'three or more words, or a mix of letters, numbers '
                    'and symbols',
                helperMaxLines: 2,
                suffixIcon: IconButton(
                  tooltip: _show ? 'Hide' : 'Show',
                  icon: Icon(_show ? Icons.visibility_off : Icons.visibility),
                  onPressed: () => setState(() => _show = !_show),
                )),
          ),
          const SizedBox(height: 8),
          Semantics(
            label: 'Passphrase strength: ${_strengthLabel(_verdict)}',
            child: LinearProgressIndicator(
              key: const ValueKey('key-meter'),
              value: _pass.text.isEmpty ? 0 : max(0.05, _verdict.score),
              color: switch (_verdict.strength) {
                PassphraseStrength.tooWeak => cs.error,
                PassphraseStrength.fair => cs.tertiary,
                PassphraseStrength.strong => cs.primary,
              },
            ),
          ),
          if (_pass.text.isNotEmpty)
            Text(_strengthLabel(_verdict),
                key: const ValueKey('key-meter-label'), style: tt.bodySmall),
          TextField(
            key: const ValueKey('key-pass-again'),
            controller: _again,
            obscureText: !_show,
            enableSuggestions: false,
            autocorrect: false,
            decoration: const InputDecoration(labelText: 'Passphrase again'),
          ),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              key: const ValueKey('key-generate'),
              icon: const Icon(Icons.casino_outlined),
              onPressed: _generate,
              label: const Text(kKeyGenerate),
            ),
          ),
          if (_show && _pass.text.isNotEmpty && _pass.text == _again.text)
            Text(kKeyGeneratedNote, style: tt.bodySmall),
          problem,
          const SizedBox(height: 16),
          FilledButton(
              key: const ValueKey('key-continue'),
              onPressed: _create,
              child: const Text('Continue')),
        ];
      case _Step.creating:
      case _Step.saving:
        body = [
          const SizedBox(height: 32),
          const Center(child: CircularProgressIndicator()),
          const SizedBox(height: 16),
          Text(_step == _Step.creating ? kKeyCreating : 'Saving…',
              textAlign: TextAlign.center),
        ];
      case _Step.words:
        final words = _keys!.recoveryWords;
        body = [
          Text(kKeyWordsTitle, style: tt.titleMedium),
          const SizedBox(height: 8),
          Text(kKeyWordsBody, style: tt.bodyMedium),
          const SizedBox(height: 8),
          Text(kKeyNoScreenshot,
              key: const ValueKey('key-no-screenshot'),
              style: tt.bodySmall?.copyWith(color: cs.error)),
          const SizedBox(height: 16),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (var i = 0; i < words.length; i++)
                Chip(
                    key: ValueKey('key-word-$i'),
                    label: Text('${i + 1}. ${words[i]}')),
            ],
          ),
          const SizedBox(height: 16),
          FilledButton(
              key: const ValueKey('key-words-done'),
              onPressed: () => setState(() => _step = _Step.check),
              child: const Text(kKeyWordsDone)),
        ];
      case _Step.check:
        body = [
          Text(kKeyCheckTitle, style: tt.titleMedium),
          const SizedBox(height: 8),
          for (var i = 0; i < 3; i++)
            TextField(
              key: ValueKey('key-check-$i'),
              controller: _checks[i],
              autocorrect: false,
              enableSuggestions: false,
              decoration: InputDecoration(labelText: 'Word ${_asked[i] + 1}'),
            ),
          problem,
          const SizedBox(height: 16),
          FilledButton(
              key: const ValueKey('key-check-done'),
              onPressed: _check,
              child: const Text('Finish')),
          TextButton(
              onPressed: () => setState(() => _step = _Step.words),
              child: const Text('Show the words again')),
        ];
    }
    return Scaffold(
      appBar: AppBar(title: const Text(kKeySetupTitle)),
      body: ListView(padding: const EdgeInsets.all(16), children: body),
    );
  }
}

String _strengthLabel(PassphraseVerdict v) => switch (v.strength) {
      PassphraseStrength.tooWeak => v.problem ?? 'Too weak',
      PassphraseStrength.fair => 'Fair',
      PassphraseStrength.strong => 'Strong',
    };

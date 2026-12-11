import 'dart:async';

import 'package:flutter/material.dart';

import '../db.dart';
import '../describe.dart';
import '../widgets.dart';
import '../models.dart';
import '../query.dart';

/// Full-screen search box with tag autocomplete, like Violet's search bar.
class SearchBarPage extends StatefulWidget {
  const SearchBarPage({super.key, required this.initial});
  final String initial;

  @override
  State<SearchBarPage> createState() => _SearchBarPageState();
}

class _SearchBarPageState extends State<SearchBarPage> {
  late final TextEditingController _ctl =
      TextEditingController(text: widget.initial.isEmpty ? '' : '${widget.initial} ');
  Timer? _debounce;
  List<TagCount> _suggestions = [];
  List<TagCount> _popular = [];
  int _gen = 0;

  /// Describe mode: the box takes a plain sentence, turned into tags.
  bool _describe = false;
  List<Tag> _described = const [];
  bool _working = false;

  @override
  void initState() {
    super.initState();
    _ctl.selection = TextSelection.collapsed(offset: _ctl.text.length);
    _ctl.addListener(_onChanged);
    db.suggest('', limit: 60).then((v) {
      if (mounted) setState(() => _popular = v);
    });
    _onChanged();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _ctl.dispose();
    super.dispose();
  }

  void _onChanged() {
    _debounce?.cancel();
    _debounce = Timer(Duration(milliseconds: _describe ? 400 : 150), _describe ? _interpret : _suggest);
  }

  Future<void> _interpret() async {
    final gen = ++_gen;
    final tags = await Describer(db).describe(_ctl.text);
    if (gen == _gen && mounted) setState(() => _described = tags);
  }

  void _toggleDescribe() {
    setState(() {
      _describe = !_describe;
      _suggestions = [];
      _described = const [];
      _ctl.clear();
    });
  }

  Future<void> _suggest() async {
    var token = lastToken(_ctl.text);
    if (token.startsWith('-')) token = token.substring(1);
    final gen = ++_gen;
    if (token.isEmpty) {
      if (mounted) setState(() => _suggestions = []);
      return;
    }
    String? ns;
    var text = token;
    final colon = token.indexOf(':');
    if (colon > 0) {
      final raw = token.substring(0, colon).toLowerCase();
      ns = namespaceAliases[raw] ?? raw;
      text = token.substring(colon + 1);
    }
    final list = await db.suggest(text, ns: ns);
    if (gen == _gen && mounted) setState(() => _suggestions = list);
  }

  void _pick(Tag t) {
    final next = replaceLastToken(_ctl.text, t.token);
    _ctl.value = TextEditingValue(
      text: next,
      selection: TextSelection.collapsed(offset: next.length),
    );
  }

  Future<void> _submit() async {
    if (!_describe) {
      Navigator.of(context).pop(_ctl.text.trim());
      return;
    }
    setState(() => _working = true);
    final d = Describer(db);
    final tags = await d.describe(_ctl.text);
    final q = d.looseQuery(tags);
    if (!mounted) return;
    setState(() => _working = false);
    if (q.isEmpty) {
      showSnack(context, "Couldn't match that description to any tags. Try other words.");
      return;
    }
    Navigator.of(context).pop(q);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
              child: Hero(
                tag: 'searchbar',
                child: Material(
                  color: theme.colorScheme.surfaceContainerHigh,
                  borderRadius: BorderRadius.circular(28),
                  child: Row(
                    children: [
                      IconButton(
                        icon: const Icon(Icons.arrow_back),
                        onPressed: () => Navigator.of(context).pop(),
                      ),
                      Expanded(
                        child: TextField(
                          controller: _ctl,
                          autofocus: true,
                          autocorrect: false,
                          enableSuggestions: false,
                          textInputAction: TextInputAction.search,
                          onSubmitted: (_) => _submit(),
                          decoration: InputDecoration(
                            hintText: _describe ? 'Describe the comic…' : 'Search titles or tags',
                            border: InputBorder.none,
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: _describe ? 'Back to tag search' : 'Describe it',
                        isSelected: _describe,
                        icon: const Icon(Icons.auto_awesome_outlined),
                        selectedIcon: Icon(Icons.auto_awesome, color: theme.colorScheme.primary),
                        onPressed: _toggleDescribe,
                      ),
                      IconButton(
                        icon: const Icon(Icons.clear),
                        onPressed: () => _ctl.clear(),
                      ),
                      _working
                          ? const Padding(
                              padding: EdgeInsets.all(12),
                              child:
                                  SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.4)),
                            )
                          : IconButton(icon: const Icon(Icons.search), onPressed: _submit),
                    ],
                  ),
                ),
              ),
            ),
            if (_describe)
              Expanded(child: _describeHelp(theme))
            else
              Expanded(
                child: _suggestions.isNotEmpty
                    ? ListView.builder(
                        itemCount: _suggestions.length,
                        itemBuilder: (_, i) {
                          final s = _suggestions[i];
                          return ListTile(
                            dense: true,
                            leading: Icon(Icons.local_offer_outlined, color: namespaceColor(s.tag.ns), size: 20),
                            title: Text(s.tag.name),
                            subtitle: Text(s.tag.ns),
                            trailing: Text('${s.count}', style: TextStyle(color: theme.colorScheme.outline)),
                            onTap: () => _pick(s.tag),
                          );
                        },
                      )
                    : ListView(
                        padding: const EdgeInsets.all(16),
                        children: [
                          Text('How to search', style: theme.textTheme.titleSmall),
                          const SizedBox(height: 8),
                          _help(theme, 'romance', 'title or tag contains the word'),
                          _help(theme, 'tag:school_life', 'has a tag (use _ for spaces)'),
                          _help(theme, 'artist:name',
                              'by an artist (also group:, series:, character:, language:, type:)'),
                          _help(theme, '-tag:horror', 'leave out a tag'),
                          _help(theme, 'source:mangadex', 'only one site'),
                          if (_popular.isNotEmpty) ...[
                            const SizedBox(height: 20),
                            Text('Popular tags', style: theme.textTheme.titleSmall),
                            const SizedBox(height: 8),
                            Wrap(
                              spacing: 6,
                              runSpacing: 6,
                              children: [
                                for (final t in _popular)
                                  TagChip(tag: t.tag, count: t.count, onTap: () => _pick(t.tag)),
                              ],
                            ),
                          ],
                        ],
                      ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _describeHelp(ThemeData theme) => ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text('Describe it', style: theme.textTheme.titleSmall),
          const SizedBox(height: 6),
          Text(
              'Write what you remember in plain words, like "blue slime girl buys a defective android boy, '
              'futuristic, western". Spellbook picks out the tags it knows and shows the comics that match the most '
              'of them first.',
              style: theme.textTheme.bodySmall),
          const SizedBox(height: 16),
          if (_described.isNotEmpty) ...[
            Text('Will look for', style: theme.textTheme.titleSmall),
            const SizedBox(height: 8),
            Wrap(spacing: 6, runSpacing: 6, children: [for (final t in _described) TagChip(tag: t)]),
            const SizedBox(height: 12),
            Text('You can edit the search after it runs.', style: theme.textTheme.bodySmall),
          ],
        ],
      );

  Widget _help(ThemeData theme, String example, String what) => Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 140,
              child: Text(example, style: TextStyle(fontFamily: 'monospace', color: theme.colorScheme.primary)),
            ),
            Expanded(child: Text(what, style: theme.textTheme.bodySmall)),
          ],
        ),
      );
}

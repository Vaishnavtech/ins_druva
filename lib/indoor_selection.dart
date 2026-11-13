import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'indoor_map.dart';

enum IndoorSelectionStep { initial, from, to, review }

/// The map pins and location cards both use [pick]. A preview stays selected
/// until explicitly confirmed, even if the user spends time studying the map.
class IndoorSelection extends ChangeNotifier {
  IndoorSelection(this.map);

  final IndoorMap map;
  IndoorSelectionStep _step = IndoorSelectionStep.initial;
  IndoorFeature? _start, _destination, _candidate;
  bool _open = false;
  IndoorFeature? _routedFrom, _routedTo;
  List<Offset>? _cachedRoute;
  double? _distance;

  IndoorSelectionStep get step => _step;
  IndoorFeature? get start => _start;
  IndoorFeature? get destination => _destination;
  IndoorFeature? get candidate => _candidate;
  bool get trayOpen => _open;
  bool get canGoBack => _step != IndoorSelectionStep.initial;
  bool get selectingStart =>
      _step == IndoorSelectionStep.initial || _step == IndoorSelectionStep.from;
  List<Offset>? get route =>
      _step == IndoorSelectionStep.review ? _cachedRoute : null;
  double? get distanceMetres =>
      _step == IndoorSelectionStep.review ? _distance : null;

  void toggleTray() {
    if (_step == IndoorSelectionStep.review || map.spots.length < 2) return;
    if (_step == IndoorSelectionStep.initial) _step = IndoorSelectionStep.from;
    _open = !_open;
    notifyListeners();
  }

  void pick(IndoorFeature feature) {
    if (_step == IndoorSelectionStep.review ||
        map.spots.length < 2 ||
        !map.spots.contains(feature) ||
        (!selectingStart && feature == _start))
      return;
    if (_step == IndoorSelectionStep.initial) _step = IndoorSelectionStep.from;
    if (feature != _candidate) {
      _candidate = feature;
      HapticFeedback.selectionClick();
    } else if (selectingStart) {
      _start = feature;
      if (_destination == feature) _destination = null;
      _step = IndoorSelectionStep.to;
      _candidate = _destination;
      _open = false;
    } else {
      _destination = feature;
      if (_start != _routedFrom || _destination != _routedTo) {
        _routedFrom = _start;
        _routedTo = _destination;
        _cachedRoute = map.route(_start!.arrival, feature.arrival);
        _distance = _cachedRoute == null
            ? null
            : IndoorMap.pathLength(_cachedRoute!);
      }
      _step = IndoorSelectionStep.review;
      _candidate = null;
      _open = false;
    }
    notifyListeners();
  }

  void back() {
    switch (_step) {
      case IndoorSelectionStep.initial:
        return;
      case IndoorSelectionStep.from:
        _step = IndoorSelectionStep.initial;
        _open = false;
        _candidate = _start;
      case IndoorSelectionStep.to:
        _step = IndoorSelectionStep.from;
        _open = true;
        _candidate = _start;
      case IndoorSelectionStep.review:
        _step = IndoorSelectionStep.to;
        _open = true;
        _candidate = _destination;
    }
    notifyListeners();
  }

  void reset() {
    _step = IndoorSelectionStep.initial;
    _start = _destination = _candidate = null;
    _open = false;
    notifyListeners();
  }
}

const _glass = Color(0xe9112029);
const _edge = Color(0xff40535b);
const _subtle = Color(0xffb8c9ce);
const _aqua = Color(0xff96ebd5);

/// Place at the bottom of a SafeArea, independently from the full-screen map.
class IndoorSelectionDock extends StatelessWidget {
  const IndoorSelectionDock({
    super.key,
    required this.selection,
    required this.onStart,
  });

  final IndoorSelection selection;
  final VoidCallback onStart;

  @override
  Widget build(BuildContext context) {
    final reducedMotion = MediaQuery.disableAnimationsOf(context);
    return ListenableBuilder(
      listenable: selection,
      builder: (context, _) {
        final reviewing = selection.step == IndoorSelectionStep.review;
        final available = selection.map.spots.length >= 2;
        return ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TweenAnimationBuilder<double>(
                duration: reducedMotion
                    ? Duration.zero
                    : const Duration(milliseconds: 300),
                curve: selection.trayOpen
                    ? Curves.easeOutCubic
                    : Curves.easeInCubic,
                tween: Tween<double>(end: selection.trayOpen ? 1 : 0),
                builder: (context, openness, child) => ClipRect(
                  child: Align(
                    heightFactor: openness,
                    alignment: Alignment.bottomCenter,
                    child: FractionalTranslation(
                      translation: Offset(0, 1 - openness),
                      child: IgnorePointer(
                        ignoring: !selection.trayOpen,
                        child: ExcludeSemantics(
                          excluding: !selection.trayOpen || openness == 0,
                          child: child,
                        ),
                      ),
                    ),
                  ),
                ),
                child: _LocationCards(selection: selection),
              ),
              _DockSurface(
                child: AnimatedSwitcher(
                  duration: reducedMotion
                      ? Duration.zero
                      : const Duration(milliseconds: 260),
                  switchInCurve: Curves.easeOut,
                  switchOutCurve: Curves.easeIn,
                  transitionBuilder: (child, animation) => FadeTransition(
                    opacity: animation,
                    child: SlideTransition(
                      position: animation.drive(
                        Tween(begin: const Offset(.025, 0), end: Offset.zero),
                      ),
                      child: child,
                    ),
                  ),
                  child: !available
                      ? const Padding(
                          padding: EdgeInsets.all(12),
                          child: Text(
                            'Add two named locations in Map Studio to plan a route.',
                          ),
                        )
                      : reviewing
                      ? _Review(
                          key: const ValueKey('review'),
                          selection: selection,
                          onStart: onStart,
                        )
                      : _Choose(
                          key: ValueKey(selection.selectingStart),
                          selection: selection,
                        ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _DockSurface extends StatelessWidget {
  const _DockSurface({required this.child});
  final Widget child;
  @override
  Widget build(BuildContext context) => Material(
    color: _glass,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(18),
      side: const BorderSide(color: _edge, width: .7),
    ),
    clipBehavior: Clip.antiAlias,
    child: child,
  );
}

class _Choose extends StatelessWidget {
  const _Choose({super.key, required this.selection});
  final IndoorSelection selection;

  @override
  Widget build(BuildContext context) {
    final candidate = selection.candidate;
    final origin = selection.selectingStart;
    final title =
        candidate?.name ??
        (origin ? 'Where are you starting?' : 'Where are you going?');
    final hint = candidate == null
        ? 'Tap a map pin or open the list.'
        : 'Tap the same pin or card to confirm.';
    return Padding(
      padding: const EdgeInsets.fromLTRB(15, 10, 10, 10),
      child: Row(
        children: [
          Expanded(
            child: Semantics(
              liveRegion: true,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    hint,
                    style: const TextStyle(fontSize: 12, color: _subtle),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(width: 8),
          Semantics(
            expanded: selection.trayOpen,
            child: TextButton(
              onPressed: selection.toggleTray,
              style: TextButton.styleFrom(
                foregroundColor: Colors.white,
                backgroundColor: const Color(0xff2a404a),
                minimumSize: const Size(68, 48),
                padding: const EdgeInsets.symmetric(horizontal: 12),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(13),
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(origin ? 'From' : 'To'),
                  const SizedBox(width: 3),
                  Icon(
                    selection.trayOpen ? Icons.expand_less : Icons.expand_more,
                    size: 18,
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _LocationCards extends StatefulWidget {
  const _LocationCards({required this.selection});
  final IndoorSelection selection;
  @override
  State<_LocationCards> createState() => _LocationCardsState();
}

class _LocationCardsState extends State<_LocationCards> {
  final _scroll = ScrollController();
  late bool _wasOpen;
  IndoorFeature? _lastCandidate;
  late bool _wasOrigin;

  @override
  void initState() {
    super.initState();
    _wasOpen = false;
    _wasOrigin = widget.selection.selectingStart;
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _showSelection(double cardExtent) {
    final selection = widget.selection;
    final changed =
        !_wasOpen ||
        _wasOrigin != selection.selectingStart ||
        _lastCandidate != selection.candidate;
    _wasOpen = selection.trayOpen;
    _wasOrigin = selection.selectingStart;
    _lastCandidate = selection.candidate;
    if (!selection.trayOpen || !changed) return;
    final index = selection.map.spots.indexWhere(
      (f) => f == selection.candidate,
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients || !selection.trayOpen) return;
      final pos = _scroll.position;
      final start = 8 + index * cardExtent;
      final end = start + cardExtent;
      if (index == -1) {
        _scroll.jumpTo(0);
      } else if (start < pos.pixels ||
          end > pos.pixels + pos.viewportDimension) {
        final offset = (start - (pos.viewportDimension - cardExtent) / 2)
            .clamp(0.0, pos.maxScrollExtent)
            .toDouble();
        if (MediaQuery.disableAnimationsOf(context)) {
          _scroll.jumpTo(offset);
        } else {
          _scroll.animateTo(
            offset,
            duration: const Duration(milliseconds: 180),
            curve: Curves.easeOut,
          );
        }
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final selection = widget.selection;
    final scaler = MediaQuery.textScalerOf(context);
    final cardExtent = (scaler.scale(14) * 9.2).clamp(126.0, 230.0).toDouble();
    final height = math.max(48.0, 12 + scaler.scale(14) * 2.6);
    _showSelection(cardExtent);
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: _DockSurface(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: SizedBox(
            height: height,
            child: ListView.builder(
              scrollDirection: Axis.horizontal,
              controller: _scroll,
              primary: false,
              padding: const EdgeInsets.symmetric(horizontal: 8),
              itemCount: selection.map.spots.length,
              itemExtent: cardExtent,
              itemBuilder: (context, index) {
                final place = selection.map.spots[index];
                final selected = selection.candidate == place;
                final disabled =
                    !selection.selectingStart && selection.start == place;
                final message = selected
                    ? 'Tap again to confirm'
                    : 'Preview on map';
                return Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: Semantics(
                    button: true,
                    enabled: !disabled,
                    selected: selected,
                    label: place.name,
                    hint: disabled ? 'Starting location' : message,
                    onTap: disabled ? null : () => selection.pick(place),
                    child: ExcludeSemantics(
                      child: Material(
                        color: selected
                            ? const Color(0xff2c5b53)
                            : const Color(0xff253943),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                          side: BorderSide(
                            color: selected ? _aqua : Colors.transparent,
                          ),
                        ),
                        clipBehavior: Clip.antiAlias,
                        child: InkWell(
                          onTap: disabled ? null : () => selection.pick(place),
                          child: Center(
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 7,
                              ),
                              child: Text(
                                place.name,
                                textAlign: TextAlign.center,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w600,
                                  height: 1.12,
                                  color: disabled
                                      ? Colors.white38
                                      : Colors.white,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

class _Review extends StatelessWidget {
  const _Review({super.key, required this.selection, required this.onStart});
  final IndoorSelection selection;
  final VoidCallback onStart;
  @override
  Widget build(BuildContext context) {
    final distance = selection.distanceMetres;
    final mins = distance == null
        ? 0
        : math.max(1, (distance / 1.3 / 60).ceil());
    final caption = distance == null
        ? 'No walkable route connects these locations.'
        : '${distance.round()} m · about $mins min walk';
    final detail = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '${selection.start!.name} → ${selection.destination!.name}',
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w600,
            color: Colors.white,
          ),
        ),
        const SizedBox(height: 3),
        Text(caption, style: const TextStyle(fontSize: 12, color: _subtle)),
      ],
    );
    final cta = FilledButton(
      onPressed: distance == null ? null : onStart,
      style: FilledButton.styleFrom(
        backgroundColor: _aqua,
        foregroundColor: const Color(0xff11302a),
        minimumSize: const Size(48, 48),
        padding: const EdgeInsets.symmetric(horizontal: 12),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(13)),
      ),
      child: const Text('Start guidance'),
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(15, 10, 10, 10),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final scaled = MediaQuery.textScalerOf(context).scale(14);
          if (constraints.maxWidth < 250 || scaled > 21) {
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [detail, const SizedBox(height: 5), cta],
            );
          }
          return Row(
            children: [
              Expanded(child: detail),
              const SizedBox(width: 8),
              cta,
            ],
          );
        },
      ),
    );
  }
}

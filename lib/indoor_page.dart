import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'indoor_floor_plan.dart';
import 'indoor_files.dart';
import 'indoor_guidance.dart';
import 'indoor_map.dart';

class IndoorPage extends StatefulWidget {
  const IndoorPage({super.key});

  @override
  State<IndoorPage> createState() => _IndoorPageState();
}

class _IndoorPageState extends State<IndoorPage> {
  IndoorMap? _map;
  List<Offset>? _route;
  double? _progress;

  void _updateRoute() {
    final start = _start, end = _destination;
    _route = start == null || end == null || start == end
        ? null
        : _map?.route(start.arrival, end.arrival);
  }

  IndoorFeature? _start, _destination;
  IndoorGuidance? _guidance;
  StreamSubscription<dynamic>? _walk;
  String? _message;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load(
      () async =>
          await IndoorFiles.last() ?? await IndoorFiles.open(sample: true),
    );
  }

  Future<void> _load(Future<IndoorMap?> Function() read) async {
    setState(() {
      _loading = true;
      _message = null;
    });
    try {
      final map = await read();
      if (!mounted || map == null) return;
      _map = map;
      _start = map.spots.firstOrNull;
      _destination = map.spots.skip(1).firstOrNull;
      _updateRoute();
    } catch (error) {
      if (mounted) _message = 'Could not open the floor map. $error';
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _begin() {
    final map = _map!, start = _start!, destination = _destination!;
    final route = _route;
    if (route == null || route.isEmpty) {
      setState(() => _message = 'No walkable route connects these locations.');
      return;
    }
    final guidance = IndoorGuidance(
      map: map,
      start: start,
      destination: destination,
      route: route,
    );
    setState(() {
      _guidance = guidance;
      _message = null;
    });
    if (guidance.arrived) return;
    _walk = const EventChannel('druva/walk')
        .receiveBroadcastStream({'indoor': true})
        .listen(
          (event) {
            if (!mounted || _guidance != guidance || !guidance.update(event))
              return;
            if (guidance.arrived) _cancelWalk();
            setState(() {});
          },
          onError: (Object error) {
            if (!mounted || _guidance != guidance) return;
            _end('Walk tracking is unavailable. $error');
          },
          onDone: () {
            if (mounted && _guidance == guidance && !guidance.arrived) {
              _end('Walk tracking ended.');
            }
          },
        );
  }

  void _cancelWalk() {
    _walk?.cancel();
    _walk = null;
  }

  void _end([String? message]) {
    _cancelWalk();
    setState(() {
      _guidance = null;
      _message = message;
    });
  }

  @override
  void dispose() {
    _cancelWalk();
    super.dispose();
  }

  Widget _spots(
    String label,
    Iterable<IndoorFeature> spots,
    IndoorFeature? selected,
    ValueChanged<IndoorFeature> choose, {
    Color? color,
  }) {
    return InputDecorator(
      decoration: InputDecoration(
        labelText: label,
        icon: color == null ? null : Icon(Icons.circle, size: 12, color: color),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<IndoorFeature>(
          isExpanded: true,
          value: selected,
          items: [
            for (final spot in spots)
              DropdownMenuItem(value: spot, child: Text(spot.name)),
          ],
          onChanged: (spot) {
            if (spot != null)
              setState(() {
                _message = null;
                choose(spot);
              });
          },
        ),
      ),
    );
  }

  Offset? _previewPosition(List<Offset>? route) {
    if (_progress == null || route == null || route.isEmpty) return null;
    var metres = IndoorMap.pathLength(route) * _progress!;
    for (var i = 1; i < route.length; i++) {
      final length = (route[i] - route[i - 1]).distance;
      if (length > 0 && metres <= length) {
        return Offset.lerp(route[i - 1], route[i], metres / length);
      }
      metres -= length;
    }
    return route.last;
  }

  @override
  Widget build(BuildContext context) {
    final map = _map, guidance = _guidance;
    final route = guidance?.route ?? _route;
    final distance = route == null ? null : IndoorMap.pathLength(route);
    final preview = _progress != null;
    final theme = Theme.of(context).textTheme;
    return Scaffold(
      backgroundColor: const Color(0xff101b21),
      appBar: AppBar(
        backgroundColor: const Color(0xff101b21),
        title: const Text('Indoor navigation'),
        actions: [
          if (!_loading && guidance == null && !preview && !kIsWeb)
            PopupMenuButton<bool>(
              icon: const Icon(Icons.folder_open_outlined),
              tooltip: 'Choose floor map',
              itemBuilder: (_) => const [
                PopupMenuItem(value: false, child: Text('Open floor map')),
                PopupMenuItem(value: true, child: Text('Use sample map')),
              ],
              onSelected: (sample) =>
                  _load(() => IndoorFiles.open(sample: sample)),
            ),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(18, 8, 18, 20),
              children: [
                if (_loading)
                  const LinearProgressIndicator()
                else if (map != null) ...[
                  Text(
                    map.levelName,
                    style: theme.labelLarge?.copyWith(
                      color: const Color(0xffa6b9c2),
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    map.name,
                    style: theme.headlineMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 14),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(16),
                    child: ColoredBox(
                      color: const Color(0xff18292f),
                      child: AspectRatio(
                        aspectRatio: 1.65,
                        child: Semantics(
                          image: true,
                          label: 'Floor plan of ${map.name}',
                          child: CustomPaint(
                            painter: IndoorFloorPlan(
                              map,
                              route,
                              _start,
                              _destination,
                              guidance?.position ?? _previewPosition(route),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 18),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          guidance?.instruction ??
                              (preview ? 'Route preview' : 'Walking route'),
                          style: theme.titleLarge?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      if (distance != null)
                        Text(
                          '${(guidance?.remainingMetres ?? distance * (1 - (_progress ?? 0))).toStringAsFixed(1)} m',
                          style: theme.titleMedium?.copyWith(
                            color: IndoorFloorPlan.aqua,
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  if (guidance == null && !preview) ...[
                    if (map.spots.length < 2)
                      const Text(
                        'Add a start and destination in Map Studio to plan a route.',
                      )
                    else ...[
                      _spots(
                        'From',
                        map.spots,
                        _start,
                        (spot) {
                          _start = spot;
                          _updateRoute();
                        },
                        color: IndoorFloorPlan.aqua,
                      ),
                      _spots(
                        'To',
                        map.spots,
                        _destination,
                        (spot) {
                          _destination = spot;
                          _updateRoute();
                        },
                        color: IndoorFloorPlan.orange,
                      ),
                      if (_start != _destination && route == null)
                        const Text('No walkable route connects these locations.'),
                      const SizedBox(height: 14),
                      FilledButton.icon(
                        style: FilledButton.styleFrom(
                          backgroundColor: IndoorFloorPlan.aqua,
                          foregroundColor: const Color(0xff102723),
                        ),
                        icon: Icon(
                          kIsWeb
                              ? Icons.route_outlined
                              : Icons.navigation_outlined,
                        ),
                        label: Text(
                          kIsWeb ? 'Preview route' : 'Start guidance',
                        ),
                        onPressed: route == null
                            ? null
                            : kIsWeb
                            ? () => setState(() => _progress = 0)
                            : _begin,
                      ),
                      if (!kIsWeb)
                        TextButton(
                          onPressed: route == null
                              ? null
                              : () => setState(() => _progress = 0),
                          child: const Text('Preview route'),
                        ),
                    ],
                  ] else if (preview) ...[
                    Text('${_start!.name} → ${_destination!.name}'),
                    const SizedBox(height: 8),
                    Slider(
                      value: _progress!,
                      activeColor: IndoorFloorPlan.aqua,
                      semanticFormatterCallback: (v) =>
                          '${(v * 100).round()} percent of route',
                      onChanged: (v) => setState(() => _progress = v),
                    ),
                    TextButton(
                      onPressed: () => setState(() => _progress = null),
                      child: const Text('Edit route'),
                    ),
                  ] else if (guidance != null) ...[
                    Text('Destination · ${guidance.destination.name}'),
                    if (guidance.trackingNotice case final notice?)
                      Text(notice),
                    if (guidance.needsAnchor && !guidance.arrived)
                      _spots(
                        'Confirm your current Spot',
                        guidance.map.spots,
                        null,
                        (spot) {
                          if (!guidance.reanchor(spot)) {
                            _message =
                                'No route from this Spot to the destination.';
                          } else if (guidance.arrived) {
                            _cancelWalk();
                          }
                        },
                      )
                    else if (!guidance.aligned && !guidance.arrived)
                      _spots(
                        'Point your phone toward a visible Spot, then select it',
                        guidance.map.spots.where(
                          (s) =>
                              (s.points.first - guidance.position).distance >
                              0.01,
                        ),
                        null,
                        (spot) {
                          final delta = spot.points.first - guidance.position;
                          if (!guidance.alignManually(
                            math.atan2(delta.dx, delta.dy),
                          )) {
                            _message =
                                'Waiting for a fresh phone heading. Try again.';
                          }
                        },
                      ),
                    OutlinedButton(
                      onPressed: _end,
                      child: Text(guidance.arrived ? 'Done' : 'End guidance'),
                    ),
                  ],
                ],
                if (_message case final message?) Text(message),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

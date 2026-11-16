import 'dart:async';
import 'package:flutter/material.dart';
import '../indoor_map.dart';
import 'astra_navigation.dart';

class AstraAssists extends StatefulWidget {
  const AstraAssists({
    super.key,
    required this.settings,
    required this.map,
    this.guidance,
  });
  final AstraSettings settings;
  final IndoorMap map;
  final AstraGuidance? guidance;
  @override
  State<AstraAssists> createState() => _AstraAssistsState();
}

class _AstraAssistsState extends State<AstraAssists> {
  Timer? _timer;
  String? _error;
  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _set({bool? gps, bool? recovery, bool? learn}) async {
    try {
      await widget.settings.change(
        gpsAssist: gps,
        mapRecovery: recovery,
        learn: learn,
      );
      if (mounted) setState(() => _error = null);
    } catch (_) {
      if (mounted)
        setState(() => _error = 'Native assistance is available on Android.');
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.settings, g = widget.guidance;
    return SafeArea(
      child: SingleChildScrollView(
        child: AnimatedBuilder(
          animation: s,
          builder: (context, _) => Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const ListTile(
                title: Text('ASTRA assists'),
                subtitle: Text('Find your way. Stay on course.'),
              ),
              SwitchListTile.adaptive(
                title: const Text('GPS assist'),
                value: s.gps,
                subtitle: Text(
                  !s.gps
                      ? 'Off · position and direction correction disabled'
                      : astraGeographic(widget.map) == null
                      ? 'Map reference missing'
                      : g?.gpsStatus ??
                            'Position and direction alignment · starts with navigation',
                ),
                onChanged: (v) => _set(gps: v),
              ),
              SwitchListTile.adaptive(
                title: const Text('Map recovery'),
                value: s.recovery,
                subtitle: Text(
                  s.recovery
                      ? '${g?.recoveryStatus ?? 'Ready'} · Standard controller'
                      : 'Off · no map correction',
                ),
                onChanged: (v) => _set(recovery: v),
              ),
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                child: Text(
                  'Switches affect future corrections. Your destination and accepted position stay in place.',
                ),
              ),
              ExpansionTile(
                title: const Text('Learning and diagnostics'),
                children: [
                  const ListTile(
                    title: Text('RL model unavailable'),
                    subtitle: Text(
                      'Standard recovery is running. A trained policy must pass reference-walk evaluation before activation.',
                    ),
                  ),
                  SwitchListTile.adaptive(
                    title: const Text('Save future walks for learning'),
                    value: s.learning,
                    subtitle: const Text(
                      'Local recordings · applies to the next walk. Recording alone does not update an RL model.',
                    ),
                    onChanged: (v) => _set(learn: v),
                  ),
                  ListTile(
                    title: const Text('Last learning review'),
                    subtitle: Text(s.review),
                  ),
                  if (g != null)
                    ListTile(
                      title: const Text('Navigation estimate'),
                      subtitle: Text(
                        '${g.correctionCount} refinements · ${g.aligned ? 'Direction aligned' : 'Direction pending'}\nUncertainty is qualitative; no accuracy percentage is claimed.',
                      ),
                    ),
                  TextButton(
                    onPressed: () async {
                      await AstraSettings.channel.invokeMethod<void>(
                        'deleteLearningData',
                      );
                      await s.load();
                    },
                    child: const Text('Delete local learning recordings'),
                  ),
                ],
              ),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: Text(_error!),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

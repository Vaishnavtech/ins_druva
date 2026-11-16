import 'dart:ui' show ImageFilter;
import 'package:flutter/material.dart';
import 'indoor_guidance.dart';
import 'astra/astra_navigation.dart';

const indoorInk = Color(0xff0d1923);
const indoorMint = Color(0xffb8eccb);

class IndoorGlass extends StatelessWidget {
  const IndoorGlass({
    super.key,
    required this.child,
    this.radius = 18,
    this.glossy = false,
  });
  final Widget child;
  final double radius;
  final bool glossy;
  @override
  Widget build(BuildContext context) {
    final shape = BorderRadius.circular(radius);
    return ClipRRect(
      borderRadius: shape,
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 8, sigmaY: 8),
        child: DecoratedBox(
          decoration: BoxDecoration(
            borderRadius: shape,
            border: Border.all(
              color: glossy ? const Color(0x886f91a5) : const Color(0x7750636b),
            ),
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: glossy
                  ? const [
                      Color(0xf1445c6b),
                      Color(0xeb152c3d),
                      Color(0xf01b3246),
                    ]
                  : const [Color(0xed152932), Color(0xe8101c27)],
            ),
          ),
          child: child,
        ),
      ),
    );
  }
}

class TurnBanner extends StatelessWidget {
  const TurnBanner({super.key, required this.guidance});
  final IndoorGuidance guidance;
  @override
  Widget build(BuildContext context) {
    final g = guidance;
    final turn = g.turn;
    final status = g.needsAnchor || !g.aligned;
    final arrival = g.arrived;
    final icon = arrival
        ? Icons.flag_rounded
        : g.needsAnchor
        ? Icons.my_location
        : !g.aligned
        ? Icons.explore_outlined
        : switch (turn) {
            IndoorTurn.right => Icons.turn_right_rounded,
            IndoorTurn.left => Icons.turn_left_rounded,
            IndoorTurn.around => Icons.u_turn_right_rounded,
            _ => Icons.straight_rounded,
          };
    final isRight = turn == IndoorTurn.right && !status && !arrival;
    final duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 260);
    final title = arrival
        ? (g is AstraGuidance
              ? 'Destination nearby'
              : 'Are you at ${g.destination.name}?')
        : g.instruction;
    final tile = IndoorGlass(
      radius: 16,
      glossy: true,
      child: SizedBox.square(
        dimension: 68,
        child: Icon(icon, size: 46, color: const Color(0xffcaedff)),
      ),
    );
    final words = Expanded(
      child: IndoorGlass(
        glossy: true,
        radius: 16,
        child: Container(
          constraints: const BoxConstraints(minHeight: 68),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                title,
                style: const TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: 19,
                  height: 1.12,
                ),
              ),
              if (!arrival)
                Text(
                  g is AstraGuidance
                      ? g.statusDetail
                      : status
                      ? (g.needsAnchor
                            ? 'Choose a location you recognize'
                            : 'Point toward a visible landmark')
                      : 'Toward ${g.destination.name}',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Color(0xffbdcfd8),
                    fontSize: 13,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
    return Semantics(
      liveRegion: true,
      child: AnimatedSwitcher(
        duration: duration,
        reverseDuration: duration,
        switchInCurve: const Interval(.48, 1, curve: Curves.easeOut),
        switchOutCurve: const Interval(.52, 1, curve: Curves.easeIn),
        child: Row(
          key: ValueKey((isRight, icon)),
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (!isRight) tile,
            if (!isRight) const SizedBox(width: 8),
            words,
            if (isRight) const SizedBox(width: 8),
            if (isRight) tile,
          ],
        ),
      ),
    );
  }
}

String indoorDistance(double metres) => metres < 1000
    ? '${metres.round()} m'
    : '${(metres / 1000).toStringAsFixed(2)} km';
String indoorDuration(Duration duration) => duration.inMinutes < 1
    ? '<1 min'
    : '${(duration.inSeconds / 60).ceil()} min';
String elapsedTime(Duration duration) =>
    '${duration.inMinutes}:${(duration.inSeconds % 60).toString().padLeft(2, '0')}';

class TripStrip extends StatelessWidget {
  const TripStrip({
    super.key,
    required this.guidance,
    required this.onDetails,
    required this.onEnd,
  });
  final IndoorGuidance guidance;
  final VoidCallback onDetails, onEnd;
  @override
  Widget build(BuildContext context) {
    final g = guidance, pause = g.paused;
    final eta = MaterialLocalizations.of(context).formatTimeOfDay(
      TimeOfDay.fromDateTime(DateTime.now().add(g.etaDuration)),
      alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context),
    );
    return IndoorGlass(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(6, 3, 5, 3),
        child: Row(
          children: [
            Expanded(
              child: InkWell(
                onTap: onDetails,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 50),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 4,
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Text(
                          g.arrived
                              ? 'Destination nearby'
                              : g.needsAnchor
                              ? 'Position uncertain'
                              : !g.aligned
                              ? 'Align to start'
                              : pause
                              ? 'Paused'
                              : 'Arrive $eta',
                          style: const TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        Text(
                          '${indoorDistance(g.remainingMetres)} left${pause || g.needsAnchor || !g.aligned || g.arrived ? '' : ' · ${indoorDuration(g.etaDuration)}'}',
                          style: const TextStyle(
                            fontSize: 12,
                            color: Color(0xffb8cbd1),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            TextButton(
              style: TextButton.styleFrom(
                minimumSize: const Size(72, 48),
                foregroundColor: indoorMint,
              ),
              onPressed: onEnd,
              child: Text(g.arrived ? 'Finish' : 'End navigation'),
            ),
          ],
        ),
      ),
    );
  }
}

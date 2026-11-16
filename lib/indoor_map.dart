import 'dart:collection';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui';

/// Map Studio's local, metric, x-right/y-up frame. Screens flip y when drawing.
class IndoorFeature {
  const IndoorFeature._(
    this.id, this.name, this.type, this.points, this.widthMetres, this.arrival,
    this.hint,
  );
  final String id, name, type, hint;
  final List<Offset> points;
  final double widthMetres;
  final Offset arrival;
}

class _Triangle {
  _Triangle(this.indices, this.neighbours, List<Offset> vertices)
      : a = vertices[indices[0]],
        b = vertices[indices[1]],
        c = vertices[indices[2]];
  final List<int> indices, neighbours;
  final Offset a, b, c;
  late final centre = (a + b + c) / 3;
  late final bounds = Rect.fromPoints(a, b).expandToInclude(Rect.fromPoints(c, c));
  bool contains(Offset p, double tolerance) =>
      _cross(a,b,p) >= -tolerance && _cross(b,c,p) >= -tolerance && _cross(c,a,p) >= -tolerance;

  /// Interval of a segment inside this triangle, clipped against its three edges.
  (double,double)? clip(Offset from, Offset to, double tolerance) {
    var low = 0.0, high = 1.0;
    for (final (u,v) in [(a,b),(b,c),(c,a)]) {
      final start = _cross(u,v,from) + tolerance;
      final end = _cross(u,v,to) + tolerance;
      if (start < 0 && end < 0) return null;
      if (start < 0) low = math.max(low, start / (start-end));
      if (end < 0) high = math.min(high, start / (start-end));
      if (low > high) return null;
    }
    return (low, high);
  }
}

double _cross(Offset a, Offset b, Offset c) =>
    (b.dx-a.dx)*(c.dy-a.dy) - (b.dy-a.dy)*(c.dx-a.dx);

Never _invalid(String what) => throw FormatException('Invalid floor map: $what.');
Map<String,dynamic> _object(dynamic x, String what) => x is Map<String,dynamic> ? x : _invalid(what);
List<dynamic> _list(dynamic x, String what) => x is List ? x : _invalid(what);
String _name(dynamic x, String what) => x is String && x.trim().isNotEmpty ? x : _invalid(what);
double _number(dynamic x, String what) => x is num && x.toDouble().isFinite ? x.toDouble() : _invalid(what);
Offset _point(dynamic x) {
  final p = _object(x, 'expected a map coordinate');
  return Offset(_number(p['x'], 'non-finite x coordinate'), _number(p['y'], 'non-finite y coordinate'));
}

class _Candidate {
  _Candidate(this.id, this.priority, this.order);
  final int id, order;
  final double priority;
}

/// Offline v1 floor. Routing uses the author's compiled triangles and shared
/// doorway edges, including separate vertex IDs for islands that touch at a tip.
class IndoorMap {
  IndoorMap._(this.id, this.name, this.levelId, this.levelName, this.features,
      this._vertices, this._triangles, this.magneticUpDegrees, double scale, {this.geographic})
      : _pointTolerance = 1e-8*scale, _areaTolerance = 1e-8*scale*scale;

  final String id, name, levelId, levelName;
  final double? magneticUpDegrees;
  final Map<String,dynamic>? geographic;
  List<double> get astraMesh => [
    for (final t in _triangles) ...[
      t.a.dx,t.a.dy,t.b.dx,t.b.dy,t.c.dx,t.c.dy,
      ...t.neighbours.map((n) => n.toDouble()),
    ],
  ];
  final List<IndoorFeature> features;
  late final spots = List<IndoorFeature>.unmodifiable(features.where((f) => f.type == 'spot'));
  final List<Offset> _vertices;
  final List<_Triangle> _triangles;
  final double _pointTolerance, _areaTolerance;
  late final Rect bounds = _bounds();

  Rect _bounds() {
    Rect box = _triangles.first.bounds;
    for (final t in _triangles) { box = box.expandToInclude(t.bounds); }
    for (final f in features) {
      for (final p in f.points) { box = box.expandToInclude(Rect.fromPoints(p,p)); }
    }
    return box;
  }

  factory IndoorMap.parse(String json) {
    final obj = _object(jsonDecode(json), 'expected a Map Studio export');
    if (obj['format'] != 'druvamap') _invalid('choose an exported .druvamap.json file');
    if (obj['version'] != 1) _invalid('unsupported map version');
    final frame = _object(obj['coordinateSystem'], 'missing coordinate system');
    if (frame['units'] != 'metres' || frame['x'] != 'right' || frame['y'] != 'up') {
      _invalid('unsupported map coordinates');
    }
    final cal = _object(obj['calibration'], 'missing calibration');
    final scale = _number(cal['metresPerDrawingUnit'], 'missing drawing scale');
    if (scale <= 0 || !(scale*scale).isFinite) _invalid('invalid drawing scale');
    final up = cal['mapUpMagneticBearingDegrees'] == null ? null
        : _number(cal['mapUpMagneticBearingDegrees'], 'invalid magnetic north');
    if (up != null && (up < 0 || up >= 360)) _invalid('invalid magnetic north');
    final levels = _list(obj['levels'], 'missing floor');
    if (levels.length != 1) _invalid('this version supports a single floor');
    final level = _object(levels.single, 'missing floor details');
    final ids = <String>{};
    final features = <IndoorFeature>[];
    const types = {'spot','door','area','path','outline','obstacle'};
    for (final entry in _list(level['features'], 'missing floor features')) {
      final raw = _object(entry, 'invalid floor feature');
      final id = _name(raw['id'], 'feature ID is missing');
      if (!ids.add(id)) _invalid('duplicate feature ID $id');
      final name = _name(raw['name'], 'feature name is missing');
      final type = _name(raw['type'], 'feature type is missing');
      if (!types.contains(type)) _invalid('unknown feature type $type');
      final points = _list(raw['points'], 'missing points for $name').map(_point).toList(growable:false);
      final lane = type == 'door' || type == 'path';
      final minimum = type == 'spot' ? 1 : (lane ? 2 : 3);
      if (points.length < minimum || (type == 'spot' && points.length != 1)) _invalid('invalid points for $name');
      final width = lane ? _number(raw['widthMetres'], 'missing width for $name') : 0.0;
      if (lane && width <= 0) _invalid('invalid width for $name');
      final arrival = raw['arrival'] == null ? points.first : _point(raw['arrival']);
      final hint = raw['hint'] ?? '';
      if (hint is! String) _invalid('invalid hint for $name');
      features.add(IndoorFeature._(id, name, type, List.unmodifiable(points), width, arrival, hint));
    }
    final mesh = _object(level['mesh'], 'missing routing mesh');
    if (mesh['winding'] != 'counterclockwise') _invalid('unsupported mesh orientation');
    final vertices = _list(mesh['vertices'], 'missing routing vertices').map(_point).toList(growable:false);
    final items = _list(mesh['triangles'], 'missing routing triangles');
    if (items.isEmpty) _invalid('empty walkable floor');
    List<int> indices(dynamic value, int min, int max) {
      final data = _list(value, 'invalid triangle');
      if (data.length != 3 || data.any((i) => i is! int || i < min || i >= max)) {
        _invalid('invalid triangle index');
      }
      return data.cast<int>();
    }
    final triangles = <_Triangle>[];
    for (final item in items) {
      final data = _object(item, 'invalid routing triangle');
      final t = _Triangle(indices(data['vertices'],0,vertices.length),
          indices(data['neighbours'],-1,items.length), vertices);
      final area = _cross(t.a,t.b,t.c);
      if (!area.isFinite || area <= 0 || !t.centre.isFinite) _invalid('invalid routing triangle geometry');
      triangles.add(t);
    }
    _validateEdges(triangles);
    final result = IndoorMap._(_name(obj['id'],'missing map ID'), _name(obj['name'],'missing map name'),
        _name(level['id'],'missing floor ID'), _name(level['name'],'missing floor name'),
        List.unmodifiable(features), vertices,triangles,up,scale,
        geographic: cal['geographic'] is Map<String,dynamic> ? Map.unmodifiable(cal['geographic']) : null);
    for (final spot in result.spots) {
      if (!result.contains(spot.arrival)) _invalid('${spot.name} has no walkable arrival point');
    }
    return result;
  }

  static void _validateEdges(List<_Triangle> triangles) {
    final edges = <(int,int),(int,int)>{};
    final linked = <(int,int)>{};
    for (var i=0; i<triangles.length; i++) {
      final t=triangles[i];
      for (var side=0; side<3; side++) {
        final a=t.indices[side], b=t.indices[(side+1)%3];
        final key = a<b ? (a,b) : (b,a);
        final other = edges[key];
        if (other == null) {
          edges[key]=(i,side);
          continue;
        }
        final (j,s)=other;
        if (!linked.add(key) || triangles[j].indices[s]!=b ||
            t.neighbours[side]!=j || triangles[j].neighbours[s]!=i) {
          _invalid('routing triangles have inconsistent connections');
        }
      }
    }
    for (final e in edges.entries) {
      final (i,side) = e.value;
      if (!linked.contains(e.key) && triangles[i].neighbours[side]!=-1) {
        _invalid('a route crosses an unconnected edge');
      }
    }
  }

  Iterable<int> _containing(Offset point) sync* {
    if (!point.isFinite) return;
    for (var i=0; i<_triangles.length; i++) {
      final t = _triangles[i], b = t.bounds;
      if (point.dx < b.left-_pointTolerance || point.dx>b.right+_pointTolerance ||
          point.dy<b.top-_pointTolerance || point.dy>b.bottom+_pointTolerance) continue;
      if (t.contains(point, _areaTolerance)) yield i;
    }
  }

  bool contains(Offset p) => _containing(p).isNotEmpty;

  /// Walk straight through connected triangles only. Testing the endpoints
  /// alone would let a short step cross the wall between parallel corridors.
  bool canWalkStraight(Offset from, Offset to) {
    if (!from.isFinite || !to.isFinite) return false;
    final queue = _containing(from).toList();
    final ends = _containing(to).toSet();
    if (queue.isEmpty || ends.isEmpty) return false;
    final visited = queue.toSet();
    final intervals = <int,(double,double)?>{};
    (double,double)? clip(int i) => intervals.putIfAbsent(i, () => _triangles[i].clip(from,to,_areaTolerance));
    for (var i=0; i<queue.length; i++) {
      final id=queue[i];
      if (ends.contains(id)) return true;
      final span=clip(id);
      if (span==null) continue;
      for (final next in _triangles[id].neighbours) {
        if (next<0 || visited.contains(next)) continue;
        final n=clip(next);
        if (n!=null && span.$1 <= n.$2+1e-12 && n.$1 <= span.$2+1e-12) {
          visited.add(next);
          queue.add(next);
        }
      }
    }
    return false;
  }

  static double pathLength(List<Offset> points) {
    var result=0.0;
    for (var i=1;i<points.length;i++) { result += (points[i]-points[i-1]).distance; }
    return result;
  }

  List<int>? _corridor(Offset from, Offset to) {
    final starts=_containing(from).toList(), ends=_containing(to).toSet();
    if (starts.isEmpty || ends.isEmpty) return null;
    for (final id in starts) { if (ends.contains(id)) return [id]; }
    final queue=SplayTreeSet<_Candidate>((a,b) {
      final c=a.priority.compareTo(b.priority);
      return c==0?a.order.compareTo(b.order):c;
    });
    final queued=<_Candidate?>[for(var i=0;i<_triangles.length;i++)null];
    final costs=List.filled(_triangles.length,double.infinity);
    final previous=List.filled(_triangles.length,-1);
    var serial=0;
    void insert(int id,double cost) {
      final old=queued[id];
      if(old!=null) queue.remove(old);
      final priority=cost+(_triangles[id].centre-to).distance;
      final item=_Candidate(id, priority, old?.order ?? serial++);
      queue.add(item);
      costs[id]=cost;
      queued[id]=item;
    }
    for (final id in starts) { insert(id, (from-_triangles[id].centre).distance); }
    while(queue.isNotEmpty) {
      final item=queue.first;
      queue.remove(item);
      var id=item.id;
      if (ends.contains(id)) {
        final path=[id];
        while(previous[id]>=0) { id=previous[id]; path.add(id); }
        return path.reversed.toList();
      }
      queued[id]=null;
      final t=_triangles[id];
      // The exporter reverses triangle winding and side order when flipping y.
      // Use its original neighbour order so equally short routes agree.
      for(final next in t.neighbours.reversed) {
        if (next<0) continue;
        final cost=costs[id]+(t.centre-_triangles[next].centre).distance;
        if(cost>=costs[next]) continue;
        previous[next]=id;
        insert(next,cost);
      }
    }
    return null;
  }

  List<Offset>? route(Offset from, Offset to) {
    final corridor=_corridor(from,to);
    if (corridor==null) return null;
    final gates=<(Offset,Offset)>[(from,from)];
    for (var i=1;i<corridor.length;i++) {
      final t=_triangles[corridor[i-1]], side=t.neighbours.indexOf(corridor[i]);
      gates.add((_vertices[t.indices[side]], _vertices[t.indices[(side+1)%3]]));
    }
    gates.add((to,to));
    return _funnel(gates);
  }

  List<Offset> _funnel(List<(Offset,Offset)> gates) {
    bool same(Offset a,Offset b)=>(a-b).distance<=_pointTolerance;
    var apex=gates.first.$1, left=apex, right=apex;
    var leftIndex=0, rightIndex=0;
    final result=[apex];
    for(var i=1;i<gates.length;i++) {
      final (nextLeft,nextRight)=gates[i];
      // The editor implements its funnel in drawing y-down coordinates.
      // Mirroring to metric y-up reverses every orientation comparison.
      if (_cross(apex,right,nextRight)<=_areaTolerance) {
        if (same(apex,right)||_cross(apex,left,nextRight)>0) {
          right=nextRight; rightIndex=i;
        } else {
          apex=left;
          if(!same(result.last,apex)) result.add(apex);
          i=leftIndex; left=right=apex; rightIndex=leftIndex;
          continue;
        }
      }
      if(_cross(apex,left,nextLeft)>=-_areaTolerance) {
        if(same(apex,left)||_cross(apex,right,nextLeft)<0) {
          left=nextLeft; leftIndex=i;
        }else{
          apex=right;
          if(!same(result.last,apex)) result.add(apex);
          i=rightIndex; left=right=apex; leftIndex=rightIndex;
        }
      }
    }
    if(!same(result.last,gates.last.$1)) result.add(gates.last.$1);
    return result;
  }
}

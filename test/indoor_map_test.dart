import 'dart:convert';
import 'dart:io';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:ins_druva/indoor_map.dart';

const samplePath = 'assets/indoor/courtyard.druvamap.json';

// Each square has its own vertices, as in the editor's export of separate islands.
Map<String,dynamic> twoSquares({Offset second = const Offset(12,0)}) {
  final squares = [Offset.zero, second];
  return <String,dynamic>{
    'id':'test-floor','name':'Two rooms','format':'druvamap','version':1,
    'coordinateSystem':{'units':'metres','x':'right','y':'up'},
    'calibration':{'metresPerDrawingUnit':0.1,'mapUpMagneticBearingDegrees':30},
    'levels':[
      {
        'id':'ground','name':'Ground',
        'features':[
          {'id':'office','name':'Office','type':'spot','points':[{'x':-2,'y':-1}],
            'arrival':{'x':1,'y':1},'hint':'Stand at the counter.'}
        ],
        'mesh':{
          'winding':'counterclockwise',
          'vertices':[
            for(final p in squares)
              for(final q in const [Offset.zero,Offset(10,0),Offset(10,10),Offset(0,10)])
                {'x':p.dx+q.dx,'y':p.dy+q.dy}
          ],
          'triangles':[
            for(var n=0;n<2;n++) ...[
              {'vertices':[n*4,n*4+1,n*4+2],'neighbours':[-1,-1,n*2+1]},
              {'vertices':[n*4,n*4+2,n*4+3],'neighbours':[n*2,-1,-1]}
            ]
          ]
        }
      }
    ]
  };
}

void main() {
  test('real v1 export matches the Studio route distance to each Spot', () {
    final map=IndoorMap.parse(File(samplePath).readAsStringSync());
    final start=map.spots.firstWhere((s)=>s.id=='entrance');
    expect(map.name,'Courtyard Pavilion');
    expect(map.magneticUpDegrees,0);
    expect(map.levelName,'Ground floor');
    // Computed by the editor's TypeScript route and distanceMetres on this exact export.
    const expected = {'entrance':0.0,'reception':7.089605066574584,'gallery':9.987791914526014,
      'reading':27.80665379746381,'studio':31.057639950583496,'cafe':9.34767926372353,
      'lecture':29.7661128793068};
    expect(map.spots.length,expected.length);
    for(final spot in map.spots){
      final points=map.route(start.arrival,spot.arrival)!;
      expect(points.first,start.arrival);
      expect(points.last,spot.arrival);
      expect(IndoorMap.pathLength(points), closeTo(expected[spot.id]!,1e-6),reason:spot.name);
      for(var i=1;i<points.length;i++){
        expect(map.canWalkStraight(points[i-1],points[i]),isTrue,
            reason:'${spot.name}: ${points[i-1]} → ${points[i]}');
      }
    }
  });

  test('arbitrary walkable positions take the direct diagonal through open space', () {
    final map=IndoorMap.parse(jsonEncode(twoSquares()));
    expect(map.spots.single.points.single,const Offset(-2,-1));
    expect(map.spots.single.arrival,const Offset(1,1));
    expect(map.spots.single.hint,'Stand at the counter.');
    expect(map.magneticUpDegrees,30.0);
    const a=Offset(1,9), b=Offset(9,1);
    expect(map.route(a,b),[a,b]);
    expect(map.canWalkStraight(a,b),isTrue);
    expect(map.contains(const Offset(11,0)),isFalse);
    expect(map.route(a, const Offset(13,1)),isNull);
    expect(map.canWalkStraight(a,const Offset(13,1)),isFalse);
  });

  test('walls and point contact cannot transfer a walker to the adjacent room', () {
    final map=IndoorMap.parse(jsonEncode(twoSquares(second:const Offset(10,10))));
    expect(map.canWalkStraight(const Offset(9,9),const Offset(11,11)),isFalse);
    expect(map.route(const Offset(9,9),const Offset(11,11)),isNull);
    final floor=IndoorMap.parse(File(samplePath).readAsStringSync());
    // Both are on the floor. The straight line crosses a wall away from its doorway.
    const hall=Offset(20.6,-13.9), room=Offset(20.6,-12.4);
    expect(floor.contains(hall),isTrue);
    expect(floor.contains(room),isTrue);
    expect(floor.canWalkStraight(hall,room),isFalse);
    expect(floor.route(hall,room)!.length,greaterThan(2));
  });

  test('rejects invalid format, metric frame, mesh geometry, links and arrivals', () {
    final changes = <void Function(Map<String,dynamic>)>[
      (d)=>d['version']=2,
      (d)=>d['coordinateSystem']['y']='down',
      (d)=>d['levels'][0]['mesh']['triangles'][0]['vertices'][2]=999,
      (d)=>d['levels'][0]['mesh']['triangles'][0]['vertices']=[0,2,1],
      (d)=>d['levels'][0]['mesh']['triangles'][0]['neighbours'][2]=-1,
      (d)=>d['levels'][0]['mesh']['triangles'][0]['neighbours'][0]=3,
      (d)=>d['levels'][0]['features'][0]['arrival']={'x':-2,'y':-1},
    ];
    for(final change in changes){
      final d=twoSquares();change(d);
      expect(()=>IndoorMap.parse(jsonEncode(d)),throwsFormatException);
    }
  });
}

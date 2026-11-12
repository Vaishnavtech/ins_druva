import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'indoor_map.dart';

IndoorMap _decodeMap(Uint8List bytes) => IndoorMap.parse(utf8.decode(bytes));

Future<IndoorMap> _readMap(Uint8List bytes) async {
  return bytes.length < 64 * 1024 ? _decodeMap(bytes) : compute(_decodeMap, bytes);
}

class IndoorFiles {
  static const channel = MethodChannel('druva/indoorFiles');
  static const sampleAsset = 'assets/indoor/courtyard.druvamap.json';

  static Future<IndoorMap?> last() async {
    try {
      final bytes = await channel.invokeMethod<Uint8List>('last');
      return bytes == null ? null : _readMap(bytes);
    } on MissingPluginException {
      return null;
    }
  }

  static Future<IndoorMap?> open({bool sample = false}) async {
    final Uint8List? bytes;
    if (sample) {
      final data = await rootBundle.load(sampleAsset);
      bytes = data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
    } else {
      bytes = await channel.invokeMethod<Uint8List>('pick');
    }
    if (bytes == null) return null;
    final map = await _readMap(bytes);
    try {
      await channel.invokeMethod<void>('save', bytes);
    } on MissingPluginException {
      if (!sample) rethrow;
    }
    return map;
  }
}

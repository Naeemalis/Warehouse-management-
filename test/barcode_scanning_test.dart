import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:naeemsoft_wms/data/wms_database.dart';

void main() {
  late Directory tempDirectory;
  final wms = WmsDatabase.instance;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    tempDirectory = await Directory.systemTemp.createTemp('naeemsoft-wms-barcode-');
    wms.setDatabasePathForTesting(p.join(tempDirectory.path, 'barcode-test.db'));
    await wms.database;
  });

  tearDown(() async {
    await wms.close();
    await tempDirectory.delete(recursive: true);
  });

  final units = [
    {'unit_name':'piece','factor_to_base':1.0,'sale_price_minor':100,'is_purchase_unit':false},
    {'unit_name':'carton','factor_to_base':12.0,'sale_price_minor':1200,'is_purchase_unit':true},
  ];

  test('creates a valid unique EAN-13 internal barcode when none is supplied', () async {
    final id = await wms.saveProduct(
      name:'Barcode product', baseUnit:'piece', trackingMode:'count', units:units);
    final barcode = await wms.primaryProductBarcode(id);
    expect(barcode, isNotNull);
    expect(barcode, hasLength(13));
    expect(barcode, matches(RegExp(r'^\d{13}));
    final body = barcode!.substring(0,12);
    var sum = 0;
    for (var i=0;i<body.length;i++) {
      sum += int.parse(body[i]) * (i.isEven ? 1 : 3);
    }
    expect(int.parse(barcode[12]), (10-(sum%10))%10);
    final found = await wms.findProductByBarcode(barcode);
    expect(found?['id'], id);
  });

  test('preserves supplied barcode and resolves a unit-specific barcode', () async {
    final id = await wms.saveProduct(
      name:'Water', baseUnit:'piece', trackingMode:'count', units:units,
      barcode:'6291234567890');
    final unitRows = await wms.listUnits(id);
    final cartonId = unitRows.firstWhere((u)=>u['unit_name']=='carton')['id'] as int;
    await wms.addProductBarcode(productId:id, barcode:'6291234567891', unitId:cartonId);
    final primary = await wms.findProductByBarcode('6291234567890');
    final carton = await wms.findProductByBarcode('6291234567891');
    expect(primary?['id'], id);
    expect(primary?['barcode_unit_id'], isNull);
    expect(carton?['id'], id);
    expect(carton?['barcode_unit_id'], cartonId);
    expect(await wms.findProductByBarcode('0000000000000'), isNull);
  });

  test('rejects duplicate barcode values', () async {
    await wms.saveProduct(
      name:'First', baseUnit:'piece', trackingMode:'count', units:units,
      barcode:'DUPLICATE');
    await expectLater(
      wms.saveProduct(
        name:'Second', baseUnit:'piece', trackingMode:'count', units:units,
        barcode:'DUPLICATE'),
      throwsA(anything),
    );
  });
}
)));
    final body = barcode!.substring(0,12);
    var sum = 0;
    for (var i=0;i<body.length;i++) {
      sum += int.parse(body[i]) * (i.isEven ? 1 : 3);
    }
    expect(int.parse(barcode[12]), (10-(sum%10))%10);
    final found = await wms.findProductByBarcode(barcode);
    expect(found?['id'], id);
  });

  test('preserves supplied barcode and resolves a unit-specific barcode', () async {
    final id = await wms.saveProduct(
      name:'Water', baseUnit:'piece', trackingMode:'count', units:units,
      barcode:'6291234567890');
    final unitRows = await wms.listUnits(id);
    final cartonId = unitRows.firstWhere((u)=>u['unit_name']=='carton')['id'] as int;
    await wms.addProductBarcode(productId:id, barcode:'6291234567891', unitId:cartonId);
    final primary = await wms.findProductByBarcode('6291234567890');
    final carton = await wms.findProductByBarcode('6291234567891');
    expect(primary?['id'], id);
    expect(primary?['barcode_unit_id'], isNull);
    expect(carton?['id'], id);
    expect(carton?['barcode_unit_id'], cartonId);
    expect(await wms.findProductByBarcode('0000000000000'), isNull);
  });

  test('rejects duplicate barcode values', () async {
    await wms.saveProduct(
      name:'First', baseUnit:'piece', trackingMode:'count', units:units,
      barcode:'DUPLICATE');
    await expectLater(
      wms.saveProduct(
        name:'Second', baseUnit:'piece', trackingMode:'count', units:units,
        barcode:'DUPLICATE'),
      throwsA(anything),
    );
  });
}

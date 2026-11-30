import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart' show databaseFactory;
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
    tempDirectory = await Directory.systemTemp.createTemp('naeemsoft-wms-volume-');
    wms.setDatabasePathForTesting(p.join(tempDirectory.path, 'isolated-test.db'));
    await wms.database;
  });

  tearDown(() async {
    await wms.close();
    await tempDirectory.delete(recursive: true);
  });

  Future<void> postDocument(int documentId) async {
    await wms.submitDocument(documentId: documentId, userId: 1);
    await wms.approveDocument(documentId: documentId, approverId: 1);
  }

  test('100 products, 3 suppliers, 1000 sales, returns, 5 further sales and full supplier settlement',
      () async {
    final supplierIds = <int>[];
    for (var i = 0; i < 3; i++) {
      supplierIds.add(await wms.saveParty(
        supplier: true,
        name: 'Test Supplier ${i + 1}',
        phone: '77000000$i',
        address: 'Test address ${i + 1}',
      ));
    }
    final customerId = await wms.saveParty(
      supplier: false,
      name: 'Test Customer',
      phone: '77999999',
      address: 'Test customer address',
    );

    final productIds = <int>[];
    for (var i = 0; i < 100; i++) {
      productIds.add(await wms.saveProduct(
        name: 'Test Product ${(i + 1).toString().padLeft(3, '0')}',
        code: 'TST-${(i + 1).toString().padLeft(3, '0')}',
        category: 'Regression',
        baseUnit: 'piece',
        trackingMode: 'count',
        units: [
          {
            'unit_name': 'piece',
            'factor_to_base': 1.0,
            'sale_price_minor': 1000,
            'is_purchase_unit': false,
          },
          {
            'unit_name': 'carton',
            'factor_to_base': 10.0,
            'sale_price_minor': 10000,
            'is_purchase_unit': true,
          },
        ],
      ));
    }
    expect(productIds, hasLength(100));

    // Three repeated receipts for every product. Each receipt adds 100 base pieces.
    final receiptIdsByProduct = <int, List<int>>{};
    final receiptLineIdsByProduct = <int, int>{};
    for (var productIndex = 0; productIndex < productIds.length; productIndex++) {
      final supplierIndex = productIndex % 3;
      for (var receiptRound = 0; receiptRound < 3; receiptRound++) {
        final receiptId = await wms.createDocument(
          kind: 'receipt',
          partyType: 'supplier',
          partyId: supplierIds[supplierIndex],
          partyName: 'Test Supplier ${supplierIndex + 1}',
          createdBy: 1,
          lines: [
            {
              'product_id': productIds[productIndex],
              'unit_name': 'carton',
              'quantity': 10,
              'unit_price_minor': 1000,
            },
          ],
        );
        await postDocument(receiptId);
        receiptIdsByProduct.putIfAbsent(productIds[productIndex], () => []).add(receiptId);
        if (receiptRound == 0) {
          final lines = await (await wms.database).query(
            'document_lines',
            where: 'document_id=?',
            whereArgs: [receiptId],
          );
          receiptLineIdsByProduct[productIds[productIndex]] = lines.single['id'] as int;
        }
      }
    }

    // A draft must not post stock, even when its quantity is large.
    final stockBeforeDraft = await wms.getAvailableStock(productIds.first);
    final draftId = await wms.createDocument(
      kind: 'issue',
      partyType: 'customer',
      partyId: customerId,
      partyName: 'Test Customer',
      createdBy: 1,
      lines: [
        {
          'product_id': productIds.first,
          'unit_name': 'piece',
          'quantity': 50,
        },
      ],
    );
    expect(await wms.getAvailableStock(productIds.first), stockBeforeDraft);
    expect((await wms.database).query('documents',
        where: 'id=? AND status=?', whereArgs: [draftId, 'draft']), completes(isNotEmpty));

    // First 1,000 approved sales: ten sales per product.
    final initialSaleIds = <int>[];
    for (var saleIndex = 0; saleIndex < 1000; saleIndex++) {
      final productId = productIds[saleIndex % 100];
      final saleId = await wms.createDocument(
        kind: 'issue',
        documentType: 'sale',
        partyType: 'customer',
        partyId: customerId,
        partyName: 'Test Customer',
        createdBy: 1,
        lines: [
          {
            'product_id': productId,
            'unit_name': 'piece',
            'quantity': 1,
          },
        ],
      );
      await postDocument(saleId);
      if (saleIndex < 5) initialSaleIds.add(saleId);
      if (saleIndex == 0) {
        await expectLater(
          wms.approveDocument(documentId: saleId, approverId: 1),
          throwsStateError,
          reason: 'An already approved invoice must not post stock twice',
        );
      }
    }
    expect(initialSaleIds, hasLength(5));

    // Three supplier returns, each linked to its original approved receipt.
    for (var supplierIndex = 0; supplierIndex < 3; supplierIndex++) {
      final productId = productIds[supplierIndex];
      final returnId = await wms.createReturnDocument(
        originalDocumentId: receiptIdsByProduct[productId]!.first,
        kind: 'return_out',
        createdBy: 1,
        lines: [
          {
            'source_line_id': receiptLineIdsByProduct[productId]!,
            'quantity': 1,
            'reason': 'Regression supplier return',
          },
        ],
      );
      await postDocument(returnId);
    }

    // Five customer returns, each linked to one of the first five approved sales.
    for (final saleId in initialSaleIds) {
      final saleLines = await (await wms.database).query(
        'document_lines',
        where: 'document_id=?',
        whereArgs: [saleId],
      );
      final returnId = await wms.createReturnDocument(
        originalDocumentId: saleId,
        kind: 'return_in',
        createdBy: 1,
        lines: [
          {
            'source_line_id': saleLines.single['id'] as int,
            'quantity': 1,
            'reason': 'Regression customer return',
          },
        ],
      );
      await postDocument(returnId);
    }

    // A second return against an already fully returned sale line must be rejected.
    final firstSaleLines = await (await wms.database).query(
      'document_lines',
      where: 'document_id=?',
      whereArgs: [initialSaleIds.first],
    );
    await expectLater(
      wms.createReturnDocument(
        originalDocumentId: initialSaleIds.first,
        kind: 'return_in',
        createdBy: 1,
        lines: [
          {
            'source_line_id': firstSaleLines.single['id'] as int,
            'quantity': 1,
            'reason': 'Must be rejected as an excess return',
          },
        ],
      ),
      throwsStateError,
    );

    // Five further approved sales after the returns.
    for (var i = 0; i < 5; i++) {
      final saleId = await wms.createDocument(
        kind: 'issue',
        documentType: 'sale',
        partyType: 'customer',
        partyId: customerId,
        partyName: 'Test Customer',
        createdBy: 1,
        lines: [
          {
            'product_id': productIds[i],
            'unit_name': 'piece',
            'quantity': 1,
          },
        ],
      );
      await postDocument(saleId);
    }

    // Settle each supplier exactly: approved receipts less approved returns.
    final productCountBySupplier = [34, 33, 33];
    for (var supplierIndex = 0; supplierIndex < 3; supplierIndex++) {
      final netDue = productCountBySupplier[supplierIndex] * 30000 - 1000;
      await wms.addSupplierPayment(
        supplierId: supplierIds[supplierIndex],
        amountMinor: netDue,
        paymentDate: '2026-11-30',
        referenceNo: 'REG-SETTLEMENT-${supplierIndex + 1}',
        userId: 1,
      );
      final statement = await wms.supplierStatement(supplierIds[supplierIndex]);
      expect(statement['balance_minor'], 0);
      expect(statement['total_paid_minor'], netDue);
      expect(statement['total_returned_minor'], 1000);
    }

    // The customer balance is 1,005 sales less five returned units.
    final customerStatement = await wms.customerStatement(customerId);
    expect(customerStatement['balance_minor'], 1000000);

    // Verify the exact stock result for every product and ensure no negative balance.
    final salesPerProduct = List<int>.filled(100, 10);
    for (var i = 0; i < 5; i++) {
      salesPerProduct[i] += 1;
    }
    final returnedByCustomer = List<int>.filled(100, 0);
    for (var i = 0; i < 5; i++) {
      returnedByCustomer[i] = 1;
    }
    final returnedToSupplier = List<int>.filled(100, 0);
    for (var i = 0; i < 3; i++) {
      returnedToSupplier[i] = 10;
    }

    for (var i = 0; i < 100; i++) {
      final expected = 300 - salesPerProduct[i] + returnedByCustomer[i] - returnedToSupplier[i];
      final actual = await wms.getAvailableStock(productIds[i]);
      expect(actual, expected.toDouble(), reason: 'Stock mismatch for product index $i');
      expect(actual, greaterThanOrEqualTo(0));
    }

    final db = await wms.database;
    final counts = await db.rawQuery("""
      SELECT
        SUM(CASE WHEN kind='receipt' AND status='approved' THEN 1 ELSE 0 END) AS receipts,
        SUM(CASE WHEN kind='issue' AND document_type='sale' AND status='approved' THEN 1 ELSE 0 END) AS sales,
        SUM(CASE WHEN kind='return_out' AND status='approved' THEN 1 ELSE 0 END) AS supplier_returns,
        SUM(CASE WHEN kind='return_in' AND status='approved' THEN 1 ELSE 0 END) AS customer_returns
      FROM documents
    """);
    expect(counts.single['receipts'], 300);
    expect(counts.single['sales'], 1005);
    expect(counts.single['supplier_returns'], 3);
    expect(counts.single['customer_returns'], 5);
  });
}

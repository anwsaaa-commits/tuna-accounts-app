import 'package:flutter_test/flutter_test.dart';
import 'package:tuna_sales_ledger/main.dart';

void main() {
  group('invoice financial validation guard', () {
    test('cash invoice must be fully paid', () {
      expect(saleFinancialValuesAllowed(10000, 10000, 'نقدي', false), isTrue);
      expect(saleFinancialValuesAllowed(10000, 9999, 'نقدي', true), isFalse);
    });
    test('credit invoice needs customer and paid cannot exceed total', () {
      expect(saleFinancialValuesAllowed(10000, 3000, 'آجل', true), isTrue);
      expect(saleFinancialValuesAllowed(10000, 3000, 'آجل', false), isFalse);
      expect(saleFinancialValuesAllowed(10000, 10001, 'آجل', true), isFalse);
    });
    test('rejects zero, negative, non-finite, and unknown type values', () {
      expect(saleFinancialValuesAllowed(0, 0, 'نقدي', false), isFalse);
      expect(saleFinancialValuesAllowed(10000, -1, 'آجل', true), isFalse);
      expect(saleFinancialValuesAllowed(double.nan, 0, 'آجل', true), isFalse);
      expect(saleFinancialValuesAllowed(10000, double.infinity, 'آجل', true), isFalse);
      expect(saleFinancialValuesAllowed(10000, 0, 'شيء آخر', true), isFalse);
    });
  });


  group('invoice deletion protection with pooled customer receipts', () {
    test('allows deletion when no receipts would be orphaned', () {
      expect(invoiceDeletionAllowed(12000, 7000, 5000), isTrue);
      expect(invoiceDeletionAllowed(12000, 7000, 4000), isTrue);
    });
    test('blocks deletion when pooled receipts exceed remaining invoices debt', () {
      expect(invoiceDeletionAllowed(12000, 7000, 5001), isFalse);
    });
    test('allows deleting fully paid invoice with pooled receipts', () {
      expect(invoiceDeletionAllowed(8000, 0, 8000), isTrue);
    });
    test('pooled receipts are covered by the remaining debt after deleting an invoice', () {
      expect(invoiceDeletionAllowed(2000,1000,1000),isTrue);
      expect(invoiceDeletionAllowed(2000,1000,1000.00001),isFalse);
      expect(invoiceDeletionAllowed(2000,0,2000),isTrue);
      expect(invoiceDeletionAllowed(2000,2000,0),isTrue);
    });
    test('rejects invalid or inconsistent deletion balances', () {
      expect(invoiceDeletionAllowed(-1, 0, 0), isFalse);
      expect(invoiceDeletionAllowed(100, 101, 10), isFalse);
      expect(invoiceDeletionAllowed(100, 10, -1), isFalse);
      expect(invoiceDeletionAllowed(double.nan, 10, 5), isFalse);
    });
  });

  group('customer collection ledger integrity', () {
    test('valid invoice balances and receipts remain reconciled', () {
      expect(customerCollectionLedgerIntegrityAllowed([10000, 5000], [3000, 0], [2000, 1000]), isTrue);
    });
    test('allows customers with unpaid invoices and no receipts yet', () {
      expect(customerCollectionLedgerIntegrityAllowed([7000], [0], []), isTrue);
    });
    test('rejects receipts exceeding outstanding invoice debt', () {
      expect(customerCollectionLedgerIntegrityAllowed([10000], [3000], [7001]), isFalse);
    });
    test('rejects invalid invoice totals or paid amounts', () {
      expect(customerCollectionLedgerIntegrityAllowed([0], [0], []), isFalse);
      expect(customerCollectionLedgerIntegrityAllowed([10000], [-1], []), isFalse);
      expect(customerCollectionLedgerIntegrityAllowed([10000], [10001], []), isFalse);
      expect(customerCollectionLedgerIntegrityAllowed([double.nan], [0], []), isFalse);
      expect(customerCollectionLedgerIntegrityAllowed([10000], [double.infinity], []), isFalse);
      expect(customerCollectionLedgerIntegrityAllowed([10000], [], []), isFalse);
    });
    test('rejects nonpositive or nonfinite collection rows', () {
      expect(customerCollectionLedgerIntegrityAllowed([10000], [0], [0]), isFalse);
      expect(customerCollectionLedgerIntegrityAllowed([10000], [0], [-1]), isFalse);
      expect(customerCollectionLedgerIntegrityAllowed([10000], [0], [double.nan]), isFalse);
      expect(customerCollectionLedgerIntegrityAllowed([10000], [0], [double.infinity]), isFalse);
    });
    test('rejects collections when old ledger is already over-collected', () {
      expect(customerCollectionLedgerIntegrityAllowed([5000], [0], [5001]), isFalse);
    });
  });

  group('safe customer collection edit validation', () {
    test('editing a receipt can reuse its old amount within available debt', () {
      expect(collectionEditAmountAllowed(10000, 3000, 7000), isTrue);
      expect(collectionEditAmountAllowed(10000, 3000, 6000), isTrue);
    });
    test('edit cannot exceed debt after other receipts are retained', () {
      expect(collectionEditAmountAllowed(10000, 3000, 7001), isFalse);
      expect(collectionEditAmountAllowed(10000, 10000, 1), isFalse);
    });
    test('exact remaining balance passes but any excess fails', () {
      expect(collectionEditAmountAllowed(10000, 3000, 7000), isTrue);
      expect(collectionEditAmountAllowed(10000, 3000, 7000.000001), isFalse);
      expect(collectionEditAmountAllowed(10000, 9999.9999, 0.0001), isTrue);
      expect(collectionEditAmountAllowed(10000, 9999.9999, 0.0001001), isFalse);
    });
    test('rejects invalid values and over-collected prior receipts', () {
      expect(collectionEditAmountAllowed(-1, 0, 1), isFalse);
      expect(collectionEditAmountAllowed(10000, -1, 1), isFalse);
      expect(collectionEditAmountAllowed(10000, 10001, 1), isFalse);
      expect(collectionEditAmountAllowed(10000, 0, double.nan), isFalse);
    });
  });

  group('customer collection amount validation', () {
    test('accepts collection equal to outstanding balance', () {
      expect(collectionAmountAllowed(5000, 5000), isTrue);
    });
    test('accepts partial collection within outstanding balance', () {
      expect(collectionAmountAllowed(10000, 4000), isTrue);
    });
    test('rejects collection above outstanding balance', () {
      expect(collectionAmountAllowed(5000, 5001), isFalse);
    });
    test('rejects zero, negative, and invalid outstanding balances', () {
      expect(collectionAmountAllowed(5000, 0), isFalse);
      expect(collectionAmountAllowed(5000, -1), isFalse);
      expect(collectionAmountAllowed(-100, 10), isFalse);
      expect(collectionAmountAllowed(double.nan, 10), isFalse);
      expect(collectionAmountAllowed(100, double.infinity), isFalse);
    });
  });

  group('invoice edit protection with pooled customer receipts', () {
    test('allows edits when revised outstanding still covers all receipts', () {
      expect(customerInvoiceEditCollectionCoverageAllowed(10000, 5000, 4000, 2000), isTrue);
      expect(customerInvoiceEditCollectionCoverageAllowed(10000, 5000, 4000, 4000), isTrue);
    });
    test('blocks edits that reduce customer debt below pooled receipts', () {
      expect(customerInvoiceEditCollectionCoverageAllowed(5000, 5000, 4000, 0), isFalse);
    });
    test('honors tolerance only for tiny rounding differences', () {
      expect(customerInvoiceEditCollectionCoverageAllowed(5000, 5000, 3000, 2999.99995), isTrue);
      expect(customerInvoiceEditCollectionCoverageAllowed(5000, 5000, 3000, 2999.99), isFalse);
    });

    test('invoice edit collection coverage tolerance boundary is explicit', () {
      expect(customerInvoiceEditCollectionCoverageAllowed(5000, 5000, 3000, 2999.9999), isTrue);
      expect(customerInvoiceEditCollectionCoverageAllowed(5000, 5000, 3000, 2999.999899), isFalse);
      expect(customerInvoiceEditCollectionCoverageAllowed(5000, 0, 5000.0001, 0), isTrue);
      expect(customerInvoiceEditCollectionCoverageAllowed(5000, 0, 5000.000101, 0), isFalse);
    });
    test('rejects invalid or non-finite ledger values', () {
      expect(customerInvoiceEditCollectionCoverageAllowed(-1, 0, 0, 1), isFalse);
      expect(customerInvoiceEditCollectionCoverageAllowed(10000, 10001, 0, 1), isFalse);
      expect(customerInvoiceEditCollectionCoverageAllowed(10000, 0, -1, 1), isFalse);
      expect(customerInvoiceEditCollectionCoverageAllowed(10000, 0, 0, double.nan), isFalse);
      expect(customerInvoiceEditCollectionCoverageAllowed(double.infinity, 0, 0, 1), isFalse);
    });
  });

  group('global customer debt integrity', () {
      test('accepts reconciled customer debt and collections', () {
        expect(globalCustomerDebtIntegrityAllowed(15000, 3000), isTrue);
        expect(globalCustomerDebtIntegrityAllowed(3000, 3000), isTrue);
      });
      test('rejects collection totals exceeding outstanding debt', () {
        expect(globalCustomerDebtIntegrityAllowed(5000, 5001), isFalse);
      });
      test('rejects invalid totals and orphan collections', () {
        expect(globalCustomerDebtIntegrityAllowed(-1, 0), isFalse);
        expect(globalCustomerDebtIntegrityAllowed(100, -1), isFalse);
        expect(globalCustomerDebtIntegrityAllowed(double.nan, 0), isFalse);
        expect(globalCustomerDebtIntegrityAllowed(100, 10, orphanCollections: 10), isFalse);
      });
      test('tolerates only small rounding discrepancy', () {
        expect(globalCustomerDebtIntegrityAllowed(5000, 5000.00005), isTrue);
        expect(globalCustomerDebtIntegrityAllowed(5000, 5000.01), isFalse);
      });
    });
  group('persisted sale financial integrity', () {
    test('valid cash and credit sale records pass', () {
      expect(saleRowsFinancialIntegrityAllowed([2,1.5],[5000,4000],[10000,6000],[10000,2000],['نقدي','آجل'],[false,true]),isTrue);
    });
    test('sale total must equal rounded kilograms times price', () {
      expect(saleRowsFinancialIntegrityAllowed([2],[5000],[9999],[9999],['نقدي'],[false]),isFalse);
    });
    test('cash sale must be fully paid', () {
      expect(saleRowsFinancialIntegrityAllowed([2],[5000],[10000],[9000],['نقدي'],[false]),isFalse);
    });
    test('credit sales must have customer and payment within total', () {
      expect(saleRowsFinancialIntegrityAllowed([2],[5000],[10000],[2000],['آجل'],[false]),isFalse);
      expect(saleRowsFinancialIntegrityAllowed([2],[5000],[10000],[11000],['آجل'],[true]),isFalse);
    });
    test('rejects invalid inputs and mismatched list lengths', () {
      expect(saleRowsFinancialIntegrityAllowed([0],[5000],[0],[0],['آجل'],[true]),isFalse);
      expect(saleRowsFinancialIntegrityAllowed([double.nan],[5000],[10000],[0],['آجل'],[true]),isFalse);
      expect(saleRowsFinancialIntegrityAllowed([2],[5000],[10000],[0],['آجل'],[]),isFalse);
    });
    test('empty sales history is structurally valid', () {
      expect(saleRowsFinancialIntegrityAllowed([],[],[],[],[],[]),isTrue);
    });
  });

  group('customer ledger integrity before invoice deletion', () {
    test('accepts a consistent customer ledger', () {
      expect(customerSaleDeletionLedgerIntegrityAllowed(
        [2,1],[5000,4000],[10000,4000],[10000,1000],
        ['نقدي','آجل'],[true,true],[2000]),isTrue);
    });
    test('rejects corrupt invoice financial values before deletion', () {
      expect(customerSaleDeletionLedgerIntegrityAllowed(
        [2],[5000],[9999],[9999],['نقدي'],[true],[]),isFalse);
      expect(customerSaleDeletionLedgerIntegrityAllowed(
        [2],[5000],[10000],[9000],['نقدي'],[true],[]),isFalse);
    });
    test('rejects invalid pooled receipts before deletion', () {
      expect(customerSaleDeletionLedgerIntegrityAllowed(
        [2],[5000],[10000],[0],['آجل'],[true],[10001]),isFalse);
      expect(customerSaleDeletionLedgerIntegrityAllowed(
        [2],[5000],[10000],[0],['آجل'],[true],[double.nan]),isFalse);
    });
    test('rejects mismatched sale arrays', () {
      expect(customerSaleDeletionLedgerIntegrityAllowed(
        [2],[5000],[10000],[0],['آجل'],[],[]),isFalse);
    });
  });

  group('strict pooled receipt ledger balance', () {
    test('rejects collection even slightly above outstanding without rounding forgiveness', () {
      expect(customerCollectionLedgerIntegrityAllowed([5000], [0], [5000.00005]), isFalse);
    });
    test('accepts exact balance and multiple invoices/receipts', () {
      expect(customerCollectionLedgerIntegrityAllowed([10000, 5000], [2000, 1000], [3000, 9000]), isTrue);
    });
    test('rejects invalid individual invoice payments and receipt values', () {
      expect(customerCollectionLedgerIntegrityAllowed([10000], [10001], []), isFalse);
      expect(customerCollectionLedgerIntegrityAllowed([10000], [-1], []), isFalse);
      expect(customerCollectionLedgerIntegrityAllowed([10000], [0], [0]), isFalse);
      expect(customerCollectionLedgerIntegrityAllowed([10000], [0], [double.infinity]), isFalse);
    });
    test('rejects inconsistent array lengths and non-finite aggregate values', () {
      expect(customerCollectionLedgerIntegrityAllowed([10000], [], []), isFalse);
      expect(customerCollectionLedgerIntegrityAllowed([double.nan], [0], []), isFalse);
    });
  });

}


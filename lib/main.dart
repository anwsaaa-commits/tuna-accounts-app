import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:intl/intl.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:sqflite/sqflite.dart';
import 'package:path/path.dart' as p;
import 'package:pdf/pdf.dart' as pdf;
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import 'package:flutter_contacts/flutter_contacts.dart';
import 'package:permission_handler/permission_handler.dart' as permissions;
import 'package:pdf_text_shaper/pdf_text_shaper.dart';
import 'package:url_launcher/url_launcher.dart';
import 'pdf_text_utils.dart';

const gold = Color(0xFFD7AF59);
const dark = Color(0xFF101114);
const panel = Color(0xFF202024);

// Session-only contact cache to avoid repeatedly querying and sorting the full address book.
List<Contact>? _contactCache;

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await initializeDateFormatting('ar');
  await DB.instance.database;
  runApp(const TunaApp());
}
// Reject corrupted purchase records or expense rows before trusting batch/global profit.
bool batchFinancialInputsAllowed(num grossKg,num netKg,num purchasePrice,num totalCost,List<num> expenses,{double tolerance=0.0001}) {
  if (!grossKg.isFinite || !netKg.isFinite || !purchasePrice.isFinite || !totalCost.isFinite ||
      grossKg <= 0 || netKg <= 0 || netKg > grossKg + tolerance || purchasePrice <= 0 || totalCost < 0) return false;
  if (totalCost != (grossKg * purchasePrice).round()) return false;
  for (final expense in expenses) {
    if (!expense.isFinite || expense <= 0) return false;
  }
  return true;
}
bool allocationRevenueShareAllowed(num saleTotal,num saleKg,num allocatedKg,{double tolerance=0.0001}) {
  if (!saleTotal.isFinite || !saleKg.isFinite || !allocatedKg.isFinite || saleTotal <= 0 || saleKg <= 0 || allocatedKg <= 0) return false;
  return allocatedKg <= saleKg + tolerance;
}
double allocationRevenueShare(num saleTotal,num saleKg,num allocatedKg) {
  if (!allocationRevenueShareAllowed(saleTotal,saleKg,allocatedKg)) return 0;
  return (saleTotal * (allocatedKg / saleKg)).toDouble();
}
bool saleAllocationsMatchInvoice(num saleKg,List<num> allocatedKgs,{double tolerance=0.0001}) {
  if (!saleKg.isFinite || saleKg <= 0) return false;
  var total=0.0;
  for (final kg in allocatedKgs) {
    if (!kg.isFinite || kg <= 0) return false;
    total+=kg;
  }
  return total.isFinite && (saleKg-total).abs() <= tolerance;}

double batchUnitCost(num purchaseCost,num expenses,num netKg) {
  if (!purchaseCost.isFinite || !expenses.isFinite || !netKg.isFinite ||
      purchaseCost < 0 || expenses < 0 || netKg <= 0) return 0;
  return (purchaseCost + expenses) / netKg;
}
// A batch profit may be shown as reliable only when its own financial inputs
// are valid and stock allocations reconcile globally and within this batch.
bool batchStatementIntegrityAllowed(num netKg, num purchaseCost, num batchExpenses,
    num soldKg, num revenue, num unallocatedKg, bool allocationsOk,
    {double tolerance=0.0001}) {
  if (!netKg.isFinite || !purchaseCost.isFinite || !batchExpenses.isFinite ||
      !soldKg.isFinite || !revenue.isFinite || !unallocatedKg.isFinite ||
      netKg <= 0 || purchaseCost < 0 || batchExpenses < 0 || soldKg < 0 ||
      revenue < 0 || unallocatedKg < 0 || !allocationsOk) return false;
  if (soldKg <= tolerance && revenue > tolerance) return false;
  if (soldKg > tolerance && revenue <= tolerance) return false;
  return soldKg <= netKg + tolerance && unallocatedKg <= tolerance;
}

double batchNetProfit(num revenue,num soldKg,num unitCost) {
  if (!revenue.isFinite || !soldKg.isFinite || !unitCost.isFinite ||
      revenue < 0 || soldKg < 0 || unitCost < 0) return 0;
  return (revenue - (soldKg * unitCost)).toDouble();
}
// Global profit is final only after at least one batch exists and all stock is sold with allocations reconciled.
bool globalProfitFinalAllowed(num batchCount,num remainingKg,num unallocatedKg,bool integrityOk,{double tolerance=0.0001}) {
  if (!batchCount.isFinite || !remainingKg.isFinite || !unallocatedKg.isFinite ||
      batchCount <= 0 || remainingKg < 0 || unallocatedKg < 0 || !integrityOk) return false;
  return remainingKg <= tolerance && unallocatedKg <= tolerance;
}

bool generalExpenseRowsValid(List<num> expenses) => expenses.every((amount)=>amount.isFinite&&amount>0);

double globalNetProfit(num salesRevenue,num costOfSold,num generalExpenses) {
  if (!salesRevenue.isFinite || !costOfSold.isFinite || !generalExpenses.isFinite ||
      salesRevenue < 0 || costOfSold < 0 || generalExpenses < 0) return 0;
  return (salesRevenue - costOfSold - generalExpenses).toDouble();
}

// Do not present a partial/estimated margin as final profit while any purchased stock remains.
double finalizedProfitOrZero(num profit, bool isFinal) =>
    profit.isFinite && isFinal ? profit.toDouble() : 0.0;
// Show profit earned by sold stock as soon as allocation and ledger integrity are verified.
double realizedProfitOrZero(num profit, bool integrityOk) =>
    profit.isFinite && integrityOk ? profit.toDouble() : 0.0;

double unallocatedSaleKg(num totalSold,num allocated,num migrationWarning) {
  if (!totalSold.isFinite || !allocated.isFinite ||
      totalSold < 0 || allocated < 0) return 0;
  // Recalculate from current sales and allocations. The migration warning is
  // historical and can become stale after invoices are deleted, so it must not
  // keep profit blocked after the underlying discrepancy has been resolved.
  return (totalSold-allocated).abs().toDouble();
}


bool saleFinancialEditAllowed(num total, num paid, String kind, bool hasCustomer) =>
    saleFinancialValuesAllowed(total, paid, kind, hasCustomer);

bool saleRowsFinancialIntegrityAllowed(
    List<num> weights, List<num> prices, List<num> totals, List<num> paid,
    List<String> kinds, List<bool> hasCustomers) {
  if (weights.length != prices.length || weights.length != totals.length ||
      weights.length != paid.length || weights.length != kinds.length ||
      weights.length != hasCustomers.length) return false;
  for (var i=0; i<weights.length; i++) {
    final kg=weights[i], price=prices[i], total=totals[i], payment=paid[i];
    if (!kg.isFinite || kg<=0 || !price.isFinite || price<=0 ||
        !total.isFinite || !payment.isFinite || total<=0 ||
        (kg*price).round()!=total ||
        !saleFinancialValuesAllowed(total,payment,kinds[i],hasCustomers[i])) return false;
  }
  return true;
}

bool saleFinancialValuesAllowed(num total, num paid, String kind, bool hasCustomer) {
  if (!total.isFinite || !paid.isFinite || total <= 0 || paid < 0 || paid > total) return false;
  if (kind != 'نقدي' && kind != 'آجل') return false;
  if (kind == 'نقدي' && paid != total) return false;
  if (kind == 'آجل' && !hasCustomer) return false;
  return true;
}

bool customerSaleDeletionLedgerIntegrityAllowed(
    List<num> weights, List<num> prices, List<num> totals, List<num> paid,
    List<String> kinds, List<bool> hasCustomers, List<num> collectionAmounts) {
  return saleRowsFinancialIntegrityAllowed(weights,prices,totals,paid,kinds,hasCustomers) &&
      customerCollectionLedgerIntegrityAllowed(totals,paid,collectionAmounts);
}

bool customerCollectionLedgerIntegrityAllowed(List<num> invoiceTotals, List<num> invoicePaid, List<num> collectionAmounts) {
  if (invoiceTotals.length != invoicePaid.length) return false;
  var outstanding = 0.0;
  for (var i = 0; i < invoiceTotals.length; i++) {
    final total = invoiceTotals[i], paid = invoicePaid[i];
    if (!total.isFinite || !paid.isFinite || total <= 0 || paid < 0 || paid > total) return false;
    outstanding += total - paid;
  }
  var collected = 0.0;
  for (final amount in collectionAmounts) {
    if (!amount.isFinite || amount <= 0) return false;
    collected += amount;
  }
  return outstanding.isFinite && collected.isFinite && collected <= outstanding;
}


bool globalCustomerDebtIntegrityAllowed(num outstanding, num collections, {num orphanCollections=0, double tolerance=0.0001}) {
  if (!outstanding.isFinite || !collections.isFinite || !orphanCollections.isFinite ||
      outstanding < 0 || collections < 0 || orphanCollections < 0 || tolerance < 0 ||
      orphanCollections > tolerance) return false;
  return collections <= outstanding + tolerance;
}
bool collectionAmountAllowed(num outstanding, num amount) {
  if (!outstanding.isFinite || !amount.isFinite || outstanding < 0 || amount <= 0) return false;
  return amount <= outstanding;
}

bool collectionEditAmountAllowed(num outstanding, num otherReceipts, num newAmount) {
  if (!outstanding.isFinite || !otherReceipts.isFinite || !newAmount.isFinite ||
      outstanding < 0 || otherReceipts < 0 || otherReceipts > outstanding || newAmount <= 0) return false;
  // Normalize subtraction noise before strict comparison; do not forgive real overpayments.
  const scale = 1000000000;
  final remaining = ((outstanding - otherReceipts) * scale).round() / scale;
  final amount = (newAmount * scale).round() / scale;
  return amount <= remaining;
}

bool customerInvoiceEditCollectionCoverageAllowed(num totalOutstanding, num oldInvoiceOutstanding, num collected, num newInvoiceOutstanding, {double tolerance=0.0001}) {
  if (!totalOutstanding.isFinite || !oldInvoiceOutstanding.isFinite || !collected.isFinite || !newInvoiceOutstanding.isFinite ||
      totalOutstanding < 0 || oldInvoiceOutstanding < 0 || collected < 0 || newInvoiceOutstanding < 0 ||
      oldInvoiceOutstanding > totalOutstanding || collected > totalOutstanding + tolerance) return false;
  // Collections are pooled by customer. Editing an invoice is safe only if the
  // remaining customer debt still covers every receipt after replacing its old balance.
  final revisedOutstanding=totalOutstanding-oldInvoiceOutstanding+newInvoiceOutstanding;
  return revisedOutstanding + tolerance >= collected;
}

bool invoiceDeletionAllowed(num totalOutstanding, num targetOutstanding, num collected) {
  if (!totalOutstanding.isFinite || !targetOutstanding.isFinite || !collected.isFinite ||
      totalOutstanding < 0 || targetOutstanding < 0 || collected < 0 ||
      targetOutstanding > totalOutstanding) return false;
  // Pooled customer receipts must remain covered by the outstanding balance
  // after the invoice is removed; otherwise deletion would create orphaned receipts.
  return collected <= totalOutstanding - targetOutstanding;
}

bool saleDeletionAllocationIntegrityOk(num saleKg, num allocatedKg, bool rowsValid, bool batchReferencesValid, {double tolerance=0.0001}) {
  if (!saleKg.isFinite || !allocatedKg.isFinite || saleKg <= 0 || allocatedKg < 0 || !rowsValid || !batchReferencesValid) return false;
  return (saleKg-allocatedKg).abs() <= tolerance;
}
bool saleAllocationMismatch(num saleKg,num allocatedKg,{double tolerance=0.0001}) {
  if (!saleKg.isFinite || !allocatedKg.isFinite || saleKg < 0 || allocatedKg < 0) return true;
  return (saleKg-allocatedKg).abs()>tolerance;
}
bool batchAllocationOverage(num allocatedKg,num netKg,{double tolerance=0.0001}) {
  if (!allocatedKg.isFinite || !netKg.isFinite || allocatedKg < 0 || netKg < 0) return true;
  return allocatedKg>netKg+tolerance;
}
bool allocationRowValid(num kg) => kg.isFinite && kg > 0;
bool batchExpenseFinancialEditAllowed(num allocatedKg,{double tolerance=0.0001}) {
  if (!allocatedKg.isFinite || allocatedKg < 0) return false;
  return allocatedKg <= tolerance;
}

// Protect historical batch cost and yield once sales are attached; notes remain editable.
bool batchFinancialEditAllowed(num allocatedKg, num oldGross, num oldPrice, num oldNet, num newGross, num newPrice, num newNet, {double tolerance=0.0001}) {
  if (!allocatedKg.isFinite || allocatedKg < 0 || !oldGross.isFinite || !oldPrice.isFinite || !oldNet.isFinite || !newGross.isFinite || !newPrice.isFinite || !newNet.isFinite) return false;
  if (allocatedKg <= tolerance) return true;
  return oldGross == newGross && oldPrice == newPrice && oldNet == newNet;}

String normalizeNumericInput(String raw) {
  var value=raw.trim()
      .replaceAll('٠','0').replaceAll('١','1').replaceAll('٢','2')
      .replaceAll('٣','3').replaceAll('٤','4').replaceAll('٥','5')
      .replaceAll('٦','6').replaceAll('٧','7').replaceAll('٨','8')
      .replaceAll('٩','9')
      .replaceAll('۰','0').replaceAll('۱','1').replaceAll('۲','2')
      .replaceAll('۳','3').replaceAll('۴','4').replaceAll('۵','5')
      .replaceAll('۶','6').replaceAll('۷','7').replaceAll('۸','8')
      .replaceAll('۹','9')
      .replaceAll('٬','').replaceAll(' ', '');
  if (value.contains(',') && !value.contains('.')) value=value.replaceAll(',', '.');
  else value=value.replaceAll(',', '');
  return value;
}

double parseLocalizedDouble(String raw, String fieldName) {
  final value=double.tryParse(normalizeNumericInput(raw));
  if(value==null || !value.isFinite) throw Exception('أدخل $fieldName رقمًا صحيحًا، ويمكن استخدام النقطة أو الفاصلة للكسور');
  return value;
}

int parseLocalizedInt(String raw, String fieldName) {
  final value=int.tryParse(normalizeNumericInput(raw));
  if(value==null) throw Exception('أدخل $fieldName بالأرقام بشكل صحيح');
  return value;
}

String money(num value) => '${NumberFormat('#,##0', 'en').format(value)} ر.ي';
String dateLabel(String value) => DateFormat('yyyy/MM/dd HH:mm').format(DateTime.parse(value));

String normalizeWhatsAppNumber(String raw) {
  var digits = raw.replaceAll(RegExp(r'[^0-9]'), '');
  if (digits.startsWith('00')) digits = digits.substring(2);
  if (digits.startsWith('967')) return digits;
  if (digits.startsWith('0')) digits = digits.substring(1);
  return '967$digits';
}
String normalizeYemeniSmsNumber(String raw) {
  var phone = raw.replaceAll(RegExp(r'[^0-9+]'), '');
  if (phone.startsWith('00967')) return '+967' + phone.substring(5);
  if (phone.startsWith('967')) return '+' + phone;
  if (phone.startsWith('0')) return '+967' + phone.substring(1);
  if (!phone.startsWith('+') && phone.length == 9) return '+967' + phone;
  return phone;
}

String reservationArrivalMessage(String customerName, num kg) =>
    'مرحباً ' + customerName + '، نبلغك من تونة بلس أن الكمية المحجوزة (' + kg.toStringAsFixed(3) + ' كجم) قد وصلت. يمكنك التواصل معنا لتأكيد الاستلام. شكراً لك.\\n\\n📲 مراسلة تونــه بلــس عبر واتساب. https://wa.me/967733099270';


// Arabic shaping font plus a cached Latin fallback for invoice IDs and symbols.
ShapedFont? _latinPdfFallback;
Future<ShapedFont> loadArabicPdfFont() async {
  if (_latinPdfFallback == null) {
    final latinData = await rootBundle.load('assets/fonts/NotoSans-Regular.ttf');
    final latinBytes = latinData.buffer.asUint8List(latinData.offsetInBytes, latinData.lengthInBytes);
    _latinPdfFallback = ShapedFont.fromBytes(latinBytes, name: 'Noto Sans Latin');
  }
  final data = await rootBundle.load('assets/fonts/NotoNaskhArabic-Regular.ttf');
  final bytes = data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
  return ShapedFont.fromBytes(bytes, name: 'Noto Naskh Arabic');
}

pw.Widget pdfText(
  String value,
  ShapedFont font, {
  double fontSize = 11,
  pdf.PdfColor? color,
  ShapedTextAlign align = ShapedTextAlign.end,
}) => ShapedText(
  sanitizePdfText(value),
  style: ShapedTextStyle(
    font: font,
    fallbackFonts: _latinPdfFallback == null ? const [] : [_latinPdfFallback!],
    fontSize: fontSize,
    color: color ?? pdf.PdfColors.black,
    direction: ShapedTextDirection.auto,
    align: align,
    // Render only HarfBuzz-shaped vector glyphs; the invisible Unicode layer
    // triggered unsupported glyph errors during PDF creation on some text.
    preserveUnicodeText: false,
  ),
);

pw.Widget pdfCell(String value, ShapedFont font, {bool header = false}) =>
    pw.Padding(
      padding: const pw.EdgeInsets.all(6),
      child: pdfText(
        value,
        font,
        fontSize: header ? 8.5 : 9,
        color: header ? pdf.PdfColors.white : pdf.PdfColors.black,
        align: ShapedTextAlign.center,
      ),
    );

class TunaApp extends StatefulWidget {
  const TunaApp({super.key});
  @override State<TunaApp> createState() => _TunaAppState();
}
class _TunaAppState extends State<TunaApp> {
  bool isDark = true;
  @override
  void initState() {
    super.initState();
    _loadTheme();
  }
  Future<void> _loadTheme() async {
    final saved = await DB.instance.setting('theme_mode', 'dark');
    if (mounted) setState(() => isDark = saved != 'light');
  }
  Future<void> _toggleTheme() async {
    final next = !isDark;
    setState(() => isDark = next);
    await DB.instance.setSetting('theme_mode', next ? 'dark' : 'light');
  }
  @override
  Widget build(BuildContext context) {
    final brightness = isDark ? Brightness.dark : Brightness.light;
    final bg = isDark ? const Color(0xFF101A26) : const Color(0xFFF3F6FA);
    final card = isDark ? const Color(0xFF192635) : Colors.white;
    final foreground = isDark ? const Color(0xFFEAF1F7) : const Color(0xFF182A3A);
    const navy = Color(0xFF18334D);
    const blue = Color(0xFF2875A8);
    const teal = Color(0xFF28A6A0);
    return MaterialApp(
      title: 'تونة بلس',
      debugShowCheckedModeBanner: false,
      locale: const Locale('ar'),
      supportedLocales: const [Locale('ar'), Locale('en')],
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      theme: ThemeData(
        useMaterial3: true,
        brightness: brightness,
        scaffoldBackgroundColor: bg,
        colorScheme: ColorScheme.fromSeed(seedColor: blue, brightness: brightness).copyWith(primary: navy, secondary: teal, tertiary: gold, surface: card),
        appBarTheme: AppBarTheme(backgroundColor: bg, foregroundColor: foreground, centerTitle: true, elevation: 0, scrolledUnderElevation: 0, titleTextStyle: TextStyle(color: foreground, fontSize: 20, fontWeight: FontWeight.w700)),
        cardTheme: CardThemeData(color: card, elevation: 0, margin: const EdgeInsets.only(bottom: 10), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18), side: BorderSide(color: isDark ? const Color(0xFF26394B) : const Color(0xFFE5ECF2)))),
        textTheme: ThemeData(brightness: brightness).textTheme.apply(bodyColor: foreground, displayColor: foreground).copyWith(titleMedium: TextStyle(color: foreground, fontWeight: FontWeight.w700)),
        inputDecorationTheme: InputDecorationTheme(isDense: true, contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 15), labelStyle: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600), floatingLabelStyle: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700), filled: true, fillColor: isDark ? const Color(0xFF1E2D3D) : const Color(0xFFF7F9FC), border: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: BorderSide(color: isDark ? const Color(0xFF35485B) : const Color(0xFFDCE5ED))), enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: BorderSide(color: isDark ? const Color(0xFF35485B) : const Color(0xFFDCE5ED))), focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: const BorderSide(color: blue, width: 1.6))),
        dialogTheme: DialogThemeData(backgroundColor: card, surfaceTintColor: Colors.transparent, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)), titleTextStyle: TextStyle(color: foreground, fontSize: 19, fontWeight: FontWeight.w800), contentTextStyle: TextStyle(color: foreground, fontSize: 14)),
        snackBarTheme: SnackBarThemeData(backgroundColor: isDark ? const Color(0xFF26394B) : const Color(0xFF18334D), contentTextStyle: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600), behavior: SnackBarBehavior.floating, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14))),
        popupMenuTheme: PopupMenuThemeData(color: card, surfaceTintColor: Colors.transparent, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)), textStyle: TextStyle(color: foreground, fontWeight: FontWeight.w600)),
        tooltipTheme: TooltipThemeData(decoration: BoxDecoration(color: isDark ? const Color(0xFF33495D) : const Color(0xFF18334D), borderRadius: BorderRadius.circular(8)), textStyle: const TextStyle(color: Colors.white, fontSize: 12)),
        filledButtonTheme: FilledButtonThemeData(style: FilledButton.styleFrom(backgroundColor: teal, foregroundColor: Colors.white, disabledBackgroundColor: isDark ? const Color(0xFF334455) : const Color(0xFFDCE5ED), disabledForegroundColor: isDark ? const Color(0xFFB6C2CE) : const Color(0xFF7C8A97), minimumSize: const Size(0, 48), padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)), textStyle: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14))),
        outlinedButtonTheme: OutlinedButtonThemeData(style: OutlinedButton.styleFrom(foregroundColor: isDark ? const Color(0xFFEAF1F7) : const Color(0xFF18334D), minimumSize: const Size(0, 48), padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12), side: BorderSide(color: isDark ? const Color(0xFF8BA8BE) : const Color(0xFF52758E), width: 1.4), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)), textStyle: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14))),
        textButtonTheme: TextButtonThemeData(style: TextButton.styleFrom(foregroundColor: isDark ? const Color(0xFF62D0C5) : const Color(0xFF167E78), minimumSize: const Size(0, 44), padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10), textStyle: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14))),
        iconButtonTheme: IconButtonThemeData(style: IconButton.styleFrom(foregroundColor: foreground, minimumSize: const Size(44, 44), tapTargetSize: MaterialTapTargetSize.padded)),
        floatingActionButtonTheme: FloatingActionButtonThemeData(backgroundColor: teal, foregroundColor: Colors.white, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16))),
        navigationBarTheme: NavigationBarThemeData(backgroundColor: card, elevation: 0, labelTextStyle: const MaterialStatePropertyAll(TextStyle(fontSize: 11, fontWeight: FontWeight.w600)), indicatorColor: teal.withValues(alpha: 0.14), height: 66),
      ),
      home: AppShell(isDark: isDark, onToggleTheme: _toggleTheme),
    );
  }
}

class DB {
  DB._();
  // Prevent accidental duplicate submissions while an identical ledger write is in flight.
  final Set<String> _pendingWriteKeys = {};
  Future<int> _guardedWrite(String key, Future<int> Function() operation) async {
    if (!_pendingWriteKeys.add(key)) throw Exception('العملية قيد الحفظ بالفعل؛ انتظر حتى يكتمل الحفظ.');
    try { return await operation(); } finally { _pendingWriteKeys.remove(key); }
  }
  static final DB instance = DB._();
  Database? _database;
  Future<Database> get database async {
    if (_database != null) return _database!;
    _database = await openDatabase(p.join(await getDatabasesPath(), 'tuna_plus.db'), version: 8,
      onUpgrade: (db, oldVersion, newVersion) async {
        if (oldVersion < 2) { await db.execute("CREATE TABLE private_batches(id INTEGER PRIMARY KEY AUTOINCREMENT,name TEXT NOT NULL DEFAULT '',gross_kg REAL NOT NULL,purchase_price INTEGER NOT NULL,total_cost INTEGER NOT NULL,net_kg REAL NOT NULL,created TEXT NOT NULL,note TEXT)"); }
        if (oldVersion < 3) { await db.execute('CREATE TABLE expenses(id INTEGER PRIMARY KEY AUTOINCREMENT,amount INTEGER NOT NULL,note TEXT NOT NULL,created TEXT NOT NULL)'); }
        if (oldVersion < 4) { await db.execute('CREATE TABLE reservations(id INTEGER PRIMARY KEY AUTOINCREMENT,customer_name TEXT NOT NULL,phone TEXT,kg REAL NOT NULL,price INTEGER NOT NULL,total INTEGER NOT NULL,deposit INTEGER NOT NULL DEFAULT 0,status TEXT NOT NULL,note TEXT,created TEXT NOT NULL)'); }
        if (oldVersion < 5) { await db.execute('CREATE TABLE batch_expenses(id INTEGER PRIMARY KEY AUTOINCREMENT,batch_id INTEGER NOT NULL,amount INTEGER NOT NULL,note TEXT NOT NULL,created TEXT NOT NULL,FOREIGN KEY(batch_id) REFERENCES private_batches(id))'); await db.execute('CREATE TABLE sale_batch_allocations(sale_id INTEGER NOT NULL,batch_id INTEGER NOT NULL,kg REAL NOT NULL,PRIMARY KEY(sale_id,batch_id),FOREIGN KEY(sale_id) REFERENCES sales(id),FOREIGN KEY(batch_id) REFERENCES private_batches(id))'); }
        if (oldVersion < 6) {
          final batches = await db.query('private_batches', orderBy: 'created ASC,id ASC');
          final oldSales = await db.query('sales', orderBy: 'created ASC,id ASC');
          final remaining = batches.map((b) => (b['net_kg'] as num).toDouble()).toList();
          var migrationUnallocatedKg=0.0;
          for (final sale in oldSales) {
            var qty = (sale['kg'] as num).toDouble();
            for (var i=0; i<batches.length && qty>0.000001; i++) {
              final available = remaining[i] > 0 ? remaining[i] : 0.0;
              final take = qty < available ? qty : available;
              if (take <= 0) continue;
              await db.insert('sale_batch_allocations', {'sale_id':sale['id'],'batch_id':batches[i]['id'],'kg':take});
              remaining[i] -= take; qty -= take;
            }
            if(qty>0.000001)migrationUnallocatedKg+=qty;
          }
          await db.insert('settings',{'key':'legacy_unallocated_sales_kg','value':migrationUnallocatedKg.toString()},conflictAlgorithm:ConflictAlgorithm.replace);
        }
        if (oldVersion < 7) {
          await db.execute("ALTER TABLE private_batches ADD COLUMN name TEXT NOT NULL DEFAULT ''");
          final legacyBatches = await db.query('private_batches', orderBy:'created ASC,id ASC');
          for (var i=0; i<legacyBatches.length; i++) {
            await db.update('private_batches', {'name':'الدفعة رقم ${i+1}'}, where:'id=?', whereArgs:[legacyBatches[i]['id']]);
          }
        }
        if (oldVersion < 8) {
          final columns = await db.rawQuery('PRAGMA table_info(private_batches)');
          final hasName = columns.any((column) => column['name'] == 'name');
          if (!hasName) {
            await db.execute("ALTER TABLE private_batches ADD COLUMN name TEXT NOT NULL DEFAULT ''");
          }
          final unnamed = await db.query('private_batches', where: "name = '' OR name IS NULL", orderBy: 'created ASC,id ASC');
          for (var i = 0; i < unnamed.length; i++) {
            await db.update('private_batches', {'name':'الدفعة رقم ${unnamed[i]['id']}'}, where:'id=?', whereArgs:[unnamed[i]['id']]);
          }
        }
      },
      onCreate: (db, version) async {
        await db.execute('CREATE TABLE customers(id INTEGER PRIMARY KEY AUTOINCREMENT,name TEXT NOT NULL,phone TEXT,note TEXT)');
        await db.execute('CREATE TABLE sales(id INTEGER PRIMARY KEY AUTOINCREMENT,invoice TEXT UNIQUE,customer_id INTEGER,kg REAL,price INTEGER,total INTEGER,paid INTEGER,kind TEXT,note TEXT,created TEXT)');
        await db.execute('CREATE TABLE collections(id INTEGER PRIMARY KEY AUTOINCREMENT,customer_id INTEGER,amount INTEGER,note TEXT,created TEXT)');
        await db.execute('CREATE TABLE settings(key TEXT PRIMARY KEY,value TEXT)');
        await db.execute("CREATE TABLE private_batches(id INTEGER PRIMARY KEY AUTOINCREMENT,name TEXT NOT NULL DEFAULT '',gross_kg REAL NOT NULL,purchase_price INTEGER NOT NULL,total_cost INTEGER NOT NULL,net_kg REAL NOT NULL,created TEXT NOT NULL,note TEXT)");
        await db.execute('CREATE TABLE expenses(id INTEGER PRIMARY KEY AUTOINCREMENT,amount INTEGER NOT NULL,note TEXT NOT NULL,created TEXT NOT NULL)');
        await db.execute('CREATE TABLE reservations(id INTEGER PRIMARY KEY AUTOINCREMENT,customer_name TEXT NOT NULL,phone TEXT,kg REAL NOT NULL,price INTEGER NOT NULL,total INTEGER NOT NULL,deposit INTEGER NOT NULL DEFAULT 0,status TEXT NOT NULL,note TEXT,created TEXT NOT NULL)');
        await db.execute('CREATE TABLE batch_expenses(id INTEGER PRIMARY KEY AUTOINCREMENT,batch_id INTEGER NOT NULL,amount INTEGER NOT NULL,note TEXT NOT NULL,created TEXT NOT NULL,FOREIGN KEY(batch_id) REFERENCES private_batches(id))');
        await db.execute('CREATE TABLE sale_batch_allocations(sale_id INTEGER NOT NULL,batch_id INTEGER NOT NULL,kg REAL NOT NULL,PRIMARY KEY(sale_id,batch_id),FOREIGN KEY(sale_id) REFERENCES sales(id),FOREIGN KEY(batch_id) REFERENCES private_batches(id))');
        await db.insert('settings', {'key':'shop','value':'تونة بلس'});
        await db.insert('settings', {'key':'price','value':'6500'});
        await db.insert('settings', {'key':'legacy_unallocated_sales_kg','value':'0'});
        await db.insert('settings', {'key':'bank','value':'254127488'});
        await db.insert('settings', {'key':'owner','value':'محمد صالح بن صالح علي الخلاقي'});
        await db.insert('settings', {'key':'address','value':'فوه المتضررين بجانب مسجد هائل خلف البريد'});
      });
    return _database!;
  }
  Future<List<Map<String,Object?>>> customers() async => (await database).query('customers', orderBy: 'name');
  Future<List<Map<String,Object?>>> sales() async => (await database).query('sales', orderBy: 'created DESC');
  Future<List<Map<String,Object?>>> salesForBatch(int batchId) async { final db=await database; return db.rawQuery('SELECT s.*,a.kg AS batch_kg FROM sales s INNER JOIN sale_batch_allocations a ON a.sale_id=s.id WHERE a.batch_id=? ORDER BY s.created DESC,s.id DESC',[batchId]); }
  Future<List<Map<String,Object?>>> overdueCreditInvoices({int? batchId}) async {
    final db=await database;
    if(batchId==null){
      return db.rawQuery("SELECT s.id,s.invoice,s.total,s.paid,s.created,c.name AS customer_name,(s.total-s.paid) AS due FROM sales s INNER JOIN customers c ON c.id=s.customer_id WHERE s.kind='آجل' AND s.total>s.paid ORDER BY s.created DESC,s.id DESC");
    }
    // Attribute each unpaid invoice balance only to its selected batch. Legacy invoices
    // split across batches are apportioned by their allocated weight to avoid duplicate debt.
    return db.rawQuery("SELECT s.id,s.invoice,s.total,s.paid,s.created,s.kg,a.kg AS batch_kg,c.name AS customer_name,CASE WHEN a.kg>=s.kg THEN (s.total-s.paid) ELSE CAST(ROUND((s.total-s.paid)*a.kg/s.kg) AS INTEGER) END AS due FROM sales s INNER JOIN customers c ON c.id=s.customer_id INNER JOIN sale_batch_allocations a ON a.sale_id=s.id WHERE s.kind='آجل' AND s.total>s.paid AND a.batch_id=? ORDER BY s.created DESC,s.id DESC",[batchId]);
  }
  Future<int> updateCustomer(int id,String name,String phone,String note) async {
    if(name.trim().isEmpty)throw Exception('اسم العميل مطلوب');
    return (await database).update('customers',{'name':name.trim(),'phone':phone.trim(),'note':note.trim()},where:'id=?',whereArgs:[id]);
  }
  Future<int> deleteCustomer(int id) async {
    final db=await database;
    return db.transaction((txn) async {
      final sales=await txn.query('sales',where:'customer_id=?',whereArgs:[id],limit:1);
      final receipts=await txn.query('collections',where:'customer_id=?',whereArgs:[id],limit:1);
      if(sales.isNotEmpty||receipts.isNotEmpty)throw Exception('لا يمكن حذف العميل لوجود فواتير أو تحصيلات مرتبطة به. يمكنك تعديل بياناته بدلًا من حذفه للحفاظ على السجلات المالية.');
      return txn.delete('customers',where:'id=?',whereArgs:[id]);
    });
  }
  Future<int> addCustomer(String name, String phone, String note) async {
    if (name.trim().isEmpty) throw Exception('اسم العميل مطلوب');
    return (await database).insert('customers', {'name':name.trim(),'phone':phone.trim(),'note':note.trim()});
  }
  Future<List<Map<String,Object?>>> batchStocks() async {
    final db=await database;
    final batches=await db.query('private_batches',orderBy:'created ASC,id ASC');
    final result=<Map<String,Object?>>[];
    for(final b in batches){
      final sold=(await db.rawQuery('SELECT COALESCE(SUM(kg),0) kg FROM sale_batch_allocations WHERE batch_id=?',[b['id']])).first['kg'] as num;
      final net=b['net_kg'] as num;
      result.add({...b,'sold_kg':sold,'remaining_kg':net-sold});
    }
    return result;
  }
  Future<int> addSale(int? customerId, int batchId, double kg, int price, int paid, String type, String note) async {
    if (!kg.isFinite || kg <= 0 || price <= 0 || paid < 0) throw Exception('تحقق من الوزن والسعر والمدفوع');
    if (type != 'نقدي' && type != 'آجل') throw Exception('نوع البيع غير صحيح');
    if (type == 'آجل' && customerId == null) throw Exception('البيع الآجل يتطلب اختيار عميل لتسجيل الدين في كشف حسابه');
    final db = await database;
    final total = (kg * price).round();
    if (total <= 0) throw Exception('قيمة الفاتورة غير صحيحة');
    if (!saleFinancialValuesAllowed(total,paid,type,customerId!=null)) {
      if (paid > total) throw Exception('المدفوع لا يتجاوز الإجمالي');
      if (type == 'نقدي' && paid != total) throw Exception('البيع النقدي يجب أن يكون مدفوعاً بالكامل');
      if (type == 'آجل' && customerId == null) throw Exception('البيع الآجل يتطلب اختيار عميل لتسجيل الدين في كشف حسابه');
      throw Exception('قيم الفاتورة أو المدفوع غير صحيحة');
    }
    // Run stock validation and sale insertion in one transaction to prevent two
    // simultaneous sales from overselling the same remaining inventory.
    final saleGuardKey='sale:$batchId:$customerId:${kg.toStringAsFixed(6)}:$price:$paid:$type:${note.trim()}';
    return _guardedWrite(saleGuardKey, () => db.transaction((txn) async {
      final batchRows=await txn.query('private_batches',where:'id=?',whereArgs:[batchId],limit:1);
      if(batchRows.isEmpty) throw Exception('دفعة الشراء غير موجودة');
      final net=batchRows.first['net_kg'] as num;
      final allocated=(await txn.rawQuery('SELECT COALESCE(SUM(kg),0) kg FROM sale_batch_allocations WHERE batch_id=?',[batchId])).first['kg'] as num;
      final available=net-allocated;
      if(available+0.0001<kg) throw Exception('الوزن يتجاوز المتبقي في هذه الدفعة (${available.toStringAsFixed(3)} كجم).');
      final saleId=await txn.insert('sales', {
        'invoice':'TP-${DateTime.now().microsecondsSinceEpoch}','customer_id':customerId,
        'kg':kg,'price':price,'total':total,'paid':paid,'kind':type,'note':note.trim(),
        'created':DateTime.now().toIso8601String()
      });
      await txn.insert('sale_batch_allocations',{'sale_id':saleId,'batch_id':batchId,'kg':kg});
      return saleId;
    }));
  }
  // Financial-only invoice edits: keep weight/customer/batch allocation immutable.
  // Pooled customer receipts must remain fully covered after the revised invoice balance.
  Future<int> markInvoicePaid(int saleId) async {
    final db=await database;
    return _guardedWrite('invoice-paid:$saleId',()=>db.transaction((txn) async {
      final rows=await txn.query('sales',where:'id=?',whereArgs:[saleId],limit:1);
      if(rows.isEmpty)throw Exception('الفاتورة غير موجودة');
      final sale=rows.first;final customerId=sale['customer_id'] as int?;
      if(customerId==null)throw Exception('لا يمكن تسديد فاتورة بدون حساب عميل');
      final total=sale['total'] as num, paid=sale['paid'] as num;
      if(sale['kind']!='آجل'||paid>=total)throw Exception('الفاتورة مدفوعة بالفعل أو ليست فاتورة آجلة');
      final customerSales=await txn.query('sales',where:'customer_id=?',whereArgs:[customerId]);
      final receipts=await txn.query('collections',where:'customer_id=?',whereArgs:[customerId]);
      final totals=customerSales.map((row)=>row['total'] as num).toList();
      final payments=customerSales.map((row)=>row['paid'] as num).toList();
      final receiptAmounts=receipts.map((row)=>row['amount'] as num).toList();
      if(!customerCollectionLedgerIntegrityAllowed(totals,payments,receiptAmounts))throw Exception('كشف حساب العميل غير متوازن؛ راجع التحصيلات قبل التسديد.');
      final outstanding=customerSales.fold<num>(0,(sum,row)=>sum+(row['total'] as num)-(row['paid'] as num));
      final collected=receipts.fold<num>(0,(sum,row)=>sum+(row['amount'] as num));
      if(!customerInvoiceEditCollectionCoverageAllowed(outstanding,total-paid,collected,0))throw Exception('لا يمكن تسديد الفاتورة بسبب تحصيلات سابقة تحتاج مراجعة الرصيد.');
      final oldNote=(sale['note'] as String? ?? '').trim();
      final note=oldNote.isEmpty?'تم تسديد الفاتورة بالكامل':'$oldNote • تم تسديد الفاتورة بالكامل';
      return txn.update('sales',{'paid':total.toInt(),'kind':'نقدي','note':note},where:'id=?',whereArgs:[saleId]);
    }));
  }
  Future<int> updateSaleFinancialDetails(int saleId, int price, int paid, String note) async {
    if (price <= 0 || paid < 0) throw Exception('تحقق من السعر والمدفوع');
    final db = await database;
    return _guardedWrite('sale-edit:$saleId', () => db.transaction((txn) async {
      final rows = await txn.query('sales', where:'id=?', whereArgs:[saleId], limit:1);
      if (rows.isEmpty) throw Exception('الفاتورة غير موجودة');
      final sale=rows.first;
      final kg=sale['kg'] as num;
      final customerId=sale['customer_id'] as int?;
      final kind=sale['kind'] as String;
      final revisedTotal=(kg*price).round();
      if (!saleFinancialValuesAllowed(revisedTotal,paid,kind,customerId!=null)) {
        if (paid > revisedTotal) throw Exception('المدفوع لا يتجاوز إجمالي الفاتورة');
        if (kind=='نقدي' && paid!=revisedTotal) throw Exception('الفاتورة النقدية يجب أن تكون مدفوعة بالكامل');
        throw Exception('القيم المالية الجديدة غير صحيحة');
      }
      if (customerId!=null) {
        final customerSales=await txn.query('sales',where:'customer_id=?',whereArgs:[customerId]);
        final receipts=await txn.query('collections',where:'customer_id=?',whereArgs:[customerId]);
        final invoiceTotals=customerSales.map((row)=>row['total'] as num).toList();
        final invoicePaid=customerSales.map((row)=>row['paid'] as num).toList();
        final receiptAmounts=receipts.map((row)=>row['amount'] as num).toList();
        if (!customerCollectionLedgerIntegrityAllowed(invoiceTotals,invoicePaid,receiptAmounts)) {
          throw Exception('كشف حساب العميل غير متوازن؛ لا يمكن تعديل الفاتورة حتى مراجعة التحصيلات.');
        }
        final outstanding=customerSales.fold<num>(0,(sum,row)=>sum+(row['total'] as num)-(row['paid'] as num));
        final oldOutstanding=(sale['total'] as num)-(sale['paid'] as num);
        final collected=receipts.fold<num>(0,(sum,row)=>sum+(row['amount'] as num));
        final revisedOutstanding=revisedTotal-paid;
        if (!customerInvoiceEditCollectionCoverageAllowed(outstanding,oldOutstanding,collected,revisedOutstanding)) {
          throw Exception('لا يمكن تعديل الفاتورة؛ الرصيد بعد التعديل لن يغطي التحصيلات المسجلة للعميل.');
        }
      }
      return txn.update('sales',{'price':price,'total':revisedTotal,'paid':paid,'note':note.trim()},where:'id=?',whereArgs:[saleId]);
    }));
  }
  Future<int> collect(int customerId, int amount, String note) async {
    if (amount <= 0) throw Exception('أدخل مبلغ تحصيل صحيح');
    if (note.trim().isEmpty) throw Exception('اكتب بيان التحصيل لتسهيل المراجعة');
    final db = await database;
    return _guardedWrite('collection:$customerId', () => db.transaction((txn) async {
      final customer = await txn.query('customers',where:'id=?',whereArgs:[customerId],limit:1);
      if (customer.isEmpty) throw Exception('العميل غير موجود؛ لا يمكن تسجيل تحصيل');
      final customerSales = await txn.query('sales',where:'customer_id=?',whereArgs:[customerId]);
      final customerCollections = await txn.query('collections',where:'customer_id=?',whereArgs:[customerId]);
      final invoiceTotals = customerSales.map((row) => row['total'] as num).toList();
      final invoicePaid = customerSales.map((row) => row['paid'] as num).toList();
      final collectionAmounts = customerCollections.map((row) => row['amount'] as num).toList();
      if (!customerCollectionLedgerIntegrityAllowed(invoiceTotals,invoicePaid,collectionAmounts)) {
        throw Exception('تعذر تسجيل التحصيل؛ توجد بيانات فواتير أو تحصيلات غير سليمة في حساب العميل. راجع السجل أولاً.');
      }
      final saleDue = customerSales.fold<num>(0,(sum,row) => sum + ((row['total'] as num) - (row['paid'] as num)));
      final collected = customerCollections.fold<num>(0,(sum,row) => sum + (row['amount'] as num));
      final outstanding = saleDue-collected;
      if (!collectionAmountAllowed(outstanding,amount)) throw Exception('المبلغ أكبر من الرصيد المستحق');
      return txn.insert('collections', {'customer_id':customerId,'amount':amount,'note':note.trim(),'created':DateTime.now().toIso8601String()});
    }));
  }
  Future<int> updateCollection(int customerId, int collectionId, int amount, String note) async {
    if (amount <= 0) throw Exception('أدخل مبلغ تحصيل صحيح');
    if (note.trim().isEmpty) throw Exception('اكتب بيان التحصيل لتسهيل المراجعة');
    return _guardedWrite('collection-edit:$collectionId', () async {
      final db = await database;
      return db.transaction((txn) async {
        final target = await txn.query('collections',where:'id=? AND customer_id=?',whereArgs:[collectionId,customerId],limit:1);
        if (target.isEmpty) throw Exception('التحصيل غير موجود في حساب هذا العميل');
        final sales = await txn.query('sales',where:'customer_id=?',whereArgs:[customerId]);
        final receipts = await txn.query('collections',where:'customer_id=?',whereArgs:[customerId]);
        final invoiceTotals = sales.map((r)=>r['total'] as num).toList();
        final invoicePaid = sales.map((r)=>r['paid'] as num).toList();
        final receiptAmounts = receipts.map((r)=>r['amount'] as num).toList();
        if (!customerCollectionLedgerIntegrityAllowed(invoiceTotals,invoicePaid,receiptAmounts)) {
          throw Exception('تعذر تعديل التحصيل؛ يوجد خلل في سجل حساب العميل. راجع السجل أولاً.');
        }
        final outstanding = sales.fold<num>(0,(sum,r)=>sum+(r['total'] as num)-(r['paid'] as num));
        final otherReceipts = receipts.where((r)=>(r['id'] as int)!=collectionId).fold<num>(0,(sum,r)=>sum+(r['amount'] as num));
        if (!collectionEditAmountAllowed(outstanding,otherReceipts,amount)) throw Exception('المبلغ الجديد أكبر من الرصيد المتاح للتحصيل');
        return txn.update('collections',{'amount':amount,'note':note.trim()},where:'id=? AND customer_id=?',whereArgs:[collectionId,customerId]);
      });
    });
  }
  Future<Map<String,num>> totals() async {
    final db=await database;
    final salesTotals=(await db.rawQuery('SELECT COALESCE(SUM(total),0) total,COALESCE(SUM(paid),0) paid,COALESCE(SUM(kg),0) weight FROM sales')).first;
    final collections=(await db.rawQuery('SELECT COALESCE(SUM(amount),0) total FROM collections')).first['total'] as num;
    final due=(await db.rawQuery('SELECT COALESCE(SUM(total-paid),0) total FROM sales')).first['total'] as num;
    final orphanCollections=(await db.rawQuery('SELECT COUNT(*) count FROM collections c LEFT JOIN customers cu ON cu.id=c.customer_id WHERE cu.id IS NULL')).first['count'] as num;
    var detailedCustomerLedgersOk=true;
    final allCustomers=await db.query('customers');
    for(final customer in allCustomers) {
      final cid=customer['id'] as int;
      final customerSales=await db.query('sales',where:'customer_id=?',whereArgs:[cid]);
      final customerCollections=await db.query('collections',where:'customer_id=?',whereArgs:[cid]);
      if(!customerCollectionLedgerIntegrityAllowed(
        customerSales.map((row)=>row['total'] as num).toList(),
        customerSales.map((row)=>row['paid'] as num).toList(),
        customerCollections.map((row)=>row['amount'] as num).toList())) {
        detailedCustomerLedgersOk=false;
        break;
      }
    }
    final debtIntegrityOk=globalCustomerDebtIntegrityAllowed(due,collections,orphanCollections:orphanCollections)&&detailedCustomerLedgersOk;
    final batches=await db.query('private_batches',orderBy:'created ASC,id ASC');
    final sales=await db.query('sales');
    final saleAllocations=await db.query('sale_batch_allocations');
    final batchExpenses=await db.query('batch_expenses');
    final legacyExpenseRows=await db.query('expenses');
    final legacyExpenses=legacyExpenseRows.fold<num>(0,(sum,row)=>sum+(row['amount'] as num));
    final netKg=batches.fold<num>(0,(sum,b)=>sum+(b['net_kg'] as num));
    final purchaseCost=batches.fold<num>(0,(sum,b)=>sum+(b['total_cost'] as num));
    final soldKg=salesTotals['weight'] as num;
    var costSold=0.0,stockCost=0.0,remainingKg=0.0,expenseTotal=legacyExpenses;
    var financialIntegrityOk=generalExpenseRowsValid(legacyExpenseRows.map((e)=>e['amount'] as num).toList());
    if(batchExpenses.any((e)=>!batches.any((b)=>b['id']==e['batch_id']))) financialIntegrityOk=false;
    // Reconcile the persisted migration warning against current sales and allocations.
    // Use the larger value to avoid double-counting historical migration gaps.
    final migratedGap=double.tryParse(await setting('legacy_unallocated_sales_kg','0'))??0.0;
    final allocatedSalesKg=saleAllocations.fold<num>(0,(sum,a)=>sum+(a['kg'] as num));
    var unallocatedKg=unallocatedSaleKg(soldKg,allocatedSalesKg,migratedGap);
    var allocationRowsValid=true;
    final allocatedBySale=<int,double>{};
    for(final a in saleAllocations) {
      if(!allocationRowValid(a['kg'] as num)) allocationRowsValid=false;
      final sid=a['sale_id'] as int;
      allocatedBySale[sid]=(allocatedBySale[sid]??0.0)+(a['kg'] as num).toDouble();
    }
    var allocationIntegrityOk=allocationRowsValid&&sales.every((sale)=>!saleAllocationMismatch(sale['kg'] as num,allocatedBySale[sale['id'] as int]??0));
    final allocatedByBatch=<int,double>{};
    for(final a in saleAllocations) {
      final bid=a['batch_id'] as int;
      allocatedByBatch[bid]=(allocatedByBatch[bid]??0.0)+(a['kg'] as num).toDouble();
    }
    for(final batch in batches) {
      if(batchAllocationOverage(allocatedByBatch[batch['id'] as int]??0,batch['net_kg'] as num)) allocationIntegrityOk=false;
    }
    for(final a in saleAllocations) {
      if(!sales.any((sale)=>sale['id']==a['sale_id']) || !batches.any((b)=>b['id']==a['batch_id'])) allocationIntegrityOk=false;
    }
    for(final sale in sales) {
      final allocated=allocatedBySale[sale['id'] as int]??0;
      if(saleAllocationMismatch(sale['kg'] as num,allocated)) allocationIntegrityOk=false;
    }
    for(final batch in batches){
      final id=batch['id'] as int, net=(batch['net_kg'] as num).toDouble(),baseCost=(batch['total_cost'] as num).toDouble();
      final batchExpenseRows=batchExpenses.where((e)=>e['batch_id']==id).toList();
      final exp=batchExpenseRows.fold<num>(0,(sum,e)=>sum+(e['amount'] as num)).toDouble();
      if(!batchFinancialInputsAllowed(batch['gross_kg'] as num,net,batch['purchase_price'] as num,baseCost,batchExpenseRows.map((e)=>e['amount'] as num).toList())) financialIntegrityOk=false;
      expenseTotal+=exp;
      final capital=baseCost+exp, unit=net>0?capital/net:0.0;
      final sold=saleAllocations.where((a)=>a['batch_id']==id).fold<num>(0,(sum,a)=>sum+(a['kg'] as num)).toDouble();
      final rem=(net-sold).clamp(0.0,net);
      if(batchAllocationOverage(sold,net)){allocationIntegrityOk=false;unallocatedKg=unallocatedKg>sold-net?unallocatedKg:sold-net;}
      costSold+=sold*unit; stockCost+=rem*unit; remainingKg+=rem;
    }
    // Legacy global expenses remain outside batch cost until the user assigns them;
    // they are shown in the total expenses but not distributed silently.
    final netProfit=globalNetProfit(salesTotals['total'] as num,costSold,legacyExpenses);
    final salesFinancialIntegrityOk=saleRowsFinancialIntegrityAllowed(
      sales.map((s)=>s['kg'] as num).toList(),
      sales.map((s)=>s['price'] as num).toList(),
      sales.map((s)=>s['total'] as num).toList(),
      sales.map((s)=>s['paid'] as num).toList(),
      sales.map((s)=>s['kind'] as String).toList(),
      sales.map((s)=>(s['customer_id'] as int?)!=null).toList());
    final profitDataReliable=unallocatedKg<=0.0001&&allocationIntegrityOk&&financialIntegrityOk&&salesFinancialIntegrityOk;
    final finalProfit=globalProfitFinalAllowed(batches.length,remainingKg,unallocatedKg,allocationIntegrityOk&&financialIntegrityOk);
    return {'sales':salesTotals['total'] as num,'paid':salesTotals['paid'] as num,'weight':soldKg,'collections':collections,'debt':debtIntegrityOk?due-collections:0,'debtReliable':debtIntegrityOk?1:0,'purchaseCost':purchaseCost,'costPerKg':netKg>0?purchaseCost/netKg:0.0,'costOfSold':costSold,'inventoryCost':stockCost,'stockNetKg':netKg,'remainingKg':remainingKg,'expenses':expenseTotal,'expensesAllocated':legacyExpenses,'netProfit':realizedProfitOrZero(netProfit,profitDataReliable),'netProfitFinal':finalProfit&&profitDataReliable?1:0,'unallocatedSoldKg':unallocatedKg,'profitReliable':profitDataReliable?1:0,'profitFinal':finalProfit&&profitDataReliable?1:0,'allocationIntegrityOk':allocationIntegrityOk?1:0};
  }
  Future<List<Map<String,Object?>>> reservations() async => (await database).query('reservations',orderBy:'created DESC');
  Future<int> addReservation(String name,String phone,double kg,int price,int deposit,String note) async {
    if(name.trim().isEmpty || !kg.isFinite || kg<=0 || price<=0 || deposit<0) throw Exception('تحقق من اسم العميل والوزن والسعر والعربون');
    final total=(kg*price).round();
    if(deposit>total) throw Exception('العربون لا يمكن أن يتجاوز إجمالي الحجز');
    return (await database).insert('reservations',{'customer_name':name.trim(),'phone':phone.trim(),'kg':kg,'price':price,'total':total,'deposit':deposit,'status':'بانتظار وصول الكمية','note':note.trim(),'created':DateTime.now().toIso8601String()});
  }
  Future<void> updateReservationStatus(int id,String status) async => (await database).update('reservations',{'status':status},where:'id=?',whereArgs:[id]);
  Future<void> deleteReservation(int id) async => (await database).delete('reservations',where:'id=?',whereArgs:[id]);
  Future<void> deleteCollection(int customerId, int collectionId) async {
    final key='collection-delete:$collectionId';
    if (!_pendingWriteKeys.add(key)) throw Exception('عملية حذف التحصيل قيد التنفيذ بالفعل؛ انتظر حتى تكتمل.');
    try {
      final db = await database;
      await db.transaction((txn) async {
        final rows = await txn.query('collections',where:'id=? AND customer_id=?',whereArgs:[collectionId,customerId],limit:1);
        if (rows.isEmpty) throw Exception('التحصيل غير موجود في حساب هذا العميل');
        final amount = rows.first['amount'] as num;
        if (!amount.isFinite || amount <= 0) throw Exception('بيانات التحصيل غير سليمة؛ لا يمكن حذفه');
        // Refuse receipt deletion while the customer's full ledger is corrupt.
        final customerSales = await txn.query('sales',where:'customer_id=?',whereArgs:[customerId]);
        final customerCollections = await txn.query('collections',where:'customer_id=?',whereArgs:[customerId]);
        final invoiceTotals = customerSales.map((row) => row['total'] as num).toList();
        final invoicePaid = customerSales.map((row) => row['paid'] as num).toList();
        final collectionAmounts = customerCollections.map((row) => row['amount'] as num).toList();
        if (!customerCollectionLedgerIntegrityAllowed(invoiceTotals,invoicePaid,collectionAmounts)) {
          throw Exception('لا يمكن حذف التحصيل؛ كشف حساب العميل يحتوي بيانات غير سليمة. راجع السجل أولاً.');
        }
        await txn.delete('collections',where:'id=? AND customer_id=?',whereArgs:[collectionId,customerId]);
      });
    } finally {
      _pendingWriteKeys.remove(key);
    }
  }
  Future<Map<String,num>> customerTotals(int id) async {
    final db = await database;
    // Validate the complete customer ledger before showing a balance; never
    // silently display a negative debt caused by broken/duplicate receipts.
    final customerSales = await db.query('sales',where:'customer_id=?',whereArgs:[id]);
    final customerCollections = await db.query('collections',where:'customer_id=?',whereArgs:[id]);
    final invoiceTotals = customerSales.map((row) => row['total'] as num).toList();
    final invoicePaid = customerSales.map((row) => row['paid'] as num).toList();
    final collectionAmounts = customerCollections.map((row) => row['amount'] as num).toList();
    if (!customerCollectionLedgerIntegrityAllowed(invoiceTotals,invoicePaid,collectionAmounts)) {
      throw Exception('كشف حساب العميل غير متوازن؛ راجع الفواتير والتحصيلات قبل اعتماد الرصيد.');
    }
    final total = customerSales.fold<num>(0,(sum,row) => sum+(row['total'] as num));
    final paid = customerSales.fold<num>(0,(sum,row) => sum+(row['paid'] as num));
    final collected = customerCollections.fold<num>(0,(sum,row) => sum+(row['amount'] as num));
    return {'sales':total,'paid':paid+collected,'debt':total-paid-collected};
  }
  Future<List<Map<String,Object?>>> salesForCustomer(int id) async => (await database).query('sales', where:'customer_id=?', whereArgs:[id], orderBy:'created DESC');
  Future<Map<String,Object?>?> customerById(int? id) async { if (id == null) return null; final rows = await (await database).query('customers', where:'id=?', whereArgs:[id], limit:1); return rows.isEmpty ? null : rows.first; }
  Future<List<Map<String,Object?>>> collectionsForCustomer(int id) async => (await database).query('collections', where:'customer_id=?', whereArgs:[id], orderBy:'created DESC');
  Future<String> setting(String key, String fallback) async {
    final result = await (await database).query('settings', where:'key=?', whereArgs:[key]);
    return result.isEmpty ? fallback : result.first['value'] as String;
  }
  Future<void> setSetting(String key, String value) async => (await database).insert('settings', {'key':key,'value':value}, conflictAlgorithm: ConflictAlgorithm.replace);
  Future<List<Map<String,Object?>>> privateBatches() async => (await database).query('private_batches', orderBy: 'created DESC');
  Future<List<Map<String,Object?>>> expenses() async => (await database).query('expenses', orderBy: 'created DESC');
  Future<int> addExpense(int amount, String note) async {
    if (amount <= 0) throw Exception('أدخل مبلغ مصروف صحيح');
    if (note.trim().isEmpty) throw Exception('اكتب بيان المصروف حتى يسهل مراجعته');
    return _guardedWrite('general-expense:add', () => (database).then((db) => db.insert('expenses', {'amount':amount,'note':note.trim(),'created':DateTime.now().toIso8601String()})));
  }
  Future<int> updateExpense(int id, int amount, String note) async {
    if (amount <= 0) throw Exception('أدخل مبلغ مصروف صحيح');
    if (note.trim().isEmpty) throw Exception('اكتب بيان المصروف حتى يسهل مراجعته');
    return _guardedWrite('general-expense:$id', () async {
      final db = await database;
      return db.transaction((txn) async {
        final rows = await txn.query('expenses', where:'id=?', whereArgs:[id], limit:1);
        if (rows.isEmpty) throw Exception('المصروف غير موجود');
        return txn.update('expenses', {'amount':amount,'note':note.trim()}, where:'id=?', whereArgs:[id]);
      });
    });
  }
  Future<int> deleteExpense(int id) async =>
      _guardedWrite('general-expense:$id', () async {
        final db = await database;
        return db.transaction((txn) async {
          final rows = await txn.query('expenses', where:'id=?', whereArgs:[id], limit:1);
          if (rows.isEmpty) throw Exception('المصروف غير موجود');
          return txn.delete('expenses', where:'id=?', whereArgs:[id]);
        });
      });
  Future<int> updateBatchExpense(int expenseId,int amount,String note) async {
    if(amount<=0)throw Exception('أدخل مبلغ مصروف صحيح');
    if(note.trim().isEmpty)throw Exception('اكتب بيان المصروف');
    final db=await database;
    final initialRows=await db.query('batch_expenses',where:'id=?',whereArgs:[expenseId],limit:1);
    if(initialRows.isEmpty)throw Exception('المصروف غير موجود');
    final batchId=initialRows.first['batch_id'] as int;
    return _guardedWrite('batch-expense-batch:$batchId', () => db.transaction((txn)async{
      final rows=await txn.query('batch_expenses',where:'id=?',whereArgs:[expenseId],limit:1);
      if(rows.isEmpty)throw Exception('المصروف غير موجود');
      final old=rows.first;
      final sold=(await txn.rawQuery('SELECT COALESCE(SUM(kg),0) kg FROM sale_batch_allocations WHERE batch_id=?',[batchId])).first['kg'] as num;
      if(amount!=(old['amount'] as num) && !batchExpenseFinancialEditAllowed(sold)) {
        throw Exception('لا يمكن تعديل مبلغ مصروف الدفعة بعد تسجيل مبيعات عليها؛ يمكنك تعديل البيان فقط.');
      }
      return txn.update('batch_expenses',{'amount':amount,'note':note.trim()},where:'id=?',whereArgs:[expenseId]);
    }));
  }
  Future<int> deleteBatchExpense(int expenseId) async {
    final db=await database;
    final initialRows=await db.query('batch_expenses',where:'id=?',whereArgs:[expenseId],limit:1);
    if(initialRows.isEmpty)return 0;
    final batchId=initialRows.first['batch_id'] as int;
    return _guardedWrite('batch-expense-batch:$batchId', () => db.transaction((txn)async{
      final rows=await txn.query('batch_expenses',where:'id=?',whereArgs:[expenseId],limit:1);
      if(rows.isEmpty)return 0;
      final sold=(await txn.rawQuery('SELECT COALESCE(SUM(kg),0) kg FROM sale_batch_allocations WHERE batch_id=?',[batchId])).first['kg'] as num;
      if(!batchExpenseFinancialEditAllowed(sold))throw Exception('لا يمكن حذف مصروف الدفعة بعد تسجيل مبيعات عليها؛ حتى لا تتغير الأرباح السابقة.');
      return txn.delete('batch_expenses',where:'id=?',whereArgs:[expenseId]);
    }));
  }
  Future<int> addBatchExpense(int batchId,int amount,String note) async {
    if(amount<=0)throw Exception('أدخل مبلغ مصروف صحيح');
    if(note.trim().isEmpty)throw Exception('اكتب بيان المصروف');
    final db=await database;
    return _guardedWrite('batch-expense-batch:$batchId', () => db.transaction((txn)async{
      final batch=await txn.query('private_batches',where:'id=?',whereArgs:[batchId],limit:1);
      if(batch.isEmpty)throw Exception('دفعة الشراء غير موجودة');
      final sold=(await txn.rawQuery('SELECT COALESCE(SUM(kg),0) kg FROM sale_batch_allocations WHERE batch_id=?',[batchId])).first['kg'] as num;
      if(!batchExpenseFinancialEditAllowed(sold))throw Exception('لا يمكن إضافة مصروف للدفعة بعد تسجيل مبيعات عليها؛ حتى لا تتغير الأرباح السابقة.');
      return txn.insert('batch_expenses',{'batch_id':batchId,'amount':amount,'note':note.trim(),'created':DateTime.now().toIso8601String()});
    }));
  }
  Future<int> addPrivateBatch(String name, double grossKg, int purchasePrice, double netKg, String note, {int batchExpense=0, String expenseNote='مصاريف شراء'}) async {
    if (!grossKg.isFinite || grossKg <= 0 || purchasePrice <= 0 || !netKg.isFinite || netKg <= 0 || netKg > grossKg || batchExpense < 0) throw Exception('تحقق من الوزن الإجمالي والصافي وسعر الشراء والمصروف');
    final db=await database;
    final purchaseGuardKey='purchase:${name.trim()}:${grossKg.toStringAsFixed(6)}:$purchasePrice:${netKg.toStringAsFixed(6)}:${note.trim()}:$batchExpense:$expenseNote';
    return _guardedWrite(purchaseGuardKey, () => db.transaction((txn)async{
      final id=await txn.insert('private_batches', {'name':name.trim().isEmpty?'دفعة جديدة':name.trim(),'gross_kg':grossKg,'purchase_price':purchasePrice,'total_cost':(grossKg*purchasePrice).round(),'net_kg':netKg,'created':DateTime.now().toIso8601String(),'note':note.trim()});
      if(batchExpense>0) await txn.insert('batch_expenses',{'batch_id':id,'amount':batchExpense,'note':expenseNote.trim().isEmpty?'مصاريف شراء':expenseNote.trim(),'created':DateTime.now().toIso8601String()});
      return id;
    }));
  }
  // FIFO batch statement: calculates allocation of historical sales without modifying saved data.
  Future<Map<String,Object?>> privateBatchStatement(int batchId) async {
    final db=await database;
    final batchRows=await db.query('private_batches',where:'id=?',whereArgs:[batchId],limit:1);
    if(batchRows.isEmpty)throw Exception('عملية الشراء غير موجودة');
    final batch=batchRows.first;
    final netKg=(batch['net_kg'] as num).toDouble();
    final baseCost=(batch['total_cost'] as num).toDouble();
    final expenseRows=await db.query('batch_expenses',where:'batch_id=?',whereArgs:[batchId]);
    final expenseTotal=expenseRows.fold<num>(0,(sum,e)=>sum+(e['amount'] as num)).toDouble();
    final capital=baseCost+expenseTotal;
    final financialInputsOk=batchFinancialInputsAllowed(batch['gross_kg'] as num,netKg,batch['purchase_price'] as num,baseCost,expenseRows.map((e)=>e['amount'] as num).toList());
    final unitCost=batchUnitCost(baseCost,expenseTotal,netKg);
    final allocationRows=await db.query('sale_batch_allocations',where:'batch_id=?',whereArgs:[batchId]);
    final salesRows=await db.query('sales',orderBy:'created ASC,id ASC');
    double soldKg=0,revenue=0;
    var revenueShareIntegrityOk=true;
    final allocatedSales=<Map<String,Object?>>[];
    for(final allocation in allocationRows){
      final saleId=allocation['sale_id'];
      final saleRows=salesRows.where((sale)=>sale['id']==saleId);
      if(saleRows.isEmpty)continue;
      final sale=saleRows.first;
      final kg=(allocation['kg'] as num).toDouble();
      final saleKg=(sale['kg'] as num).toDouble();
      final saleTotal=(sale['total'] as num).toDouble();
      if(!allocationRevenueShareAllowed(saleTotal,saleKg,kg)){
        revenueShareIntegrityOk=false;
        continue;
      }
      final allocatedRevenue=allocationRevenueShare(saleTotal,saleKg,kg);
      soldKg+=kg;revenue+=allocatedRevenue;
      allocatedSales.add({'saleId':saleId,'invoice':sale['invoice'],'created':sale['created'],'kg':kg,'revenue':allocatedRevenue,'paidShare':(sale['paid'] as num)*(kg/saleKg),'unitPrice':sale['price']});
    }
    final remainingKg=(netKg-soldKg).clamp(0.0,netKg);
    final costOfSold=soldKg*unitCost;
    final migrationUnallocated=double.tryParse(await setting('legacy_unallocated_sales_kg','0'))??0.0;
    final allSalesKg=(await db.rawQuery('SELECT COALESCE(SUM(kg),0) kg FROM sales')).first['kg'] as num;
    final allAllocatedKg=(await db.rawQuery('SELECT COALESCE(SUM(kg),0) kg FROM sale_batch_allocations')).first['kg'] as num;
    final unallocatedSalesKg=unallocatedSaleKg(allSalesKg,allAllocatedKg,migrationUnallocated);
    final saleAllocatedTotals=<int,double>{};
    for(final a in await db.query('sale_batch_allocations')) {
      final sid=a['sale_id'] as int;
      saleAllocatedTotals[sid]=(saleAllocatedTotals[sid]??0.0)+(a['kg'] as num).toDouble();
    }
    final invoiceIntegrity=salesRows.every((sale) => !saleAllocationMismatch((sale['kg'] as num),saleAllocatedTotals[sale['id'] as int]??0));
    final allBatchRows=await db.query('private_batches');
    final batchAllocatedTotals=<int,double>{};
    for(final a in await db.query('sale_batch_allocations')) {
      final bid=a['batch_id'] as int;
      batchAllocatedTotals[bid]=(batchAllocatedTotals[bid]??0.0)+(a['kg'] as num).toDouble();
    }
    final batchIntegrity=allBatchRows.every((b)=>!batchAllocationOverage(batchAllocatedTotals[b['id'] as int]??0,b['net_kg'] as num));
    final allocationRowsAll=await db.query('sale_batch_allocations');
    final allocationReferencesOk=allocationRowsAll.every((a)=>allocationRowValid(a['kg'] as num)&&salesRows.any((sale)=>sale['id']==a['sale_id'])&&allBatchRows.any((b)=>b['id']==a['batch_id']));
    final allocationIntegrityOk=invoiceIntegrity&&batchIntegrity&&allocationReferencesOk;
    // Batch profit must not trust allocations if any source invoice has corrupt financial values.
    final salesFinancialIntegrityOk=saleRowsFinancialIntegrityAllowed(
      salesRows.map((s)=>s['kg'] as num).toList(),
      salesRows.map((s)=>s['price'] as num).toList(),
      salesRows.map((s)=>s['total'] as num).toList(),
      salesRows.map((s)=>s['paid'] as num).toList(),
      salesRows.map((s)=>s['kind'] as String).toList(),
      salesRows.map((s)=>(s['customer_id'] as int?)!=null).toList());
    final profit=batchNetProfit(revenue,soldKg,unitCost);
    final profitReliable=financialInputsOk&&revenueShareIntegrityOk&&salesFinancialIntegrityOk&&batchStatementIntegrityAllowed(netKg,baseCost,expenseTotal,soldKg,revenue,unallocatedSalesKg,allocationIntegrityOk);
    final profitFinal=profitReliable&&remainingKg<=0.0001;
    return {'batch':batch,'netKg':netKg,'cost':baseCost,'unitCost':unitCost,'batchExpenses':expenseTotal,'capital':capital,'soldKg':soldKg,'remainingKg':remainingKg,'revenue':revenue,'costOfSold':costOfSold,'expenseShare':expenseTotal*(soldKg/(netKg==0?1:netKg)),'profit':realizedProfitOrZero(profit,profitReliable),'profitReliable':profitReliable,'profitFinal':profitFinal,'allocationIntegrityOk':allocationIntegrityOk,'expenseTotal':expenseTotal,'unallocatedSoldKg':unallocatedSalesKg,'allocations':allocatedSales,'expenseRows':expenseRows};
  }
  Future<void> updatePrivateBatch(int id,String name,double grossKg,int purchasePrice,double netKg,String note) async {
    if(!grossKg.isFinite || grossKg<=0 || purchasePrice<=0 || !netKg.isFinite || netKg<=0 || netKg>grossKg) throw Exception('تحقق من الوزن الإجمالي والصافي وسعر الشراء');
    final db=await database;
    // Validate and update within one transaction so stock cannot change between check and write.
    await db.transaction((txn) async {
      final oldRows=await txn.query('private_batches',where:'id=?',whereArgs:[id],limit:1);
      if(oldRows.isEmpty) throw Exception('عملية الشراء غير موجودة');
      final old=oldRows.first;
      final soldForBatch=(await txn.rawQuery('SELECT COALESCE(SUM(kg),0) kg FROM sale_batch_allocations WHERE batch_id=?',[id])).first['kg'] as num;
      if(netKg+0.0001<soldForBatch) throw Exception('لا يمكن تعديل الشراء: الصافي أقل من الوزن المباع من هذه الدفعة.');
      if(!batchFinancialEditAllowed(soldForBatch,old['gross_kg'] as num,old['purchase_price'] as num,old['net_kg'] as num,grossKg,purchasePrice,netKg)) throw Exception('لا يمكن تعديل الوزن أو سعر الشراء بعد تسجيل مبيعات على الدفعة؛ يمكنك تعديل الملاحظة فقط حتى لا تتغير الأرباح السابقة.');
      await txn.update('private_batches',{'name':name.trim().isEmpty?'دفعة $id':name.trim(),'gross_kg':grossKg,'purchase_price':purchasePrice,'total_cost':(grossKg*purchasePrice).round(),'net_kg':netKg,'note':note.trim()},where:'id=?',whereArgs:[id]);
    });
  }
  Future<void> deletePrivateBatch(int id) async {
    final db=await database;
    // Protect stock validation and removal as one atomic operation.
    await db.transaction((txn) async {
      final oldRows=await txn.query('private_batches',where:'id=?',whereArgs:[id],limit:1);
      if(oldRows.isEmpty) throw Exception('عملية الشراء غير موجودة');
      final allocated=(await txn.rawQuery('SELECT COALESCE(SUM(kg),0) kg FROM sale_batch_allocations WHERE batch_id=?',[id])).first['kg'] as num;
      if(allocated>0.0001) throw Exception('لا يمكن حذف دفعة مرتبطة بمبيعات. احذف أو عدّل الفواتير المرتبطة أولاً.');
      await txn.delete('batch_expenses',where:'batch_id=?',whereArgs:[id]);
      await txn.delete('private_batches',where:'id=?',whereArgs:[id]);
    });
  }
  Future<void> deleteSale(int id) async {
    final db = await database;
    await db.transaction((txn) async {
      final rows=await txn.query('sales',where:'id=?',whereArgs:[id],limit:1);
      if(rows.isEmpty) throw Exception('الفاتورة غير موجودة');
      final sale=rows.first;
      final cid=sale['customer_id'];
      if(cid!=null){
        final customerSales=await txn.query('sales',where:'customer_id=?',whereArgs:[cid]);
        final customerReceipts=await txn.query('collections',where:'customer_id=?',whereArgs:[cid]);
        final remaining=customerSales.fold<num>(0,(sum,row)=>sum+(row['total'] as num)-(row['paid'] as num));
        final collected=customerReceipts.fold<num>(0,(sum,row)=>sum+(row['amount'] as num));
        final saleOutstanding=(sale['total'] as num)-(sale['paid'] as num);
        final customerLedgerValid=customerSaleDeletionLedgerIntegrityAllowed(
          customerSales.map((row)=>row['kg'] as num).toList(),
          customerSales.map((row)=>row['price'] as num).toList(),
          customerSales.map((row)=>row['total'] as num).toList(),
          customerSales.map((row)=>row['paid'] as num).toList(),
          customerSales.map((row)=>row['kind'] as String).toList(),
          customerSales.map((row)=>(row['customer_id'] as int?)!=null).toList(),
          customerReceipts.map((row)=>row['amount'] as num).toList());
        if(!customerLedgerValid) throw Exception('لا يمكن حذف الفاتورة؛ كشف حساب العميل يحتوي بيانات مالية غير سليمة. راجع الفواتير والتحصيلات أولاً.');
        if(!invoiceDeletionAllowed(remaining,saleOutstanding,collected)) throw Exception('لا يمكن حذف الفاتورة؛ توجد تحصيلات لا يمكن ربطها بعد الحذف.');
      }
      final allocationRows=await txn.query('sale_batch_allocations',where:'sale_id=?',whereArgs:[id]);
      final allocatedKg=allocationRows.fold<num>(0,(sum,row)=>sum+(row['kg'] as num));
      final validRows=allocationRows.every((row)=>allocationRowValid(row['kg'] as num));
      final batchIds=allocationRows.map((row)=>row['batch_id'] as int).toSet();
      final existingBatches=await txn.query('private_batches',where:'id IN (${batchIds.isEmpty ? -1 : batchIds.join(',')})');
      final validBatchReferences=existingBatches.length==batchIds.length;
      if(!saleDeletionAllocationIntegrityOk(sale['kg'] as num,allocatedKg,validRows,validBatchReferences)) {
        throw Exception('لا يمكن حذف الفاتورة بسبب خلل في توزيع وزنها على دفعات المخزون؛ أصلح التوزيع أولاً حتى لا يتضرر المخزون.');
      }
      await txn.delete('sale_batch_allocations',where:'sale_id=?',whereArgs:[id]);
      await txn.delete('sales',where:'id=?',whereArgs:[id]);
    });
  }
}
void showMessage(BuildContext context, String text) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content:Text(text)));

class AppShell extends StatefulWidget {
  const AppShell({super.key, required this.isDark, required this.onToggleTheme});
  final bool isDark;
  final VoidCallback onToggleTheme;
  @override State<AppShell> createState() => _AppShellState();
}
class _AppShellState extends State<AppShell> {
  int selected = 0, revision = 0;
  void refreshAll() => setState(() => revision++);
  @override
  Widget build(BuildContext context) {
    final pages = [
      BatchSwipeHome(key:ValueKey('batch-home-$revision'),onTab:(v)=>setState(()=>selected=v)),
      InvoicePage(key:ValueKey('invoice$revision')),
      CustomersPage(key:ValueKey('customers$revision')),
      ReportsPage(key:ValueKey('reports$revision')),
    ];
    return WillPopScope(
      onWillPop: () async {
        if (selected != 0) {
          setState(() => selected = 0);
          return false;
        }
        return true;
      },
      child: Scaffold(
        appBar: AppBar(title:Text(const ['الرئيسية','الفواتير','العملاء','التقارير'][selected]),actions:[
          IconButton(tooltip:widget.isDark?'تفعيل الوضع النهاري':'تفعيل الوضع الليلي',icon:Icon(widget.isDark?Icons.light_mode:Icons.dark_mode),onPressed:widget.onToggleTheme),
          IconButton(icon:const Icon(Icons.settings),onPressed:()async{await Navigator.push(context,MaterialPageRoute(builder:(_)=>const SettingsPage()));if(mounted)refreshAll();})
        ]),
        body:SafeArea(top:false,child:pages[selected]),
        bottomNavigationBar:SafeArea(top:false,child:NavigationBar(selectedIndex:selected,onDestinationSelected:(v)=>setState(()=>selected=v),backgroundColor:widget.isDark?panel:Colors.white,indicatorColor:gold.withValues(alpha:0.18),destinations:const [
          NavigationDestination(icon:Icon(Icons.home),label:'الرئيسية'),
          NavigationDestination(icon:Icon(Icons.receipt_long),label:'فواتير'),
          NavigationDestination(icon:Icon(Icons.people),label:'عملاء'),
          NavigationDestination(icon:Icon(Icons.bar_chart),label:'تقارير'),
        ])),
      ),
    );
  }
}

class BatchSwipeHome extends StatefulWidget {
  const BatchSwipeHome({super.key,required this.onTab});
  final ValueChanged<int> onTab;
  @override State<BatchSwipeHome> createState()=>_BatchSwipeHomeState();
}
class _BatchSwipeHomeState extends State<BatchSwipeHome> {
  late Future<List<Map<String,Object?>>> batches;
  final PageController controller=PageController();
  int page=0;
  @override void initState(){super.initState();batches=DB.instance.batchStocks();}
  @override void dispose(){controller.dispose();super.dispose();}
  @override Widget build(BuildContext context)=>FutureBuilder<List<Map<String,Object?>>>(
    future:batches,builder:(context,s){
      if(s.hasError)return Center(child:Text('تعذر تحميل الدفعات: ${s.error}'));
      if(!s.hasData)return const Center(child:CircularProgressIndicator());
      final rows=s.data!;
      return Column(children:[
        Expanded(child:PageView(controller:controller,onPageChanged:(v)=>setState(()=>page=v),children:[
          Dashboard(onTab:widget.onTab),
          ...rows.map((batch)=>BatchDashboardPage(batch:batch)),
        ])),
        if(rows.isNotEmpty)Padding(padding:const EdgeInsets.fromLTRB(12,2,12,6),child:Row(mainAxisAlignment:MainAxisAlignment.center,children:[
          Icon(Icons.swipe,color:Theme.of(context).colorScheme.onSurfaceVariant,size:17),const SizedBox(width:7),
          Text(page==0?'اسحب يميناً ويساراً للتنقل بين الدفعات':'${batchName(rows[page-1])} • ${page} من ${rows.length}',style:TextStyle(fontSize:12,color:Theme.of(context).colorScheme.onSurfaceVariant,fontWeight:FontWeight.w700)),
          const SizedBox(width:8),
          IconButton(visualDensity:VisualDensity.compact,onPressed:page>0?()=>controller.previousPage(duration:const Duration(milliseconds:250),curve:Curves.easeOut):null,icon:const Icon(Icons.chevron_right)),
          IconButton(visualDensity:VisualDensity.compact,onPressed:page<rows.length?()=>controller.nextPage(duration:const Duration(milliseconds:250),curve:Curves.easeOut):null,icon:const Icon(Icons.chevron_left)),
        ])),
      ]);
    });
}
String batchName(Map<String,Object?> b)=>((b['name'] as String?)?.trim().isNotEmpty==true)?b['name'].toString():'الدفعة رقم ${b['id']}';

class BatchDashboardPage extends StatefulWidget {
  const BatchDashboardPage({super.key,required this.batch});
  final Map<String,Object?> batch;
  @override State<BatchDashboardPage> createState()=>_BatchDashboardPageState();
}
class _BatchDashboardPageState extends State<BatchDashboardPage> {
  late Future<Map<String,Object?>> data;
  @override void initState(){super.initState();data=DB.instance.privateBatchStatement(widget.batch['id'] as int);}
  Widget metric(String label,String value,IconData icon,Color color)=>Container(
    decoration:BoxDecoration(color:Theme.of(context).cardTheme.color,borderRadius:BorderRadius.circular(18),border:Border.all(color:Theme.of(context).brightness==Brightness.dark?const Color(0xFF26394B):const Color(0xFFE5ECF2))),
    padding:const EdgeInsets.all(13),
    child:Column(crossAxisAlignment:CrossAxisAlignment.start,mainAxisAlignment:MainAxisAlignment.center,children:[
      Container(width:36,height:36,decoration:BoxDecoration(color:color.withValues(alpha:.12),borderRadius:BorderRadius.circular(11)),child:Icon(icon,color:color)),
      const SizedBox(height:10),Text(label,style:TextStyle(fontSize:12,color:Theme.of(context).colorScheme.onSurfaceVariant,fontWeight:FontWeight.w600),maxLines:2),
      const SizedBox(height:6),Text(value,style:TextStyle(fontSize:17,color:color,fontWeight:FontWeight.w900),maxLines:1,overflow:TextOverflow.ellipsis),
    ]),
  );
  @override Widget build(BuildContext context)=>FutureBuilder<Map<String,Object?>>(future:data,builder:(context,s){
    if(s.hasError)return Center(child:Text('تعذر تحميل حساب الدفعة: ${s.error}'));
    if(!s.hasData)return const Center(child:CircularProgressIndicator());
    final d=s.data!,name=batchName(widget.batch),remaining=d['remainingKg'] as num,sold=d['soldKg'] as num;
    final paid=(d['allocations'] as List).fold<num>(0,(sum,row)=>sum+(row['paidShare'] as num));
    final reliable=d['profitReliable']==true;
    return ListView(padding:const EdgeInsets.fromLTRB(16,12,16,24),children:[
      Container(padding:const EdgeInsets.all(18),decoration:BoxDecoration(gradient:const LinearGradient(begin:Alignment.topRight,end:Alignment.bottomLeft,colors:[Color(0xFF18334D),Color(0xFF245C7C)]),borderRadius:BorderRadius.circular(22)),child:Row(children:[
        const Icon(Icons.inventory_2_outlined,color:gold,size:36),const SizedBox(width:12),
        Expanded(child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
          Text(name,style:const TextStyle(color:Colors.white,fontSize:21,fontWeight:FontWeight.w900)),
          const SizedBox(height:4),Text('حساب مستقل لهذه الدفعة فقط',style:TextStyle(color:Colors.white.withValues(alpha:.78),fontSize:12)),
        ])),
      ])),
      Padding(padding:const EdgeInsets.fromLTRB(2,20,2,10),child:Text('ملخص حساب الدفعة',style:Theme.of(context).textTheme.titleLarge?.copyWith(fontWeight:FontWeight.w800))),
      GridView.count(shrinkWrap:true,physics:const NeverScrollableScrollPhysics(),crossAxisCount:2,mainAxisSpacing:10,crossAxisSpacing:10,childAspectRatio:1.12,children:[
        metric('إجمالي المبيعات',money(d['revenue'] as num),Icons.point_of_sale,const Color(0xFF2875A8)),
        metric('المبالغ المحصلة',money(paid),Icons.payments_outlined,const Color(0xFF28A6A0)),
        metric('الرصيد المستحق',money((d['revenue'] as num)-paid),Icons.account_balance_wallet_outlined,const Color(0xFFE39A38)),
        metric('الوزن المباع','${sold.toStringAsFixed(3)} كجم',Icons.scale_outlined,const Color(0xFF607D8B)),
        metric('المخزون المتبقي','${remaining.toStringAsFixed(3)} كجم',Icons.inventory_2_outlined,const Color(0xFF28A6A0)),
        metric('تكلفة الدفعة',money(d['capital'] as num),Icons.account_balance_wallet_outlined,const Color(0xFFE39A38)),
        metric('مصروفات الدفعة',money(d['expenseTotal'] as num),Icons.receipt_long,const Color(0xFF9B79C7)),
        metric('الربح المحقق',reliable?money(d['profit'] as num):'غير موثوق',Icons.trending_up,const Color(0xFF29936B)),
      ]),
      if(!reliable)Card(color:Colors.orange.withValues(alpha:.12),child:const Padding(padding:EdgeInsets.all(12),child:Text('تنبيه محاسبي: تعذر اعتماد ربح هذه الدفعة بسبب بيانات أو توزيع مخزون يحتاج إلى مراجعة.',style:TextStyle(color:Colors.orange,fontWeight:FontWeight.bold)))),
      const SizedBox(height:14),
      FilledButton.icon(onPressed:remaining<=0.0001?null:()=>newSale(context,initialBatchId:widget.batch['id'] as int,onlySelectedBatch:true).then((_){if(mounted)setState(()=>data=DB.instance.privateBatchStatement(widget.batch['id'] as int));}),icon:const Icon(Icons.add_shopping_cart),label:Text(remaining<=0.0001?'اكتمل مخزون هذه الدفعة':'بيع جديد من هذه الدفعة')),
      const SizedBox(height:8),
      OutlinedButton.icon(onPressed:()=>Navigator.push(context,MaterialPageRoute(builder:(_)=>InvoicePage(batchId:widget.batch['id'] as int))),icon:const Icon(Icons.receipt_long),label:const Text('فواتير هذه الدفعة فقط')),
    ]);
  });
}

class Dashboard extends StatefulWidget {
  const Dashboard({super.key,required this.onTab});
  final ValueChanged<int> onTab;
  @override State<Dashboard> createState()=>_DashboardState();
}
class _DashboardState extends State<Dashboard> {
  late Future<Map<String,num>> data;
  @override void initState(){super.initState();data=DB.instance.totals();}
  Widget sectionTitle(String title,String subtitle,IconData icon)=>Padding(
    padding:const EdgeInsets.fromLTRB(2,20,2,10),
    child:Row(children:[
      Container(width:40,height:40,decoration:BoxDecoration(color:const Color(0xFF2875A8).withValues(alpha:0.10),borderRadius:BorderRadius.circular(13)),child:Icon(icon,color:const Color(0xFF2875A8))),
      const SizedBox(width:11),
      Expanded(child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
        Text(title,style:const TextStyle(fontSize:17,fontWeight:FontWeight.w800)),
        Text(subtitle,style:TextStyle(fontSize:11,color:Theme.of(context).colorScheme.onSurfaceVariant)),
      ])),
    ]),
  );
  Widget metric(String label,String value,IconData icon,{Color accent=const Color(0xFF2875A8)})=>Container(
    decoration:BoxDecoration(color:Theme.of(context).cardTheme.color,borderRadius:BorderRadius.circular(18),border:Border.all(color:Theme.of(context).brightness==Brightness.dark?const Color(0xFF26394B):const Color(0xFFE5ECF2))),
    child:Padding(padding:const EdgeInsets.all(12),child:Column(crossAxisAlignment:CrossAxisAlignment.start,mainAxisAlignment:MainAxisAlignment.center,children:[
      Row(children:[Container(width:34,height:34,decoration:BoxDecoration(color:accent.withValues(alpha:0.12),borderRadius:BorderRadius.circular(10)),child:Icon(icon,color:accent,size:18)),const Spacer()]),
      const SizedBox(height:9),Text(label,style:TextStyle(fontSize:12,color:Theme.of(context).colorScheme.onSurfaceVariant,fontWeight:FontWeight.w600),maxLines:2,overflow:TextOverflow.ellipsis),
      const SizedBox(height:7),SizedBox(width:double.infinity,child:Text(value,textAlign:TextAlign.end,maxLines:1,overflow:TextOverflow.ellipsis,style:TextStyle(fontSize:17,color:accent,fontWeight:FontWeight.w800))),
    ])),
  );
  Widget actionTile(String title,String subtitle,IconData icon,VoidCallback onTap,{bool primary=false})=>Material(
    color:Theme.of(context).cardTheme.color,borderRadius:BorderRadius.circular(17),
    child:InkWell(onTap:onTap,borderRadius:BorderRadius.circular(17),child:Container(
      padding:const EdgeInsets.all(12),decoration:BoxDecoration(borderRadius:BorderRadius.circular(17),border:Border.all(color:Theme.of(context).brightness==Brightness.dark?const Color(0xFF26394B):const Color(0xFFE5ECF2))),
      child:Column(crossAxisAlignment:CrossAxisAlignment.start,mainAxisAlignment:MainAxisAlignment.center,children:[
        Container(width:38,height:38,decoration:BoxDecoration(color:(primary?const Color(0xFF2875A8):const Color(0xFF28A6A0)).withValues(alpha:0.12),borderRadius:BorderRadius.circular(11)),child:Icon(icon,color:primary?const Color(0xFF2875A8):const Color(0xFF28A6A0))),
        const SizedBox(height:10),Text(title,style:const TextStyle(fontWeight:FontWeight.w800,fontSize:14),maxLines:1,overflow:TextOverflow.ellipsis),
        const SizedBox(height:4),Text(subtitle,style:TextStyle(fontSize:11,color:Theme.of(context).colorScheme.onSurfaceVariant),maxLines:2,overflow:TextOverflow.ellipsis),
      ]),
    )),
  );
  @override Widget build(BuildContext context)=>FutureBuilder<Map<String,num>>(future:data,builder:(context,s)=>ListView(padding:const EdgeInsets.fromLTRB(16,12,16,26),children:[
    Container(
      padding:const EdgeInsets.all(18),
      decoration:BoxDecoration(gradient:const LinearGradient(begin:Alignment.topRight,end:Alignment.bottomLeft,colors:[Color(0xFF18334D),Color(0xFF245C7C)]),borderRadius:BorderRadius.circular(22),boxShadow:[BoxShadow(color:const Color(0xFF18334D).withValues(alpha:0.13),blurRadius:16,offset:const Offset(0,6))]),
      child:Row(children:[
        Container(width:55,height:55,decoration:BoxDecoration(color:Colors.white.withValues(alpha:0.12),borderRadius:BorderRadius.circular(16)),child:const Icon(Icons.set_meal,color:Color(0xFFD7AF59),size:31)),
        const SizedBox(width:13),
        const Expanded(child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
          Text('تونة بلس',style:TextStyle(color:Colors.white,fontSize:23,fontWeight:FontWeight.w900)),
          SizedBox(height:5),Text('إدارة المبيعات والمخزون بكل سهولة',style:TextStyle(color:Colors.white70,fontSize:12)),
        ])),
        const Icon(Icons.waves,color:Color(0xFFD7AF59),size:25),
      ]),
    ),
    if(s.hasError)Padding(padding:const EdgeInsets.only(top:12),child:Text('تعذر تحميل البيانات: ${s.error}')),
    sectionTitle('ملخص الحسابات','مؤشرات المتجر في لمحة واحدة',Icons.analytics_outlined),
    GridView.count(shrinkWrap:true,physics:const NeverScrollableScrollPhysics(),crossAxisCount:2,mainAxisSpacing:10,crossAxisSpacing:10,childAspectRatio:1.02,children:[
      metric('إجمالي المبيعات',money(s.data?['sales']??0),Icons.point_of_sale,accent:const Color(0xFF2875A8)),
      metric('المبالغ المحصلة',money(s.data?['paid']??0),Icons.payments_outlined,accent:const Color(0xFF28A6A0)),
      metric((s.data?['debtReliable']??1)<=0?'المديونية غير موثوقة':'الرصيد المستحق',(s.data?['debtReliable']??1)<=0?'راجع التحصيلات':money(s.data?['debt']??0),Icons.account_balance_wallet_outlined,accent:const Color(0xFFE39A38)),
      metric('الوزن المباع','${(s.data?['weight']??0).toStringAsFixed(3)} كجم',Icons.scale_outlined,accent:const Color(0xFF607D8B)),
      metric((s.data?['profitReliable']??1)<=0?'الربح غير محسوب':((s.data?['profitFinal']??0)>0?'صافي الربح النهائي':'الربح المحقق'),money(s.data?['netProfit']??0),Icons.trending_up,accent:const Color(0xFF29936B)),
    ]),
    if((s.data?['unallocatedSoldKg']??0)>0.0001)Card(color:Colors.orange.withValues(alpha:0.12),child:Padding(padding:const EdgeInsets.all(12),child:Text('تنبيه محاسبي: يوجد وزن مبيعات غير موزع على المخزون مقدار ${(s.data?['unallocatedSoldKg']??0).toStringAsFixed(3)} كجم. راجع عمليات الشراء والمبيعات قبل اعتماد الربح.',style:const TextStyle(color:Colors.orange,fontWeight:FontWeight.bold)))),
    if((s.data?['debtReliable']??1)<=0)Card(color:Colors.orange.withValues(alpha:0.12),child:const Padding(padding:EdgeInsets.all(12),child:Text('تنبيه محاسبي: توجد تحصيلات غير مرتبطة بعميل صالح أو تتجاوز إجمالي المديونية. راجع سجل التحصيلات.',style:TextStyle(color:Colors.orange,fontWeight:FontWeight.bold)))),
    sectionTitle('العمليات السريعة','اختصارات للمهام الأكثر استخدامًا',Icons.bolt),
    GridView.count(shrinkWrap:true,physics:const NeverScrollableScrollPhysics(),crossAxisCount:2,mainAxisSpacing:10,crossAxisSpacing:10,childAspectRatio:1.08,children:[
      actionTile('بيع جديد','إنشاء فاتورة بيع',Icons.add_shopping_cart,()=>newSale(context).then((_)=>setState(()=>data=DB.instance.totals())),primary:true),
      actionTile('إضافة عميل','حفظ بيانات عميل',Icons.person_add_alt_1,()=>newCustomer(context).then((_)=>setState(()=>data=DB.instance.totals()))),
      actionTile('الحجوزات','الكميات القادمة',Icons.event_available,()=>Navigator.push(context,MaterialPageRoute(builder:(_)=>const ReservationsPage()))),
      actionTile('دفعات الشراء','التكاليف والجرد',Icons.inventory_2_outlined,()=>Navigator.push(context,MaterialPageRoute(builder:(_)=>const PrivateCostPage()))),
    ]),
    sectionTitle('أقسام التطبيق','السجلات والتقارير',Icons.dashboard_customize_outlined),
    Card(margin:EdgeInsets.zero,child:Column(children:[
      ListTile(contentPadding:const EdgeInsets.symmetric(horizontal:14,vertical:4),leading:const Icon(Icons.receipt_long,color:Color(0xFF2875A8)),title:const Text('الفواتير',style:TextStyle(fontWeight:FontWeight.w700)),subtitle:const Text('عرض وتعديل وطباعة فواتير البيع'),trailing:const Icon(Icons.chevron_left),onTap:()=>widget.onTab(1)),
      const Divider(height:1,indent:16,endIndent:16),
      ListTile(contentPadding:const EdgeInsets.symmetric(horizontal:14,vertical:4),leading:const Icon(Icons.people_alt_outlined,color:Color(0xFF28A6A0)),title:const Text('العملاء وكشوف الحساب',style:TextStyle(fontWeight:FontWeight.w700)),subtitle:const Text('الأرصدة والديون والتحصيلات'),trailing:const Icon(Icons.chevron_left),onTap:()=>widget.onTab(2)),
      const Divider(height:1,indent:16,endIndent:16),
      ListTile(contentPadding:const EdgeInsets.symmetric(horizontal:14,vertical:4),leading:const Icon(Icons.assessment_outlined,color:Color(0xFFE39A38)),title:const Text('التقارير',style:TextStyle(fontWeight:FontWeight.w700)),subtitle:const Text('ملخصات المبيعات والحسابات'),trailing:const Icon(Icons.chevron_left),onTap:()=>widget.onTab(3)),
    ])),
  ]));
}

Future<void> newCustomer(BuildContext context) async {
  final name=TextEditingController(),phone=TextEditingController(),note=TextEditingController();
  bool selectingContact=false;
  Future<void> chooseContact(BuildContext dialogContext,StateSetter setDialog) async {
    if(selectingContact)return;
    selectingContact=true;
    // Keep the user informed while the native permission prompt or contact query is running.
    bool loadingDialogOpen=false;
    try {
      // Use the contacts plugin's own permission request before querying its native API.
      // This keeps the permission flow aligned with the exact plugin that reads the address book.
      var contactPermission=await permissions.Permission.contacts.status;
      final pluginPermissionGranted=contactPermission.isGranted
          ? true
          : await FlutterContacts.requestPermission(readonly:true);
      // The contacts plugin is the API that actually reads the address book.
      // Avoid requiring a second permission-status query that may be stale on Android.
      if(!pluginPermissionGranted){
        if(dialogContext.mounted){
          if(contactPermission.isPermanentlyDenied){
            await showDialog<void>(context:dialogContext,builder:(permissionContext)=>AlertDialog(
              title:const Text('إذن جهات الاتصال مطلوب'),
              content:const Text('تم رفض الإذن نهائياً. افتح إعدادات التطبيق واسمح بالوصول إلى جهات الاتصال، ثم أعد المحاولة.'),
              actions:[TextButton(onPressed:()=>Navigator.pop(permissionContext),child:const Text('لاحقاً')),FilledButton(onPressed:()async{Navigator.pop(permissionContext);await permissions.openAppSettings();},child:const Text('فتح الإعدادات'))],
            ));
          }else{
            showMessage(dialogContext,'لم يتم منح إذن جهات الاتصال. يمكنك المحاولة مرة أخرى.');
          }
        }
        return;
      }
      if(!dialogContext.mounted)return;
      loadingDialogOpen=true;
      showDialog<void>(context:dialogContext,barrierDismissible:false,builder:(loadingContext)=>const AlertDialog(
        content:Row(mainAxisSize:MainAxisSize.min,children:[CircularProgressIndicator(),SizedBox(width:16),Flexible(child:Text('جارٍ تحميل جهات الاتصال...'))]),
      ));
      final contacts=_contactCache ?? await FlutterContacts.getContacts(withProperties:true);
      if(dialogContext.mounted&&loadingDialogOpen){Navigator.of(dialogContext,rootNavigator:true).pop();loadingDialogOpen=false;}
      if(!dialogContext.mounted)return;
      if(_contactCache==null){
        contacts.sort((a,b)=>a.displayName.toLowerCase().compareTo(b.displayName.toLowerCase()));
        _contactCache=contacts;
      }
      final searchController=TextEditingController();
      final selected=await showDialog<Contact>(
        context:dialogContext,
        builder:(pickContext)=>StatefulBuilder(builder:(pickContext,refreshPicker){
          final query=searchController.text.trim().toLowerCase();
          final filtered=contacts.where((contact){
            final numbers=contact.phones.map((p)=>p.number).join(' ');
            return contact.displayName.toLowerCase().contains(query)||numbers.toLowerCase().contains(query);
          }).toList();
          return AlertDialog(
            title:const Text('اختر من جهات الاتصال'),
            content:SizedBox(width:double.maxFinite,height:MediaQuery.of(pickContext).size.height*0.65,child:Column(children:[
              TextField(controller:searchController,decoration:const InputDecoration(prefixIcon:Icon(Icons.search),hintText:'بحث بالاسم أو رقم الهاتف'),onChanged:(_)=>refreshPicker((){})),
              const SizedBox(height:6),
              Expanded(child:filtered.isEmpty?const Center(child:Text('لا توجد نتائج')):ListView.builder(
                itemCount:filtered.length,
                itemBuilder:(context,index){
                  final contact=filtered[index];
                  final displayPhone=contact.phones.isEmpty?'':contact.phones.first.number;
                  return ListTile(leading:const Icon(Icons.person,color:gold),title:Text(contact.displayName.isEmpty?'بدون اسم':contact.displayName),subtitle:Text(displayPhone.isEmpty?'لا يوجد رقم هاتف':displayPhone),onTap:()=>Navigator.pop(pickContext,contact));
                })),
            ])),
            actions:[TextButton(onPressed:()=>Navigator.pop(pickContext),child:const Text('إغلاق'))],
          );
        }),
      );
      searchController.dispose();
      if(selected!=null){
        setDialog(()=>name.text=selected.displayName);
        if(selected.phones.isNotEmpty){
          String? chosen=selected.phones.first.number;
          if(selected.phones.length>1 && dialogContext.mounted){
            chosen=await showDialog<String>(
              context:dialogContext,
              builder:(phoneContext)=>AlertDialog(
                title:const Text('اختر رقم الهاتف'),
                content:SizedBox(height:MediaQuery.of(phoneContext).size.height*0.45,child:SingleChildScrollView(child:Column(mainAxisSize:MainAxisSize.min,children:selected.phones.map((p)=>ListTile(title:Text(p.number),subtitle:Text(p.label.name),onTap:()=>Navigator.pop(phoneContext,p.number))).toList()))),
                actions:[TextButton(onPressed:()=>Navigator.pop(phoneContext),child:const Text('إلغاء'))],
              ),
            );
          }
          if(chosen!=null)setDialog(()=>phone.text=chosen!);
        }
      }
    } catch(e){
      if(dialogContext.mounted&&loadingDialogOpen){Navigator.of(dialogContext,rootNavigator:true).pop();loadingDialogOpen=false;}
      if(dialogContext.mounted)showMessage(dialogContext,'تعذر فتح جهات الاتصال: $e');
    } finally {
      selectingContact=false;
      if(dialogContext.mounted)setDialog((){});
    }
  }
  await showDialog<void>(context:context,builder:(ctx)=>StatefulBuilder(builder:(ctx,setDialog)=>AlertDialog(title:const Text('إضافة عميل'),content:SingleChildScrollView(child:Column(mainAxisSize:MainAxisSize.min,children:[
    SizedBox(width:double.maxFinite,child:OutlinedButton.icon(onPressed:selectingContact?null:()=>chooseContact(ctx,setDialog),icon:selectingContact?const SizedBox(width:18,height:18,child:CircularProgressIndicator(strokeWidth:2)):const Icon(Icons.contacts),label:Text(selectingContact?'جارٍ فتح جهات الاتصال...':'اختيار من جهات الاتصال'))),
    TextField(controller:name,decoration:const InputDecoration(labelText:'اسم العميل')),
    TextField(controller:phone,decoration:const InputDecoration(labelText:'الهاتف'),keyboardType:TextInputType.phone),
    TextField(controller:note,decoration:const InputDecoration(labelText:'ملاحظات')),
  ])),actions:[TextButton(onPressed:()=>Navigator.pop(ctx),child:const Text('إلغاء')),FilledButton(onPressed:()async{try{await DB.instance.addCustomer(name.text,phone.text,note.text);if(ctx.mounted)Navigator.pop(ctx);}catch(e){showMessage(ctx,e.toString());}},child:const Text('حفظ'))])));
}

Future<void> newSale(BuildContext context,{int? initialBatchId,bool onlySelectedBatch=false}) async {
  final clients=await DB.instance.customers();
  final batches=await DB.instance.batchStocks();
  if(!context.mounted)return;
  final availableBatches=batches.where((b)=>(b['remaining_kg'] as num)>0.0001 && (!onlySelectedBatch || b['id']==initialBatchId)).toList();
  if(availableBatches.isEmpty){showMessage(context,'لا يوجد مخزون متاح في أي دفعة. سجّل عملية شراء أولاً.');return;}
  int? customerId;
  int? batchId=initialBatchId!=null && availableBatches.any((b)=>b['id']==initialBatchId) ? initialBatchId : availableBatches.first['id'] as int;
  final contactNameCtrl=TextEditingController(),contactPhoneCtrl=TextEditingController();
  final kgCtrl=TextEditingController(),priceCtrl=TextEditingController(text:await DB.instance.setting('price','6500')),paidCtrl=TextEditingController(),noteCtrl=TextEditingController();
  String type='نقدي';
  bool choosingContact=false;
  Future<void> chooseSaleContact(BuildContext dialogContext,StateSetter setDialog) async {
    if(choosingContact)return;
    choosingContact=true;
    setDialog((){});
    bool loadingDialogOpen=false;
    try{
      // Ask the same contacts plugin that reads the address book for permission.
      final permissionStatus=await permissions.Permission.contacts.status;
      final granted=permissionStatus.isGranted
          ? true
          : await FlutterContacts.requestPermission(readonly:true);
      if(!granted){
        if(dialogContext.mounted){
          if(permissionStatus.isPermanentlyDenied){
            await showDialog<void>(context:dialogContext,builder:(pc)=>AlertDialog(
              title:const Text('إذن جهات الاتصال مطلوب'),
              content:const Text('اسمح لتونة بلس بالوصول إلى جهات الاتصال من إعدادات التطبيق، ثم أعد المحاولة.'),
              actions:[
                TextButton(onPressed:()=>Navigator.pop(pc),child:const Text('لاحقاً')),
                FilledButton(onPressed:()async{Navigator.pop(pc);await permissions.openAppSettings();},child:const Text('فتح الإعدادات')),
              ],
            ));
          }else{
            showMessage(dialogContext,'لم يتم منح إذن جهات الاتصال. يمكنك المحاولة مرة أخرى.');
          }
        }
        return;
      }
      if(!dialogContext.mounted)return;
      loadingDialogOpen=true;
      showDialog<void>(
        context:dialogContext,
        barrierDismissible:false,
        builder:(_)=>const AlertDialog(
          content:Row(mainAxisSize:MainAxisSize.min,children:[
            CircularProgressIndicator(),SizedBox(width:16),
            Flexible(child:Text('جارٍ تحميل جهات الاتصال...')),
          ]),
        ),
      );
      final contacts=_contactCache??await FlutterContacts.getContacts(withProperties:true);
      if(dialogContext.mounted&&loadingDialogOpen){
        Navigator.of(dialogContext,rootNavigator:true).pop();
        loadingDialogOpen=false;
      }
      if(!dialogContext.mounted)return;
      if(_contactCache==null){
        contacts.sort((x,y)=>x.displayName.toLowerCase().compareTo(y.displayName.toLowerCase()));
        _contactCache=contacts;
      }
      if(contacts.isEmpty){
        showMessage(dialogContext,'لا توجد جهات اتصال متاحة في الهاتف.');
        return;
      }
      final search=TextEditingController();
      final selected=await showDialog<Contact>(
        context:dialogContext,
        builder:(pickContext)=>StatefulBuilder(builder:(pickContext,refreshPicker){
          final query=search.text.trim().toLowerCase();
          final filtered=contacts.where((person){
            final numbers=person.phones.map((p)=>p.number).join(' ').toLowerCase();
            return person.displayName.toLowerCase().contains(query)||numbers.contains(query);
          }).toList();
          return AlertDialog(
            title:const Text('جلب عميل من جهات الاتصال'),
            content:SizedBox(
              width:double.maxFinite,
              height:MediaQuery.of(pickContext).size.height*0.62,
              child:Column(children:[
                TextField(
                  controller:search,
                  decoration:const InputDecoration(prefixIcon:Icon(Icons.search),hintText:'ابحث بالاسم أو رقم الهاتف'),
                  onChanged:(_)=>refreshPicker((){}),
                ),
                const SizedBox(height:8),
                Expanded(child:filtered.isEmpty
                    ? const Center(child:Text('لا توجد نتائج'))
                    : ListView.builder(
                        itemCount:filtered.length,
                        itemBuilder:(c,i){
                          final person=filtered[i];
                          final number=person.phones.isEmpty?'لا يوجد رقم هاتف':person.phones.first.number;
                          return ListTile(
                            leading:const CircleAvatar(child:Icon(Icons.person_outline)),
                            title:Text(person.displayName.isEmpty?'بدون اسم':person.displayName),
                            subtitle:Text(number),
                            onTap:()=>Navigator.pop(pickContext,person),
                          );
                        },
                      )),
              ]),
            ),
            actions:[TextButton(onPressed:()=>Navigator.pop(pickContext),child:const Text('إغلاق'))],
          );
        }),
      );
      search.dispose();
      if(selected==null)return;
      final name=selected.displayName.trim();
      String phone=selected.phones.isEmpty?'':selected.phones.first.number;
      if(selected.phones.length>1&&dialogContext.mounted){
        final chosen=await showDialog<String>(
          context:dialogContext,
          builder:(pc)=>AlertDialog(
            title:const Text('اختر رقم الهاتف'),
            content:SizedBox(
              height:MediaQuery.of(pc).size.height*0.42,
              child:SingleChildScrollView(child:Column(
                mainAxisSize:MainAxisSize.min,
                children:selected.phones.map((p)=>ListTile(
                  title:Text(p.number),subtitle:Text(p.label.name),
                  onTap:()=>Navigator.pop(pc,p.number),
                )).toList(),
              )),
            ),
            actions:[TextButton(onPressed:()=>Navigator.pop(pc),child:const Text('إلغاء'))],
          ),
        );
        if(chosen==null)return;
        phone=chosen;
      }
      final digits=phone.replaceAll(RegExp(r'[^0-9]'),'');
      final matched=clients.where((client){
        final saved=(client['phone']?.toString()??'').replaceAll(RegExp(r'[^0-9]'),'');
        final samePhone=digits.isNotEmpty&&saved.isNotEmpty&&saved==digits;
        final sameName=name.isNotEmpty&&(client['name']?.toString().trim().toLowerCase()==name.toLowerCase());
        return samePhone||sameName;
      }).toList();
      if(dialogContext.mounted){
        setDialog((){
          contactNameCtrl.text=name;
          contactPhoneCtrl.text=phone;
          customerId=matched.isEmpty?null:matched.first['id'] as int;
        });
      }
    }catch(e){
      if(dialogContext.mounted&&loadingDialogOpen){
        Navigator.of(dialogContext,rootNavigator:true).pop();
        loadingDialogOpen=false;
      }
      if(dialogContext.mounted)showMessage(dialogContext,'تعذر فتح جهات الاتصال: $e');
    }finally{
      choosingContact=false;
      if(dialogContext.mounted)setDialog((){});
    }
  }
  try{
    await showDialog<void>(context:context,builder:(ctx)=>StatefulBuilder(builder:(ctx,setDialog)=>AlertDialog(
      title:const Text('بيع تونة'),
      content:SizedBox(width:double.maxFinite,child:SingleChildScrollView(child:Column(crossAxisAlignment:CrossAxisAlignment.stretch,mainAxisSize:MainAxisSize.min,children:[
        if(!onlySelectedBatch)DropdownButtonFormField<int>(
          isExpanded:true,initialValue:batchId,
          decoration:const InputDecoration(labelText:'دفعة البيع',prefixIcon:Icon(Icons.inventory_2_outlined)),
          items:availableBatches.map((b)=>DropdownMenuItem<int>(value:b['id'] as int,child:Text('${b['name']?.toString().isNotEmpty==true?b['name']:'دفعة ${b['id']}'} • المتبقي ${(b['remaining_kg'] as num).toStringAsFixed(3)} كجم',maxLines:1,overflow:TextOverflow.ellipsis,textAlign:TextAlign.right))).toList(),
          onChanged:(v)=>setDialog(()=>batchId=v),
        ),
        if(!onlySelectedBatch)const SizedBox(height:10),
        SizedBox(
          width:double.infinity,
          child:OutlinedButton.icon(
            onPressed:choosingContact?null:()=>chooseSaleContact(ctx,setDialog),
            icon:choosingContact
                ? const SizedBox(width:18,height:18,child:CircularProgressIndicator(strokeWidth:2))
                : const Icon(Icons.contacts_outlined),
            label:Text(choosingContact?'جارٍ تحميل جهات الاتصال...':'اختيار عميل من جهات الاتصال'),
            style:OutlinedButton.styleFrom(
              padding:const EdgeInsets.symmetric(horizontal:14,vertical:13),
              alignment:Alignment.center,
            ),
          ),
        ),
        const SizedBox(height:8),
        TextField(
          controller:contactNameCtrl,
          textInputAction:TextInputAction.next,
          onChanged:(_){
            // Manual name entry is supported. If the user edits a selected
            // contact, detach the old customer ID and phone to avoid mismatch.
            customerId=null;
            contactPhoneCtrl.clear();
          },
          decoration:InputDecoration(
            labelText:'اسم العميل',
            hintText:'اكتب اسم العميل أو اختره من جهات الاتصال',
            prefixIcon:const Icon(Icons.person_outline),
            suffixIcon:contactNameCtrl.text.isEmpty?null:IconButton(
              tooltip:'مسح العميل',
              onPressed:()=>setDialog((){
                contactNameCtrl.clear();contactPhoneCtrl.clear();customerId=null;
              }),
              icon:const Icon(Icons.close),
            ),
          ),
        ),
        if(contactPhoneCtrl.text.isNotEmpty)
          Padding(
            padding:const EdgeInsets.only(top:5,right:12),
            child:Align(
              alignment:Alignment.centerRight,
              child:Text(contactPhoneCtrl.text,style:TextStyle(fontSize:12,color:Theme.of(ctx).colorScheme.onSurfaceVariant)),
            ),
          ),
        const SizedBox(height:10),
        TextField(controller:kgCtrl,keyboardType:const TextInputType.numberWithOptions(decimal:true),decoration:const InputDecoration(labelText:'الوزن بالكيلو',prefixIcon:Icon(Icons.scale_outlined))),
        const SizedBox(height:9),
        TextField(controller:priceCtrl,keyboardType:TextInputType.number,decoration:const InputDecoration(labelText:'سعر الكيلو',prefixIcon:Icon(Icons.sell_outlined))),
        const SizedBox(height:9),
        TextField(controller:paidCtrl,keyboardType:TextInputType.number,decoration:const InputDecoration(labelText:'المبلغ المدفوع',prefixIcon:Icon(Icons.payments_outlined))),
        const SizedBox(height:9),
        DropdownButtonFormField<String>(isExpanded:true,initialValue:type,decoration:const InputDecoration(labelText:'نوع البيع',prefixIcon:Icon(Icons.receipt_long_outlined)),items:['نقدي','آجل'].map((x)=>DropdownMenuItem<String>(value:x,child:Text(x))).toList(),onChanged:(v)=>setDialog(()=>type=v??'نقدي')),
        const SizedBox(height:9),
        TextField(controller:noteCtrl,decoration:const InputDecoration(labelText:'ملاحظات',prefixIcon:Icon(Icons.notes_outlined))),
      ]))),
      actions:[
        TextButton(onPressed:()=>Navigator.pop(ctx),child:const Text('إلغاء')),
        FilledButton.icon(
          icon:const Icon(Icons.save_outlined),
          onPressed:()async{try{
            if(batchId==null)throw Exception('اختر دفعة شراء');
            final weight=parseLocalizedDouble(kgCtrl.text,'الوزن بالكيلو');
            final price=parseLocalizedInt(priceCtrl.text,'سعر الكيلو');
            final total=(weight*price).round();
            final paid=paidCtrl.text.trim().isEmpty?(type=='نقدي'?total:0):parseLocalizedInt(paidCtrl.text,'المبلغ المدفوع');
            if(contactNameCtrl.text.trim().isNotEmpty&&customerId==null){
              customerId=await DB.instance.addCustomer(contactNameCtrl.text,contactPhoneCtrl.text,'');
            }
            await DB.instance.addSale(customerId,batchId!,weight,price,paid,type,noteCtrl.text);
            await DB.instance.setSetting('price',price.toString());
            if(ctx.mounted)Navigator.pop(ctx);
            if(context.mounted)showMessage(context,'تم حفظ البيع وربطه بالدفعة المحددة');
          }catch(e){showMessage(ctx,e.toString().replaceFirst('Exception: ',''));}},
          label:const Text('حفظ البيع'),
        ),
      ],
    )));
  }finally{
    contactNameCtrl.dispose();contactPhoneCtrl.dispose();kgCtrl.dispose();priceCtrl.dispose();paidCtrl.dispose();noteCtrl.dispose();
  }
}
class ReservationsPage extends StatefulWidget {
  const ReservationsPage({super.key});
  @override State<ReservationsPage> createState()=>_ReservationsPageState();
}
class _ReservationsPageState extends State<ReservationsPage> {
  late Future<List<Map<String,Object?>>> future;
  @override void initState(){super.initState();future=DB.instance.reservations();}
  void reload()=>setState(()=>future=DB.instance.reservations());
  Future<void> convertReservation(Map<String,Object?> reservation) async {
    final reservationId=reservation['id'] as int;
    final status=reservation['status'] as String? ?? '';
    if(status=='تم تحويله للحسابات'||status=='تم التسليم'||status=='ملغي'){showMessage(context,'هذا الحجز لا يمكن تحويله مرة أخرى');return;}
    final batches=await DB.instance.batchStocks();
    final available=batches.where((b)=>(b['remaining_kg'] as num)>0.0001).toList();
    if(!mounted)return;
    if(available.isEmpty){showMessage(context,'لا يوجد مخزون متاح لتحويل الحجز إلى فاتورة');return;}
    int? selectedBatch=available.first['id'] as int;
    final chosen=await showDialog<int>(context:context,builder:(ctx)=>StatefulBuilder(builder:(ctx,setDialog)=>AlertDialog(
      title:const Text('تحويل الحجز إلى فاتورة'),
      content:Column(mainAxisSize:MainAxisSize.min,children:[
        Text('العميل: ${reservation['customer_name']}'),
        Text('الكمية: ${(reservation['kg'] as num).toStringAsFixed(3)} كجم'),
        Text('الإجمالي: ${money(reservation['total'] as num)}'),
        const SizedBox(height:12),
        DropdownButtonFormField<int>(isExpanded:true,value:selectedBatch,decoration:const InputDecoration(labelText:'اختر دفعة البيع'),items:available.map((b)=>DropdownMenuItem<int>(value:b['id'] as int,child:Text('دفعة #${b['id']} — متبقي ${(b['remaining_kg'] as num).toStringAsFixed(3)} كجم',overflow:TextOverflow.ellipsis))).toList(),onChanged:(v)=>setDialog(()=>selectedBatch=v)),
        const SizedBox(height:8),
        const Text('سيُسجل العربون كمدفوع، والباقي كدين في حساب العميل.')
      ]),
      actions:[TextButton(onPressed:()=>Navigator.pop(ctx),child:const Text('إلغاء')),FilledButton(onPressed:selectedBatch==null?null:()=>Navigator.pop(ctx,selectedBatch),child:const Text('متابعة التحويل'))]
    )));
    if(chosen==null||!mounted)return;
    try{
      final kg=reservation['kg'] as num;final price=reservation['price'] as int;final total=reservation['total'] as int;final deposit=reservation['deposit'] as int? ?? 0;
      if(deposit>total)throw Exception('العربون المسجل أكبر من إجمالي الحجز');
      final phone=(reservation['phone'] as String? ?? '').trim();final name=(reservation['customer_name'] as String? ?? '').trim();
      final clients=await DB.instance.customers();Map<String,Object?>? existing;
      if(phone.isNotEmpty){for(final c in clients){if((c['phone'] as String? ?? '').trim()==phone){existing=c;break;}}}
      if(existing==null){for(final c in clients){if((c['name'] as String? ?? '').trim().toLowerCase()==name.toLowerCase()){existing=c;break;}}}
      final customerId=existing==null?await DB.instance.addCustomer(name,phone,'تم إنشاء الحساب تلقائيًا من الحجز رقم $reservationId'):existing['id'] as int;
      final kind=deposit>=total?'نقدي':'آجل';
      final invoiceNote='تحويل حجز رقم $reservationId إلى فاتورة حساب. ${(reservation['note'] as String? ?? '').trim()}';
      await DB.instance.addSale(customerId,chosen,kg.toDouble(),price,deposit,kind,invoiceNote);
      await DB.instance.updateReservationStatus(reservationId,'تم تحويله للحسابات');
      if(mounted){reload();showMessage(context,'تم تحويل الحجز إلى فاتورة وإضافتها لحساب العميل بنجاح');}
    }catch(e){if(mounted)showMessage(context,e.toString().replaceFirst('Exception: ',''));}
  }
  Future<void> notifyArrival(Map<String,Object?> reservation) async {
    final phone = (reservation['phone'] as String? ?? '').trim();
    if (phone.isEmpty) { showMessage(context, 'لا يوجد رقم هاتف لهذا الحجز'); return; }
    final customer = reservation['customer_name'] as String? ?? 'عميلنا العزيز';
    final number = normalizeWhatsAppNumber(phone);
    final message = reservationArrivalMessage(customer, reservation['kg'] as num);
    final uri = Uri.https('wa.me', '/$number', {'text': message});
    try {
      final opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
      if (!opened && mounted) showMessage(context, 'تعذر فتح واتساب');
    } catch (_) { if (mounted) showMessage(context, 'تعذر فتح واتساب'); }
  }
  Future<void> notifyArrivalSms(Map<String,Object?> reservation) async {
    final rawPhone=(reservation['phone'] as String? ?? '').trim();
    if(rawPhone.isEmpty){showMessage(context,'لا يوجد رقم هاتف لهذا الحجز');return;}
    final phone=normalizeYemeniSmsNumber(rawPhone);
    final customer=reservation['customer_name'] as String? ?? 'عميلنا العزيز';
    final kg=(reservation['kg'] as num).toStringAsFixed(3);
    final controller=TextEditingController(text:'السلام عليكم ' + customer + '، نود إشعارك بأن كمية التونة الطازجة التي حجزتها (' + kg + ' كجم) أصبحت متوفرة الآن. يسعدنا خدمتك في تونة بلس، وشكرًا لثقتك بنا.');
    final edited=await showDialog<String>(context:context,builder:(ctx)=>AlertDialog(
      title:const Text('رسالة SMS للعميل'),
      content:TextField(controller:controller,maxLines:5,decoration:const InputDecoration(labelText:'يمكنك تعديل الرسالة قبل فتح تطبيق الرسائل',border:OutlineInputBorder())),
      actions:[TextButton(onPressed:()=>Navigator.pop(ctx),child:const Text('إلغاء')),FilledButton(onPressed:()=>Navigator.pop(ctx,controller.text.trim()),child:const Text('فتح الرسائل'))]
    ));
    controller.dispose();
    if(edited==null||edited.isEmpty)return;
    final uri=Uri(scheme:'sms',path:phone,queryParameters:{'body':edited});
    try{final opened=await launchUrl(uri,mode:LaunchMode.externalApplication);if(!opened&&mounted)showMessage(context,'تعذر فتح تطبيق الرسائل');}
    catch(_){if(mounted)showMessage(context,'تعذر فتح تطبيق الرسائل');}
  }
  Future<void> add() async {
    final name=TextEditingController(),phone=TextEditingController(),kg=TextEditingController(),price=TextEditingController(text:'6500'),deposit=TextEditingController(text:'0'),note=TextEditingController();
    bool pickingContact=false;
    Future<void> chooseReservationContact(BuildContext dialogContext,StateSetter setDialog) async {
      if(pickingContact)return;
      pickingContact=true;
      bool loadingOpen=false;
      try {
        final permission=await permissions.Permission.contacts.status;
        final granted=permission.isGranted?true:await FlutterContacts.requestPermission(readonly:true);
        // Trust the native contacts plugin's permission result instead of a
        // potentially stale permission_handler re-check.
        if(!granted){if(dialogContext.mounted)showMessage(dialogContext,'لم يتم منح إذن جهات الاتصال. يمكنك إدخال الاسم والرقم يدويًا.');return;}
        if(!dialogContext.mounted)return;
        loadingOpen=true;
        showDialog<void>(context:dialogContext,barrierDismissible:false,builder:(_)=>const AlertDialog(content:Row(mainAxisSize:MainAxisSize.min,children:[CircularProgressIndicator(),SizedBox(width:16),Flexible(child:Text('جارٍ تحميل جهات الاتصال...'))])));
        final contacts=_contactCache??await FlutterContacts.getContacts(withProperties:true);
        if(dialogContext.mounted&&loadingOpen){Navigator.of(dialogContext,rootNavigator:true).pop();loadingOpen=false;}
        if(!dialogContext.mounted)return;
        if(_contactCache==null){contacts.sort((a,b)=>a.displayName.toLowerCase().compareTo(b.displayName.toLowerCase()));_contactCache=contacts;}
        final search=TextEditingController();
        final selected=await showDialog<Contact>(context:dialogContext,builder:(pickContext)=>StatefulBuilder(builder:(pickContext,refreshPicker){
          final q=search.text.trim().toLowerCase();
          final filtered=contacts.where((c)=>c.displayName.toLowerCase().contains(q)||c.phones.map((p)=>p.number).join(' ').contains(q)).toList();
          return AlertDialog(title:const Text('اختر جهة اتصال'),content:SizedBox(width:double.maxFinite,height:MediaQuery.of(pickContext).size.height*0.62,child:Column(children:[
            TextField(controller:search,decoration:const InputDecoration(prefixIcon:Icon(Icons.search),hintText:'بحث بالاسم أو الهاتف'),onChanged:(_)=>refreshPicker((){})),
            const SizedBox(height:6),
            Expanded(
              child: filtered.isEmpty
                  ? const Center(child:Text('لا توجد نتائج'))
                  : ListView.builder(
                      itemCount:filtered.length,
                      itemBuilder:(_,i){
                        final c=filtered[i];
                        return ListTile(
                          title:Text(c.displayName.isEmpty?'بدون اسم':c.displayName),
                          subtitle:Text(c.phones.isEmpty?'لا يوجد رقم هاتف':c.phones.first.number),
                          leading:const Icon(Icons.person,color:gold),
                          onTap:()=>Navigator.pop(pickContext,c),
                        );
                      },
                    ),
            ),
          ])),
          );
        }));
        search.dispose();
        if(selected!=null){setDialog(()=>name.text=selected.displayName);if(selected.phones.isNotEmpty)setDialog(()=>phone.text=selected.phones.first.number);}
      }catch(e){if(dialogContext.mounted&&loadingOpen){Navigator.of(dialogContext,rootNavigator:true).pop();loadingOpen=false;}if(dialogContext.mounted)showMessage(dialogContext,'تعذر فتح جهات الاتصال: $e');}
      finally{pickingContact=false;if(dialogContext.mounted)setDialog((){});}
    }
    await showDialog<void>(
      context: context,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setDialog) {
            return AlertDialog(
              title: const Text('حجز كمية قادمة'),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SizedBox(
                      width: double.maxFinite,
                      child: OutlinedButton.icon(
                        onPressed: pickingContact
                            ? null
                            : () => chooseReservationContact(ctx, setDialog),
                        icon: pickingContact
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(strokeWidth: 2),
                              )
                            : const Icon(Icons.contacts),
                        label: Text(
                          pickingContact
                              ? 'جارٍ فتح جهات الاتصال...'
                              : 'جلب العميل من جهات الاتصال',
                        ),
                      ),
                    ),
                    TextField(
                      controller: name,
                      decoration: const InputDecoration(labelText: 'اسم العميل'),
                    ),
                    TextField(
                      controller: phone,
                      keyboardType: TextInputType.phone,
                      decoration: const InputDecoration(labelText: 'رقم الهاتف'),
                    ),
                    TextField(
                      controller: kg,
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      decoration: const InputDecoration(labelText: 'الوزن المطلوب بالكيلو'),
                    ),
                    TextField(
                      controller: price,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(labelText: 'سعر الكيلو المتفق عليه'),
                    ),
                    TextField(
                      controller: deposit,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(labelText: 'العربون (اختياري)'),
                    ),
                    TextField(
                      controller: note,
                      maxLines: 2,
                      decoration: const InputDecoration(labelText: 'ملاحظات'),
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('إلغاء'),
                ),
                FilledButton(
                  onPressed: () async {
                    try {
                      await DB.instance.addReservation(
                        name.text,
                        phone.text,
                        double.parse(kg.text),
                        int.parse(price.text),
                        int.tryParse(deposit.text) ?? 0,
                        note.text,
                      );
                      if (ctx.mounted) Navigator.pop(ctx);
                      if (mounted) reload();
                    } catch (e) {
                      showMessage(ctx, e.toString().replaceFirst('Exception: ', ''));
                    }
                  },
                  child: const Text('حفظ الحجز'),
                ),
              ],
            );
          },
        );
      },
    );
  }
  @override Widget build(BuildContext context)=>Scaffold(appBar:AppBar(title:const Text('حجوزات الكمية القادمة')),floatingActionButton:FloatingActionButton.extended(onPressed:add,icon:const Icon(Icons.add),label:const Text('حجز جديد')),body:FutureBuilder<List<Map<String,Object?>>>(future:future,builder:(context,s){
    if(s.hasError)return Center(child:Text('خطأ: ${s.error}'));
    if(!s.hasData)return const Center(child:CircularProgressIndicator());
    final active=s.data!.where((r)=>r['status']!='تم التسليم'&&r['status']!='ملغي');
    final activeKg=active.fold<num>(0,(sum,r)=>sum+(r['kg'] as num));
    final activeCount=active.length;
    if(s.data!.isEmpty)return const Center(child:Text('لا توجد حجوزات حتى الآن'));
    return ListView(padding:const EdgeInsets.all(12),children:[
      Card(
        color: gold.withValues(alpha: 0.12),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('إجمالي الكميات المحجوزة القادمة', style: TextStyle(fontWeight: FontWeight.bold)),
                    Text('${activeKg.toStringAsFixed(3)} كجم', style: const TextStyle(fontSize: 22, color: gold, fontWeight: FontWeight.bold)),
                  ],
                ),
              ),
              Column(
                children: [
                  const Text('الحجوزات النشطة'),
                  Text('$activeCount', style: const TextStyle(color: gold, fontWeight: FontWeight.bold, fontSize: 18)),
                ],
              ),
            ],
          ),
        ),
      ),
      ...s.data!.map((r)=>Card(child:Padding(padding:const EdgeInsets.all(12),child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
        Text(r['customer_name'] as String,style:const TextStyle(color:gold,fontWeight:FontWeight.bold,fontSize:17)),
        Text('الهاتف: ${r['phone']??'—'}'),
        Text('الكمية: ${(r['kg'] as num).toStringAsFixed(3)} كجم - سعر الكيلو: ${money(r['price'] as num)}'),
        Text('الإجمالي: ${money(r['total'] as num)} - العربون: ${money(r['deposit'] as num)}'),
        Text('الحالة: ${r['status']}'),
        if((r['note'] as String? ?? '').isNotEmpty)Text('ملاحظات: ${r['note']}'),
        Row(children:[
          Expanded(child:DropdownButton<String>(isExpanded:true,value:r['status'] as String,items:['بانتظار وصول الكمية','مؤكد','تم تحويله للحسابات','تم التسليم','ملغي'].map((v)=>DropdownMenuItem(value:v,child:Text(v,overflow:TextOverflow.ellipsis))).toList(),onChanged:(v)async{if(v!=null){await DB.instance.updateReservationStatus(r['id'] as int,v);reload();}})),
           IconButton(tooltip:'إشعار وصول عبر SMS',onPressed:()=>notifyArrivalSms(r),icon:const Icon(Icons.sms_outlined,color:Colors.lightBlue)),
          IconButton(tooltip:'إشعار وصول عبر واتساب',onPressed:()=>notifyArrival(r),icon:const Icon(Icons.notifications_active_outlined,color:Colors.green)),
          IconButton(tooltip:'حذف الحجز',onPressed:()async{await DB.instance.deleteReservation(r['id'] as int);reload();},icon:const Icon(Icons.delete_outline,color:Colors.red))
        ]),
        if(r['status']!='تم تحويله للحسابات'&&r['status']!='تم التسليم'&&r['status']!='ملغي')
          SizedBox(width:double.infinity,child:FilledButton.icon(onPressed:()=>convertReservation(r),icon:const Icon(Icons.receipt_long_outlined),label:const Text('تحويل إلى الحسابات وإصدار الفاتورة')))
      ])))).toList(),
    ]);
  }));
}
class InvoicePage extends StatefulWidget{const InvoicePage({super.key,this.batchId});final int? batchId;@override State<InvoicePage> createState()=>_InvoicePageState();}
class _InvoicePageState extends State<InvoicePage>{
  late Future<List<Map<String,Object?>>> future;Future<List<Map<String,Object?>>> loadSales()=>widget.batchId==null?DB.instance.sales():DB.instance.salesForBatch(widget.batchId!);@override void initState(){super.initState();future=loadSales();}
  Future<void> editInvoice(Map<String,Object?> sale) async {
    final price=TextEditingController(text:(sale['price'] as num).toString());
    final paid=TextEditingController(text:(sale['paid'] as num).toString());
    final note=TextEditingController(text:sale['note']?.toString()??'');
    final result=await showDialog<bool>(context:context,builder:(ctx)=>StatefulBuilder(builder:(ctx,refresh)=>AlertDialog(
      title:Text('تعديل ${sale['invoice']}'),
      content:SingleChildScrollView(child:Column(mainAxisSize:MainAxisSize.min,children:[
        Text('الوزن ثابت: ${(sale['kg'] as num).toStringAsFixed(3)} كجم • ${sale['kind']}'),
        TextField(controller:price,keyboardType:TextInputType.number,decoration:const InputDecoration(labelText:'سعر الكيلو الجديد'),onChanged:(_)=>refresh((){})),
        TextField(controller:paid,keyboardType:TextInputType.number,decoration:const InputDecoration(labelText:'المدفوع الجديد')),
        TextField(controller:note,maxLines:3,decoration:const InputDecoration(labelText:'ملاحظات')),
        const SizedBox(height:6),
        Text('الإجمالي الجديد: ${money(((sale['kg'] as num)*(int.tryParse(price.text)??0)).round())}',style:const TextStyle(fontWeight:FontWeight.bold,color:gold)),
        const Text('التعديل المالي فقط؛ الوزن والعميل ودفعة المخزون تبقى كما هي.',style:TextStyle(fontSize:12)),
      ])),
      actions:[TextButton(onPressed:()=>Navigator.pop(ctx,false),child:const Text('إلغاء')),FilledButton(onPressed:()=>Navigator.pop(ctx,true),child:const Text('حفظ التعديل'))]
    )));
    if(result==true){
      try{
        final newPrice=int.parse(price.text.trim()),newPaid=int.parse(paid.text.trim());
        await DB.instance.updateSaleFinancialDetails(sale['id'] as int,newPrice,newPaid,note.text);
        if(mounted){showMessage(context,'تم تحديث الفاتورة بأمان');setState(()=>future=loadSales());}
      }catch(e){if(mounted)showMessage(context,e.toString().replaceFirst('Exception: ',''));}
    }
    price.dispose();paid.dispose();note.dispose();
  }
  void openInvoice(Map<String,Object?> sale)=>Navigator.push(context,MaterialPageRoute(builder:(_)=>InvoicePreview(sale:sale)));
  void openCreditInvoiceReport()=>Navigator.push(context,MaterialPageRoute(builder:(_)=>CreditInvoiceReportPage(batchId:widget.batchId)));
  Future<void> confirmInvoicePaid(Map<String,Object?> sale) async {
    final due=(sale['total'] as num)-(sale['paid'] as num);
    if(due<=0||sale['kind']!='آجل'||sale['customer_id']==null)return;
    final ok=await showDialog<bool>(context:context,builder:(ctx)=>AlertDialog(
      title:const Text('تأكيد سداد الفاتورة'),
      content:Text('تأكيد استلام مبلغ ${money(due)} ريال يمني للفاتورة ${sale['invoice']} وتسديدها بالكامل؟'),
      actions:[TextButton(onPressed:()=>Navigator.pop(ctx,false),child:const Text('إلغاء')),FilledButton(onPressed:()=>Navigator.pop(ctx,true),child:const Text('تأكيد الدفع'))]));
    if(ok!=true)return;
    try{await DB.instance.markInvoicePaid(sale['id'] as int);if(mounted)setState(()=>future=loadSales());if(mounted)showMessage(context,'تم تسجيل سداد الفاتورة وإضافته للمبالغ المحصلة');}
    catch(e){if(mounted)showMessage(context,e.toString().replaceFirst('Exception: ',''));}
  }
  @override Widget build(BuildContext context)=>FutureBuilder<List<Map<String,Object?>>>(
    future:future,builder:(context,s)=>ListView(padding:const EdgeInsets.all(12),children:[
      FilledButton.icon(onPressed:()=>newSale(context,initialBatchId:widget.batchId,onlySelectedBatch:widget.batchId!=null).then((_)=>setState(()=>future=loadSales())),icon:const Icon(Icons.add),label:Text(widget.batchId==null?'بيع جديد':'بيع جديد من هذه الدفعة')),
      const SizedBox(height:8),
      if(widget.batchId!=null)OutlinedButton.icon(onPressed:openCreditInvoiceReport,icon:const Icon(Icons.table_chart_outlined),label:const Text('تقرير الفواتير الآجلة لهذه الدفعة')),
      if(widget.batchId!=null)const SizedBox(height:8),
      if(s.hasError)Text('خطأ: ${s.error}') else if(!s.hasData)const Center(child:CircularProgressIndicator()) else if(s.data!.isEmpty)const Padding(padding:EdgeInsets.all(20),child:Text('لا توجد فواتير')) else ...s.data!.map((v){
        final due=(v['total'] as num)-(v['paid'] as num);
        final isPaid=due<=0;
        final isCredit=v['kind']=='آجل';
        return Card(margin:const EdgeInsets.symmetric(vertical:5,horizontal:2),child:InkWell(
          borderRadius:BorderRadius.circular(14),onTap:()=>openInvoice(v),
          child:Padding(padding:const EdgeInsets.symmetric(horizontal:12,vertical:9),child:Row(children:[
            Container(width:38,height:38,decoration:BoxDecoration(color:gold.withValues(alpha:0.13),borderRadius:BorderRadius.circular(11)),child:const Icon(Icons.receipt_long,color:gold,size:20)),
            const SizedBox(width:10),
            Expanded(child:Column(crossAxisAlignment:CrossAxisAlignment.start,mainAxisSize:MainAxisSize.min,children:[
              Row(children:[Expanded(child:Text('فاتورة ${v['invoice']}',style:const TextStyle(fontWeight:FontWeight.w800,fontSize:14),overflow:TextOverflow.ellipsis)),Container(padding:const EdgeInsets.symmetric(horizontal:8,vertical:3),decoration:BoxDecoration(color:(isPaid?Colors.green:isCredit?Colors.orange:Colors.blue).withValues(alpha:0.12),borderRadius:BorderRadius.circular(20)),child:Text(isPaid?'مدفوعة':isCredit?'آجلة':'نقدية',style:TextStyle(fontSize:11,fontWeight:FontWeight.bold,color:isPaid?Colors.green:isCredit?Colors.deepOrange:Colors.blue))) ]),
              const SizedBox(height:3),
              Text('${money(v['total'] as num)} ريال',style:const TextStyle(fontSize:16,fontWeight:FontWeight.bold)),
              Text(dateLabel(v['created'] as String),style:TextStyle(fontSize:11,color:Theme.of(context).colorScheme.onSurfaceVariant)),
            ])),
            PopupMenuButton<String>(tooltip:'خيارات الفاتورة',icon:const Icon(Icons.more_vert),onSelected:(action)async{
              if(action=='view'){openInvoice(v);}
              else if(action=='edit'){editInvoice(v);}
              else if(action=='paid'){confirmInvoicePaid(v);}
              else if(action=='delete'){
                final confirmed=await showDialog<bool>(context:context,builder:(ctx)=>AlertDialog(title:const Text('تأكيد حذف الفاتورة'),content:Text('هل تريد حذف الفاتورة ${v['invoice']}؟\nلا يمكن التراجع عن الحذف.'),actions:[TextButton(onPressed:()=>Navigator.pop(ctx,false),child:const Text('إلغاء')),FilledButton(onPressed:()=>Navigator.pop(ctx,true),style:FilledButton.styleFrom(backgroundColor:Colors.red),child:const Text('حذف الفاتورة'))]));
                if(confirmed!=true)return;
                try{await DB.instance.deleteSale(v['id'] as int);if(mounted)setState(()=>future=loadSales());}catch(e){if(mounted)showMessage(context,e.toString().replaceFirst('Exception: ',''));}
              }
            },itemBuilder:(_)=>[
              const PopupMenuItem(value:'view',child:Text('فتح تفاصيل الفاتورة')),
              const PopupMenuItem(value:'edit',child:Text('تعديل الفاتورة')),
              if(isCredit&&!isPaid&&v['customer_id']!=null)const PopupMenuItem(value:'paid',child:Text('تم دفع الفاتورة')),
              const PopupMenuItem(value:'delete',child:Text('حذف الفاتورة')),
            ]),
          ]))
        ));
      }),
    ]));
}


class CreditInvoiceReportPage extends StatefulWidget {
  const CreditInvoiceReportPage({super.key,this.batchId});
  final int? batchId;
  @override State<CreditInvoiceReportPage> createState()=>_CreditInvoiceReportPageState();
}
class _CreditInvoiceReportPageState extends State<CreditInvoiceReportPage> {
  late Future<List<Map<String,Object?>>> future;
  @override void initState(){super.initState();future=DB.instance.overdueCreditInvoices(batchId:widget.batchId);}
  @override Widget build(BuildContext context)=>Scaffold(
    appBar:AppBar(title:Text(widget.batchId==null?'تقرير الفواتير الآجلة':'فواتير آجلة • الدفعة ${widget.batchId}')),
    body:FutureBuilder<List<Map<String,Object?>>>(
      future:future,
      builder:(context,s){
        if(s.hasError)return Center(child:Text('تعذر تحميل التقرير: ${s.error}'));
        if(!s.hasData)return const Center(child:CircularProgressIndicator());
        final rows=s.data!;
        final total=rows.fold<num>(0,(sum,row)=>sum+(row['due'] as num));
        if(rows.isEmpty)return const Center(child:Column(mainAxisSize:MainAxisSize.min,children:[Icon(Icons.check_circle_outline,color:Colors.green,size:42),SizedBox(height:10),Text('لا توجد فواتير آجلة بمبالغ مستحقة')]));
        return ListView(padding:const EdgeInsets.all(12),children:[
          Card(child:ListTile(leading:const Icon(Icons.account_balance_wallet_outlined,color:gold),title:const Text('إجمالي المبالغ المستحقة',style:TextStyle(fontWeight:FontWeight.bold)),trailing:Text(money(total),style:const TextStyle(color:gold,fontWeight:FontWeight.w800,fontSize:16)))),
          Card(child:Padding(padding:const EdgeInsets.all(12),child:Column(crossAxisAlignment:CrossAxisAlignment.stretch,children:[
            Text('الفواتير الآجلة غير المسددة • ${rows.length} فاتورة',style:const TextStyle(fontWeight:FontWeight.bold,fontSize:15)),
            const SizedBox(height:8),
            SingleChildScrollView(scrollDirection:Axis.horizontal,child:DataTable(
              columnSpacing:24,
              headingRowColor:WidgetStateProperty.all(gold.withValues(alpha:0.18)),
              columns:const [DataColumn(label:Text('اسم العميل')),DataColumn(label:Text('المبلغ المستحق'),numeric:true)],
              rows:rows.map((row)=>DataRow(cells:[
                DataCell(Text((row['customer_name'] as String?)?.trim().isNotEmpty==true?row['customer_name'].toString():'عميل بدون اسم')),
                DataCell(Text(money(row['due'] as num),style:const TextStyle(fontWeight:FontWeight.bold,color:gold))),
              ])).toList(),
            )),
          ]))),
        ]);
      },
    ),
  );
}

class InvoicePreview extends StatefulWidget{const InvoicePreview({super.key,required this.sale});final Map<String,Object?> sale;@override State<InvoicePreview> createState()=>_InvoicePreviewState();}
class _InvoicePreviewState extends State<InvoicePreview>{
  Map<String,Object?>? client;Map<String,String> storeInfo={};late Future<void> loaded;bool pdfBusy=false;
  @override void initState(){super.initState();loaded=load();}
  Future<void> load()async{client=await DB.instance.customerById(widget.sale['customer_id'] as int?);storeInfo={'shop':await DB.instance.setting('shop','تونة بلس'),'phone':await DB.instance.setting('phone','777521058'),'bank':await DB.instance.setting('bank','254127488'),'owner':await DB.instance.setting('owner','محمد صالح بن صالح علي الخلاقي'),'address':await DB.instance.setting('address','فوه المتضررين بجانب مسجد هائل خلف البريد')};if(mounted)setState((){});}
  String val(String key,String fallback)=>widget.sale[key]?.toString()??fallback;
  Future<Uint8List> createInvoicePdf() async {
    final font = await loadArabicPdfFont();
    try {
      final shop = await DB.instance.setting('shop', 'تونة بلس');
      final phone = await DB.instance.setting('phone', '777521058');
      final bank = await DB.instance.setting('bank', '254127488');
      final owner = await DB.instance.setting('owner', 'محمد صالح بن صالح علي الخلاقي');
      final address = await DB.instance.setting('address', 'فوه المتضررين بجانب مسجد هائل خلف البريد');
      final sale = widget.sale;
      final total = sale['total'] as num;
      final paid = sale['paid'] as num;
      final due = total - paid;
      final logoData = await rootBundle.load('assets/tuna_plus_crown_icon.png');
      final logoBytes = logoData.buffer.asUint8List(logoData.offsetInBytes, logoData.lengthInBytes);
      final logo = pw.MemoryImage(logoBytes);
      final doc = pw.Document();

      doc.addPage(pw.Page(
        pageFormat: pdf.PdfPageFormat.a4,
        margin: const pw.EdgeInsets.all(26),
        build: (_) => pw.Directionality(
          textDirection: pw.TextDirection.rtl,
          child: pw.Column(
            crossAxisAlignment: pw.CrossAxisAlignment.stretch,
            children: [
              pw.Container(
                padding: const pw.EdgeInsets.symmetric(horizontal: 18, vertical: 16),
                decoration: pw.BoxDecoration(color: pdf.PdfColor.fromHex('#111111'), borderRadius: pw.BorderRadius.circular(12)),
                child: pw.Row(
                  crossAxisAlignment: pw.CrossAxisAlignment.center,
                  mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                  children: [
                    pw.Container(width: 82, height: 82, decoration: pw.BoxDecoration(color: pdf.PdfColor.fromHex('#FFFFFF'), borderRadius: pw.BorderRadius.circular(8)), padding: const pw.EdgeInsets.all(4), child: pw.Image(logo, fit: pw.BoxFit.contain)),
                    pw.Expanded(child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.end, children: [
                      pdfText(shop, font, fontSize: 25, color: pdf.PdfColor.fromHex('#D7AF59')),
                      pdfText('فاتورة مبيعات • ثمد طازج', font, fontSize: 12, color: pdf.PdfColor.fromHex('#F4E8CF')),
                      pdfText('TUNA PLUS', font, fontSize: 10, color: pdf.PdfColor.fromHex('#D7AF59')),
                    ])),
                  ],
                ),
              ),
              pw.SizedBox(height: 12),
              pw.Container(padding: const pw.EdgeInsets.all(12), decoration: pw.BoxDecoration(color: pdf.PdfColor.fromHex('#F7F3EA'), border: pw.Border.all(color: pdf.PdfColor.fromHex('#D8C69B'), width: 0.8), borderRadius: pw.BorderRadius.circular(8)), child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.stretch, children: [
                pdfText('رقم الفاتورة: ${sale['invoice']}', font, fontSize: 10),
                pdfText('التاريخ: ${(sale['created'] as String).substring(0,16).replaceFirst('T',' ')}', font, fontSize: 10),
                pdfText('العميل: ${client?['name'] ?? 'عميل نقدي'}', font, fontSize: 11),
              ])),
              pw.SizedBox(height: 14),
              pw.Table(border: pw.TableBorder.all(color: pdf.PdfColor.fromHex('#C8B58C'), width: 0.6), children: [
                pw.TableRow(decoration: pw.BoxDecoration(color: pdf.PdfColor.fromHex('#2C2924')), children: [
                  pdfCell('الوزن (كجم)', font, header: true), pdfCell('سعر الكيلو', font, header: true), pdfCell('الإجمالي', font, header: true),
                ]),
                pw.TableRow(children: [pdfCell(sale['kg'].toString(), font), pdfCell(money(sale['price'] as num), font), pdfCell(money(total), font)]),
              ]),
              pw.SizedBox(height: 14),
              pw.Container(padding: const pw.EdgeInsets.symmetric(horizontal: 14, vertical: 12), decoration: pw.BoxDecoration(color: pdf.PdfColor.fromHex('#171717'), borderRadius: pw.BorderRadius.circular(8)), child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.stretch, children: [
                pdfText('الإجمالي: ${money(total)}', font, fontSize: 15, color: pdf.PdfColor.fromHex('#D7AF59')),
                pdfText('المدفوع: ${money(paid)}', font, fontSize: 11, color: pdf.PdfColor.fromHex('#FFFFFF')),
                pdfText('المتبقي: ${money(due)}', font, fontSize: 13, color: pdf.PdfColor.fromHex('#F4E8CF')),
              ])),
              if ((sale['note'] as String? ?? '').isNotEmpty) pw.Container(margin: const pw.EdgeInsets.only(top: 10), padding: const pw.EdgeInsets.all(9), decoration: pw.BoxDecoration(border: pw.Border.all(color: pdf.PdfColor.fromHex('#D8C69B')), borderRadius: pw.BorderRadius.circular(6)), child: pdfText('ملاحظات: ${sale['note']}', font, fontSize: 10)),
              pw.SizedBox(height: 14),
              pw.Container(padding: const pw.EdgeInsets.all(12), decoration: pw.BoxDecoration(border: pw.Border.all(color: pdf.PdfColor.fromHex('#D8C69B')), borderRadius: pw.BorderRadius.circular(8)), child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.stretch, children: [
                pdfText('بيانات التحويل البنكي', font, fontSize: 13, color: pdf.PdfColor.fromHex('#9A742B')),
                pdfText('بنك العميقي', font, fontSize: 10),
                pw.Center(child: pw.Text(bank, textDirection: pw.TextDirection.ltr, style: pw.TextStyle(fontSize: 17, fontWeight: pw.FontWeight.bold, color: pdf.PdfColor.fromHex('#9A742B')))),
                pdfText('اضغط مطولاً على الرقم لتحديده ونسخه', font, fontSize: 8, color: pdf.PdfColor.fromHex('#777777'), align: ShapedTextAlign.center),
                pdfText(owner, font, fontSize: 10), pdfText('رقم الهاتف: $phone', font, fontSize: 10), pdfText('العنوان: $address', font, fontSize: 9),
              ])),
              pw.SizedBox(height: 14),
              pw.Container(padding: const pw.EdgeInsets.symmetric(vertical: 8), decoration: pw.BoxDecoration(border: pw.Border(top: pw.BorderSide(color: pdf.PdfColor.fromHex('#D7AF59'), width: 1.5))), child: pdfText('شكراً لثقتكم • تونة بلس', font, fontSize: 13, color: pdf.PdfColor.fromHex('#9A742B'), align: ShapedTextAlign.center)),
            ],
          ),
        ),
      ));
      return await doc.save();
    } finally {
      font.dispose();
    }
  }

  Future<void> printInvoice() async {
    if(pdfBusy)return;
    setState(()=>pdfBusy=true);
    try {
      final bytes = await createInvoicePdf();
      final printed = await Printing.layoutPdf(onLayout: (_) async => bytes);
      if(mounted && !printed) showMessage(context,'لم يتم فتح الطباعة. تحقق من وجود تطبيق طباعة PDF على الهاتف.');
    } catch(e) {
      if(mounted) showMessage(context,'تعذر إنشاء PDF: ${e.toString().replaceFirst('Exception: ','')}');
    } finally {
      if(mounted)setState(()=>pdfBusy=false);
    }
  }

  Future<void> shareInvoice() async {
    if(pdfBusy)return;
    setState(()=>pdfBusy=true);
    try {
      final bytes = await createInvoicePdf();
      await Printing.sharePdf(bytes: bytes, filename: 'TunaPlus-${widget.sale['invoice']}.pdf');
    } catch(e) {
      if(mounted) showMessage(context,'تعذر مشاركة PDF: ${e.toString().replaceFirst('Exception: ','')}');
    } finally {
      if(mounted)setState(()=>pdfBusy=false);
    }
  }
  @override Widget build(BuildContext context)=>Scaffold(appBar:AppBar(title:const Text('فاتورة العميل')),body:SafeArea(child:FutureBuilder<void>(future:loaded,builder:(context,s)=>ListView(padding:const EdgeInsets.fromLTRB(16,16,16,32),children:[
    Card(child:Padding(padding:const EdgeInsets.all(20),child:Column(crossAxisAlignment:CrossAxisAlignment.stretch,children:[
      const Center(child:Icon(Icons.set_meal,color:gold,size:46)),
      Center(child:Text('تونة بلس',style:Theme.of(context).textTheme.headlineMedium?.copyWith(color:gold,fontWeight:FontWeight.bold))),
      const Center(child:Text('فاتورة مبيعات',style:TextStyle(fontSize:18))),
      const SizedBox(height:14),const Divider(),
      _invoiceRow('رقم الفاتورة',val('invoice','—')),
      _invoiceRow('التاريخ',dateLabel(val('created',DateTime.now().toIso8601String()))),
      _invoiceRow('العميل',client?['name']?.toString()??'عميل نقدي'),
      _invoiceRow('الوزن', '${val('kg','0')} كجم'),
      _invoiceRow('سعر الكيلو',money(widget.sale['price'] as num)),
      const Divider(),
      _invoiceRow('الإجمالي',money(widget.sale['total'] as num),strong:true),
      _invoiceRow('المدفوع',money(widget.sale['paid'] as num)),
      _invoiceRow('المتبقي',money((widget.sale['total'] as num)-(widget.sale['paid'] as num)),strong:true),
      if((widget.sale['note'] as String? ?? '').isNotEmpty)...[const SizedBox(height:8),Text('ملاحظات: ${widget.sale['note']}')],
      const Divider(),
      const Text('بيانات التحويل البنكي',style:TextStyle(color:gold,fontWeight:FontWeight.bold)),
      Text('بنك العميقي: ${storeInfo['bank']??'254127488'}'),
      Text(storeInfo['owner']??'محمد صالح بن صالح علي الخلاقي'),
      Text('جوال: ${storeInfo['phone']??'777521058'}'),
      Text(storeInfo['address']??'فوه المتضررين بجانب مسجد هائل خلف البريد'),
      const SizedBox(height:12),const Center(child:Text('شكراً لثقتكم • تونة بلس',style:TextStyle(color:gold))),
    ]))),
    FilledButton.icon(style:FilledButton.styleFrom(minimumSize:const Size.fromHeight(52),padding:const EdgeInsets.symmetric(horizontal:18,vertical:14)),onPressed:pdfBusy?null:printInvoice,icon:pdfBusy?const SizedBox(width:20,height:20,child:CircularProgressIndicator(strokeWidth:2)):const Icon(Icons.picture_as_pdf),label:Text(pdfBusy?'جارٍ تجهيز PDF...':'طباعة / حفظ الفاتورة PDF')),
    OutlinedButton.icon(style:OutlinedButton.styleFrom(minimumSize:const Size.fromHeight(52),padding:const EdgeInsets.symmetric(horizontal:18,vertical:14),side:const BorderSide(color:gold,width:1.4)),onPressed:pdfBusy?null:shareInvoice,icon:const Icon(Icons.share),label:const Text('مشاركة الفاتورة للعميل')),
  ]))));
}
Widget _invoiceRow(String label,String value,{bool strong=false})=>Padding(padding:const EdgeInsets.symmetric(vertical:5),child:Row(mainAxisAlignment:MainAxisAlignment.spaceBetween,children:[Text(label,style:strong?const TextStyle(fontWeight:FontWeight.bold,color:gold):null),Flexible(child:Text(value,textAlign:TextAlign.end,style:strong?const TextStyle(fontWeight:FontWeight.bold,color:gold):null))]));
class CustomersPage extends StatefulWidget {
  const CustomersPage({super.key});
  @override State<CustomersPage> createState()=>_CustomersPageState();
}
class _CustomersPageState extends State<CustomersPage> {
  late Future<List<Map<String,Object?>>> future;
  @override void initState(){super.initState();future=DB.instance.customers();}
  void refresh()=>setState(()=>future=DB.instance.customers());
  Future<void> editCustomer(Map<String,Object?> c) async {
    final name=TextEditingController(text:c['name'] as String? ?? '');
    final phone=TextEditingController(text:c['phone'] as String? ?? '');
    final note=TextEditingController(text:c['note'] as String? ?? '');
    await showDialog<void>(context:context,builder:(ctx)=>AlertDialog(
      title:const Text('تعديل بيانات العميل'),
      content:SingleChildScrollView(child:Column(mainAxisSize:MainAxisSize.min,children:[
        TextField(controller:name,decoration:const InputDecoration(labelText:'اسم العميل')),
        TextField(controller:phone,keyboardType:TextInputType.phone,decoration:const InputDecoration(labelText:'رقم الهاتف')),
        TextField(controller:note,maxLines:2,decoration:const InputDecoration(labelText:'ملاحظات')),
      ])),
      actions:[
        TextButton(onPressed:()=>Navigator.pop(ctx),child:const Text('إلغاء')),
        FilledButton(onPressed:()async{
          try{
            await DB.instance.updateCustomer(c['id'] as int,name.text,phone.text,note.text);
            if(ctx.mounted)Navigator.pop(ctx);
            if(mounted)refresh();
          }catch(e){if(ctx.mounted)showMessage(ctx,e.toString().replaceFirst('Exception: ',''));}
        },child:const Text('حفظ التعديلات')),
      ],
    ));
  }
  Future<void> deleteCustomer(Map<String,Object?> c) async {
    final yes=await showDialog<bool>(context:context,builder:(ctx)=>AlertDialog(
      title:const Text('تأكيد حذف العميل'),
      content:Text('حذف العميل ${c['name']}؟\nلا يمكن التراجع عن الحذف.'),
      actions:[
        TextButton(onPressed:()=>Navigator.pop(ctx,false),child:const Text('إلغاء')),
        FilledButton(onPressed:()=>Navigator.pop(ctx,true),style:FilledButton.styleFrom(backgroundColor:Colors.red),child:const Text('حذف')),
      ],
    ));
    if(yes!=true)return;
    try{await DB.instance.deleteCustomer(c['id'] as int);if(mounted)refresh();}
    catch(e){if(mounted)showMessage(context,e.toString().replaceFirst('Exception: ',''));}
  }
  @override Widget build(BuildContext context)=>FutureBuilder<List<Map<String,Object?>>>(future:future,builder:(context,s)=>Column(children:[
    Padding(padding:const EdgeInsets.all(10),child:FilledButton.icon(onPressed:()=>newCustomer(context).then((_)=>refresh()),icon:const Icon(Icons.person_add),label:const Text('عميل جديد'))),
    Expanded(child:ListView(padding:const EdgeInsets.symmetric(horizontal:8,vertical:4),children:[
      if(s.hasError)Text('خطأ: ${s.error}')
      else if(!s.hasData)const Center(child:CircularProgressIndicator())
      else ...s.data!.map((c)=>Card(
        margin:const EdgeInsets.symmetric(vertical:4),
        child:ListTile(
          dense:true,
          title:Text(c['name'] as String,style:const TextStyle(fontWeight:FontWeight.w700)),
          subtitle:Text((c['phone'] as String? ?? '').isEmpty?'لا يوجد رقم هاتف':c['phone'] as String),
          leading:const CircleAvatar(child:Icon(Icons.person,color:gold)),
          onTap:()=>Navigator.push(context,MaterialPageRoute(builder:(_)=>CustomerLedger(client:c))),
          trailing:PopupMenuButton<String>(
            tooltip:'خيارات العميل',
            onSelected:(v){if(v=='edit')editCustomer(c);else deleteCustomer(c);},
            itemBuilder:(_)=>[
              const PopupMenuItem(value:'edit',child:Row(children:[Icon(Icons.edit_outlined),SizedBox(width:8),Text('تعديل العميل')])),
              const PopupMenuItem(value:'delete',child:Row(children:[Icon(Icons.delete_outline,color:Colors.red),SizedBox(width:8),Text('حذف العميل',style:TextStyle(color:Colors.red))])),
            ],
          ),
        ),
      )),
    ])),
  ]));
}
class CustomerLedger extends StatefulWidget{const CustomerLedger({super.key,required this.client});final Map<String,Object?> client;@override State<CustomerLedger> createState()=>_CustomerLedgerState();}
class _CustomerLedgerState extends State<CustomerLedger>{
  late Future<Map<String,num>> balance;late Future<List<Map<String,Object?>>> invoices,receipts;int get id=>widget.client['id'] as int;
  void load(){balance=DB.instance.customerTotals(id);invoices=DB.instance.salesForCustomer(id);receipts=DB.instance.collectionsForCustomer(id);}
  @override void initState(){super.initState();load();}
  Future<void> receivePayment()async{
    final amount=TextEditingController(),note=TextEditingController();
    await showDialog<void>(context:context,builder:(ctx)=>AlertDialog(title:const Text('تحصيل من العميل'),content:Column(mainAxisSize:MainAxisSize.min,children:[TextField(controller:amount,keyboardType:TextInputType.number,decoration:const InputDecoration(labelText:'المبلغ')),TextField(controller:note,decoration:const InputDecoration(labelText:'ملاحظات'))]),actions:[TextButton(onPressed:()=>Navigator.pop(ctx),child:const Text('إلغاء')),FilledButton(onPressed:()async{try{await DB.instance.collect(id,int.parse(amount.text),note.text);if(ctx.mounted)Navigator.pop(ctx);if(mounted)setState(load);}catch(e){showMessage(ctx,e.toString());}},child:const Text('حفظ'))]));
  }
  Future<void> editReceipt(Map<String,Object?> receipt) async {
    final amount=TextEditingController(text:(receipt['amount'] as num).toString());
    final note=TextEditingController(text:receipt['note'] as String? ?? '');
    try {
      await showDialog<void>(context:context,builder:(ctx)=>AlertDialog(
        title:const Text('تعديل التحصيل'),
        content:Column(mainAxisSize:MainAxisSize.min,children:[
          TextField(controller:amount,keyboardType:TextInputType.number,decoration:const InputDecoration(labelText:'المبلغ الجديد')),
          TextField(controller:note,decoration:const InputDecoration(labelText:'بيان التحصيل')),
        ]),
        actions:[
          TextButton(onPressed:()=>Navigator.pop(ctx),child:const Text('إلغاء')),
          FilledButton(onPressed:()async{
            final value=int.tryParse(amount.text.trim());
            if(value==null||value<=0){showMessage(ctx,'أدخل مبلغًا صحيحًا أكبر من صفر');return;}
            if(note.text.trim().isEmpty){showMessage(ctx,'اكتب بيان التحصيل');return;}
            try{
              await DB.instance.updateCollection(id,receipt['id'] as int,value,note.text);
              if(ctx.mounted)Navigator.pop(ctx);
              if(mounted)setState(load);
            }catch(e){showMessage(ctx,e.toString().replaceFirst('Exception: ',''));}
          },child:const Text('حفظ التعديل')),
        ],
      ));
    } finally {amount.dispose();note.dispose();}
  }
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(widget.client['name'] as String)),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: receivePayment,
        icon: const Icon(Icons.payments),
        label: const Text('تحصيل'),
      ),
      body: FutureBuilder<Map<String, num>>(
        future: balance,
        builder: (context, snapshot) {
          if (snapshot.hasError) return Center(child: Text('خطأ: ${snapshot.error}'));
          if (!snapshot.hasData) return const Center(child: CircularProgressIndicator());
          final totals = snapshot.data!;
          return ListView(
            padding: const EdgeInsets.all(12),
            children: [
              Card(
                child: ListTile(
                  title: Text('المبيعات: ${money(totals['sales']!)}'),
                  subtitle: Text('المستلم: ${money(totals['paid']!)}'),
                  trailing: Text(
                    'المتبقي: ${money(totals['debt']!)}',
                    style: const TextStyle(color: gold, fontWeight: FontWeight.bold),
                  ),
                ),
              ),
              if ((widget.client['note'] as String? ?? '').isNotEmpty)
                Text('ملاحظات العميل: ${widget.client['note']}'),
              const Text('الفواتير', style: TextStyle(fontWeight: FontWeight.bold)),
              FutureBuilder<List<Map<String, Object?>>>(
                future: invoices,
                builder: (context, invoiceSnapshot) {
                  if (!invoiceSnapshot.hasData) return const SizedBox.shrink();
                  return Column(
                    children: invoiceSnapshot.data!.map((invoice) => Card(child:ListTile(
                      onTap:()=>Navigator.push(context,MaterialPageRoute(builder:(_)=>InvoicePreview(sale:invoice))),
                      leading:const Icon(Icons.receipt_long,color:gold),
                      title: Text('${invoice['invoice']} • ${money(invoice['total'] as num)}'),
                      subtitle: Text(dateLabel(invoice['created'] as String)),
                      trailing:const Icon(Icons.chevron_left),
                    ))).toList(),
                  );
                },
              ),
              const Text('التحصيلات', style: TextStyle(fontWeight: FontWeight.bold)),
              FutureBuilder<List<Map<String, Object?>>>(
                future: receipts,
                builder: (context, receiptSnapshot) {
                  if (!receiptSnapshot.hasData) return const SizedBox.shrink();
                  return Column(
                    children: receiptSnapshot.data!.map((receipt) => ListTile(
                      title: Text(money(receipt['amount'] as num)),
                      subtitle: Text('${receipt['note'] as String? ?? ''}\\n${dateLabel(receipt['created'] as String)}'),
                      trailing: PopupMenuButton<String>(
                        onSelected:(action)async{
                          if(action=='edit'){await editReceipt(receipt);return;}
                          if(action=='delete'){
                            final confirmed=await showDialog<bool>(context:context,builder:(ctx)=>AlertDialog(
                              title:const Text('تأكيد حذف التحصيل'),
                              content:Text('سيتم حذف تحصيل ${money(receipt['amount'] as num)} وإعادة المبلغ إلى الدين المستحق. هل تريد المتابعة؟'),
                              actions:[TextButton(onPressed:()=>Navigator.pop(ctx,false),child:const Text('إلغاء')),FilledButton(onPressed:()=>Navigator.pop(ctx,true),style:FilledButton.styleFrom(backgroundColor:Colors.red),child:const Text('حذف'))],
                            ));
                            if(confirmed!=true)return;
                            try{await DB.instance.deleteCollection(id,receipt['id'] as int);if(mounted)setState(load);}
                            catch(e){if(mounted)showMessage(context,e.toString().replaceFirst('Exception: ',''));}
                          }
                        },
                        itemBuilder:(_)=>const [
                          PopupMenuItem(value:'edit',child:Text('تعديل التحصيل')),
                          PopupMenuItem(value:'delete',child:Text('حذف التحصيل')),
                        ],
                      ),
                    )).toList(),
                  );
                },
              ),
            ],
          );
        },
      ),
    );
  }
}
class ReportsPage extends StatelessWidget{
  const ReportsPage({super.key});
  Future<void> exportPdf(BuildContext context) async {
    try {
    final totals = await DB.instance.totals();
    final rows = await DB.instance.sales();
    final font = await loadArabicPdfFont();
    try {
      final number = (num? value) => NumberFormat('#,##0.##', 'en').format(value ?? 0);
      final tableRows = <pw.TableRow>[
        pw.TableRow(
          decoration: pw.BoxDecoration(color: pdf.PdfColor.fromHex('#2C2924')),
          children: [
            pdfCell('رقم الفاتورة', font, header: true),
            pdfCell('التاريخ', font, header: true),
            pdfCell('الوزن كجم', font, header: true),
            pdfCell('السعر/كجم', font, header: true),
            pdfCell('الإجمالي', font, header: true),
            pdfCell('المدفوع', font, header: true),
          ],
        ),
        ...rows.map((row) => pw.TableRow(children: [
          pdfCell(row['invoice']?.toString() ?? '—', font),
          pdfCell((row['created'] as String).substring(0, 10), font),
          pdfCell(number(row['kg'] as num), font),
          pdfCell(number(row['price'] as num), font),
          pdfCell(number(row['total'] as num), font),
          pdfCell(number(row['paid'] as num), font),
        ])),
      ];

      final doc = pw.Document();
      doc.addPage(pw.MultiPage(
        pageFormat: pdf.PdfPageFormat.a4,
        margin: const pw.EdgeInsets.all(28),
        header: (ctx) => pw.Container(
          alignment: pw.Alignment.centerRight,
          padding: const pw.EdgeInsets.only(bottom: 8),
          child: pdfText('تونة بلس • تقرير الحسابات', font, fontSize: 18, color: pdf.PdfColor.fromHex('#B78B34')),
        ),
        footer: (ctx) => pw.Container(
          alignment: pw.Alignment.center,
          padding: const pw.EdgeInsets.only(top: 8),
          child: pdfText('صفحة ${ctx.pageNumber} من ${ctx.pagesCount}', font, fontSize: 9, align: ShapedTextAlign.center),
        ),
        build: (ctx) => [
          pw.Directionality(
            textDirection: pw.TextDirection.rtl,
            child: pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.stretch,
              children: [
                pw.Container(
                  padding: const pw.EdgeInsets.all(12),
                  decoration: pw.BoxDecoration(
                    color: pdf.PdfColor.fromHex('#F4E8CF'),
                    borderRadius: pw.BorderRadius.circular(8),
                  ),
                  child: pw.Column(
                    crossAxisAlignment: pw.CrossAxisAlignment.stretch,
                    children: [
                      pdfText('ملخص مالي', font, fontSize: 16, color: pdf.PdfColor.fromHex('#27221A')),
                      pw.SizedBox(height: 8),
                      pdfText('إجمالي المبيعات: ${number(totals['sales'])} ر.ي', font),
                      pdfText('المدفوع في الفواتير: ${number(totals['paid'])} ر.ي', font),
                      pdfText('التحصيلات اللاحقة: ${number(totals['collections'])} ر.ي', font),
                      pdfText('الديون المتبقية: ${number(totals['debt'])} ر.ي', font),
                      pdfText('الوزن المباع: ${number(totals['weight'])} كجم', font),
                      pdfText('الربح من المبيعات بعد المصروفات: ${number(totals['netProfit'])} ر.ي • ${(totals['profitFinal'] ?? 0) > 0 ? 'نهائي' : 'غير نهائي بسبب وجود مخزون'}', font, fontSize: 12),
                      pdfText('المخزون الصافي المتبقي: ${number(totals['remainingKg'])} كجم', font),
                      pdfText('قيمة تكلفة المخزون المتبقي: ${number(totals['inventoryCost'])} ر.ي', font),
                      pdfText('إجمالي المصروفات المسجلة: ${number(totals['expenses'])} ر.ي', font),
                      pdfText('المصروفات العامة غير الموزعة على الشحنات: ${number(totals['expensesAllocated'])} ر.ي (تُخصم من الربح الإجمالي، ولا تدخل في ربح الشحنة الفردية)', font),
                      if ((totals['unallocatedSoldKg'] ?? 0) > 0.0001)
                        pdfText('تنبيه: وزن مبيعات غير موزع على المخزون: ${number(totals['unallocatedSoldKg']!)} كجم؛ الربح غير محسوب لوجود نقص.', font, fontSize: 11, color: pdf.PdfColor.fromHex('#B3261E')),
                    ],
                  ),
                ),
                pw.SizedBox(height: 14),
                pdfText('تفاصيل الفواتير', font, fontSize: 15),
                pw.SizedBox(height: 8),
                pw.Table(
                  border: pw.TableBorder.all(color: pdf.PdfColor.fromHex('#D6C6A5'), width: 0.4),
                  columnWidths: {
                    0: const pw.FlexColumnWidth(1.6),
                    1: const pw.FlexColumnWidth(1.2),
                    2: const pw.FlexColumnWidth(0.8),
                    3: const pw.FlexColumnWidth(1.0),
                    4: const pw.FlexColumnWidth(1.1),
                    5: const pw.FlexColumnWidth(1.1),
                  },
                  children: tableRows,
                ),
              ],
            ),
          ),
        ],
      ));
      await Printing.layoutPdf(onLayout: (_) async => await doc.save());
    } finally {
      font.dispose();
    }
    } catch(e) {
      showMessage(context,'تعذر إنشاء تقرير PDF: ${e.toString().replaceFirst('Exception: ','')}');
    }
  }
  @override Widget build(BuildContext context) {
    return FutureBuilder<Map<String, num>>(
      future: DB.instance.totals(),
      builder: (context, snapshot) {
        if (snapshot.hasError) return Center(child: Text('خطأ: ${snapshot.error}'));
        if (!snapshot.hasData) return const Center(child: CircularProgressIndicator());
        final totals = snapshot.data!;
        final labels = <String, String>{
          'sales': 'إجمالي المبيعات',
          'paid': 'مدفوع الفواتير',
          'collections': 'التحصيلات',
          'debt': 'الديون القائمة',
          'weight': 'الوزن المباع',
          'netProfit': (totals['profitReliable']??1)<=0 ? 'الربح غير موثوق (نقص مخزون)' : ((totals['profitFinal']??0)>0 ? 'صافي الربح النهائي' : 'الربح من المبيعات (غير نهائي)'),
          'remainingKg':'المخزون الصافي المتبقي',
          'inventoryCost':'تكلفة المخزون المتبقي',
          'expenses':'إجمالي المصروفات',
          'expensesAllocated':'مصروفات عامة غير موزعة على الشحنات (تُخصم من الربح الإجمالي)',
          'unallocatedSoldKg':'وزن مبيعات غير موزع (مراجعة المخزون)',
        };
        return ListView(
          padding: const EdgeInsets.all(12),
          children: [
            ...labels.entries.map((entry) => Card(
              child: ListTile(
                title: Text(entry.value),
                trailing: Text(entry.key=='weight'||entry.key=='remainingKg'||entry.key=='unallocatedSoldKg'
                    ? '${totals[entry.key]!.toStringAsFixed(3)} كجم'
                    : money(totals[entry.key]!)),
              ),
            )),
            FilledButton.icon(
              onPressed: () => exportPdf(context),
              icon: const Icon(Icons.picture_as_pdf),
              label: const Text('تصدير تقرير PDF'),
            ),
          ],
        );
      },
    );
  }
}
class PrivateCostPage extends StatefulWidget { const PrivateCostPage({super.key}); @override State<PrivateCostPage> createState()=>_PrivateCostPageState(); }
class _PrivateCostPageState extends State<PrivateCostPage> {
  late Future<List<Map<String,Object?>>> entries;
  late Future<List<Map<String,Object?>>> expenseEntries;
  @override void initState(){super.initState();entries=DB.instance.privateBatches();expenseEntries=DB.instance.expenses();}
  void reloadEntries(){entries=DB.instance.privateBatches();expenseEntries=DB.instance.expenses();}
  Future<void> showGlobalInventory() async {
    if(!mounted)return;
    await Navigator.push(context,MaterialPageRoute(builder:(_)=>const FullInventoryPage()));
  }
  Future<void> addEntry() async {
    final batchName = TextEditingController();
    final gross = TextEditingController();
    final price = TextEditingController();
    final net = TextEditingController();
    final purchaseExpense = TextEditingController(text:'0');
    final expenseNote = TextEditingController(text:'نقل/عمال/تجهيز');
    final note = TextEditingController();
    final grossFocus = FocusNode();
    final priceFocus = FocusNode();
    final netFocus = FocusNode();
    final noteFocus = FocusNode();

    try {
      await showDialog<void>(
        context: context,
        builder: (ctx) {
          final media = MediaQuery.of(ctx);
          final availableHeight = media.size.height - media.viewInsets.bottom - 40;
          return Dialog(
            insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: availableHeight > 160 ? availableHeight : media.size.height * 0.7,
              ),
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(20),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Text(
                      'تسجيل شراء تونة (خاص)',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: gold, fontSize: 18, fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(height: 16),
                    TextField(controller: batchName, decoration: const InputDecoration(labelText:'اسم الدفعة (مثال: الدفعة رقم 1)',prefixIcon:Icon(Icons.sell_outlined),border:OutlineInputBorder())),
                    const SizedBox(height: 12),
                    TextField(
                      controller: gross,
                      focusNode: grossFocus,
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      textInputAction: TextInputAction.next,
                      onSubmitted: (_) => FocusScope.of(ctx).requestFocus(priceFocus),
                      decoration: const InputDecoration(
                        labelText: 'الوزن الإجمالي عند الشراء (كجم)',
                        prefixIcon: Icon(Icons.scale),
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: price,
                      focusNode: priceFocus,
                      keyboardType: TextInputType.number,
                      textInputAction: TextInputAction.next,
                      onSubmitted: (_) => FocusScope.of(ctx).requestFocus(netFocus),
                      decoration: const InputDecoration(
                        labelText: 'تكلفة شراء الكيلو (ريال)',
                        prefixIcon: Icon(Icons.payments),
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: net,
                      focusNode: netFocus,
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      textInputAction: TextInputAction.next,
                      onSubmitted: (_) => FocusScope.of(ctx).requestFocus(noteFocus),
                      decoration: const InputDecoration(
                        labelText: 'الوزن الصافي بعد التقطيع (كجم)',
                        prefixIcon: Icon(Icons.inventory_2),
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: purchaseExpense,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(labelText: 'مصاريف هذه الدفعة (ريال) — تضاف لرأس المال', prefixIcon: Icon(Icons.money_off), border: OutlineInputBorder()),
                    ),
                    const SizedBox(height: 8),
                    TextField(
                      controller: expenseNote,
                      decoration: const InputDecoration(labelText: 'بيان المصروفات (اختياري)', prefixIcon: Icon(Icons.notes), border: OutlineInputBorder()),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: note,
                      focusNode: noteFocus,
                      textInputAction: TextInputAction.done,
                      onSubmitted: (_) => FocusScope.of(ctx).unfocus(),
                      decoration: const InputDecoration(
                        labelText: 'ملاحظة (اختياري)',
                        prefixIcon: Icon(Icons.notes),
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 12),
                    const Text(
                      'هذه البيانات خاصة ولا تظهر في فواتير العملاء أو كشوفهم.',
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 12, color: Colors.white70),
                    ),
                    const SizedBox(height: 18),
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton(
                            onPressed: () => Navigator.pop(ctx),
                            child: const Text('إلغاء'),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: FilledButton.icon(
                            icon: const Icon(Icons.save),
                            onPressed: () async {
                              try {
                                await DB.instance.addPrivateBatch(
                                  batchName.text,
                                  double.parse(gross.text.trim()),
                                  int.parse(price.text.trim()),
                                  double.parse(net.text.trim()),
                                  note.text,
                                  batchExpense: int.tryParse(purchaseExpense.text.trim().isEmpty?'0':purchaseExpense.text.trim()) ?? -1,
                                  expenseNote: expenseNote.text,
                                );
                                if (ctx.mounted) Navigator.pop(ctx);
                                if (mounted) setState(reloadEntries);
                              } catch (e) {
                                showMessage(ctx, e.toString().replaceFirst('Exception: ', ''));
                              }
                            },
                            label: const Text('حفظ الشراء'),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      );
    } finally {
      batchName.dispose();
      gross.dispose();
      price.dispose();
      net.dispose();
      purchaseExpense.dispose();
      expenseNote.dispose();
      note.dispose();
      grossFocus.dispose();
      priceFocus.dispose();
      netFocus.dispose();
      noteFocus.dispose();
    }
  }
  Future<void> confirmDeleteBatch(Map<String,Object?> batch) async {
    final name=batch['name']?.toString().trim().isNotEmpty==true
        ? batch['name'].toString().trim()
        : 'دفعة رقم ${batch['id']}';
    final confirmed=await showDialog<bool>(
      context:context,
      builder:(ctx)=>AlertDialog(
        title:const Text('تأكيد حذف الدفعة بالكامل'),
        content:Text('هل أنت متأكد من حذف «$name»؟ سيتم حذف بيانات الشراء ومصروفات هذه الدفعة نهائيًا.\n\nإذا كانت هناك مبيعات مرتبطة بها فلن يسمح النظام بالحذف حفاظًا على الفواتير وحسابات العملاء.'),
        actions:[
          TextButton(onPressed:()=>Navigator.pop(ctx,false),child:const Text('إلغاء')),
          FilledButton(
            onPressed:()=>Navigator.pop(ctx,true),
            style:FilledButton.styleFrom(backgroundColor:Colors.red),
            child:const Text('حذف الدفعة بالكامل'),
          ),
        ],
      ),
    );
    if(confirmed!=true)return;
    try{
      await DB.instance.deletePrivateBatch(batch['id'] as int);
      if(mounted){
        setState(reloadEntries);
        showMessage(context,'تم حذف الدفعة ومصروفاتها المرتبطة.');
      }
    }catch(e){
      if(mounted)showMessage(context,e.toString().replaceFirst('Exception: ',''));
    }
  }
  Future<void> editEntry(Map<String,Object?> row)async{
    final batchName=TextEditingController(text:row['name']?.toString()??'');
    final gross=TextEditingController(text:(row['gross_kg'] as num).toString());
    final price=TextEditingController(text:(row['purchase_price'] as num).toString());
    final net=TextEditingController(text:(row['net_kg'] as num).toString());
    final note=TextEditingController(text:row['note'] as String? ?? '');
    await showDialog<void>(context:context,builder:(ctx)=>AlertDialog(title:const Text('تعديل عملية شراء'),content:SingleChildScrollView(child:Column(mainAxisSize:MainAxisSize.min,children:[
      TextField(controller:batchName,decoration:const InputDecoration(labelText:'اسم الدفعة')),
      TextField(controller:gross,keyboardType:const TextInputType.numberWithOptions(decimal:true),decoration:const InputDecoration(labelText:'الوزن الإجمالي (كجم)')),
      TextField(controller:price,keyboardType:TextInputType.number,decoration:const InputDecoration(labelText:'سعر شراء الكيلو')),
      TextField(controller:net,keyboardType:const TextInputType.numberWithOptions(decimal:true),decoration:const InputDecoration(labelText:'الوزن الصافي (كجم)')),
      TextField(controller:note,decoration:const InputDecoration(labelText:'ملاحظة')),
    ])),actions:[TextButton(onPressed:()=>Navigator.pop(ctx),child:const Text('إلغاء')),FilledButton(onPressed:()async{try{await DB.instance.updatePrivateBatch(row['id'] as int,batchName.text,double.parse(gross.text),int.parse(price.text),double.parse(net.text),note.text);if(ctx.mounted)Navigator.pop(ctx);if(mounted)setState(reloadEntries);}catch(e){showMessage(ctx,e.toString().replaceFirst('Exception: ',''));}},child:const Text('حفظ التعديل'))]));
  }
  Future<void> addBatchExpenseDialog(int batchId) async {
    final amount=TextEditingController(),note=TextEditingController();
    try{
      await showDialog<void>(context:context,builder:(ctx)=>AlertDialog(
        title:const Text('إضافة مصروف للدفعة'),
        content:Column(mainAxisSize:MainAxisSize.min,children:[
          TextField(controller:amount,keyboardType:TextInputType.number,decoration:const InputDecoration(labelText:'المبلغ (ريال)')),
          TextField(controller:note,decoration:const InputDecoration(labelText:'بيان المصروف')),
        ]),
        actions:[TextButton(onPressed:()=>Navigator.pop(ctx),child:const Text('إلغاء')),FilledButton(onPressed:()async{
          final value=int.tryParse(amount.text.trim());
          if(value==null||value<=0){showMessage(ctx,'أدخل مبلغًا صحيحًا');return;}
          if(note.text.trim().isEmpty){showMessage(ctx,'اكتب بيان المصروف');return;}
          try{await DB.instance.addBatchExpense(batchId,value,note.text);if(ctx.mounted)Navigator.pop(ctx);if(mounted)setState(reloadEntries);}
          catch(e){showMessage(ctx,e.toString().replaceFirst('Exception: ',''));}
        },child:const Text('حفظ المصروف'))]
      ));
    }finally{amount.dispose();note.dispose();}
  }
  Future<void> editBatchExpenseDialog(Map<String,Object?> expense) async {
    final amount=TextEditingController(text:(expense['amount'] as num).toString());
    final note=TextEditingController(text:expense['note'] as String? ?? '');
    try{
      await showDialog<void>(context:context,builder:(ctx)=>AlertDialog(title:const Text('تعديل مصروف الدفعة'),content:Column(mainAxisSize:MainAxisSize.min,children:[
        TextField(controller:amount,keyboardType:TextInputType.number,decoration:const InputDecoration(labelText:'المبلغ (ريال)')),
        TextField(controller:note,decoration:const InputDecoration(labelText:'بيان المصروف')),
      ]),actions:[TextButton(onPressed:()=>Navigator.pop(ctx),child:const Text('إلغاء')),FilledButton(onPressed:()async{
        final value=int.tryParse(amount.text.trim());
        if(value==null||value<=0){showMessage(ctx,'أدخل مبلغًا صحيحًا');return;}
        if(note.text.trim().isEmpty){showMessage(ctx,'اكتب بيان المصروف');return;}
        try{await DB.instance.updateBatchExpense(expense['id'] as int,value,note.text);if(ctx.mounted)Navigator.pop(ctx);if(mounted)setState(reloadEntries);}
        catch(e){showMessage(ctx,e.toString().replaceFirst('Exception: ',''));}
      },child:const Text('حفظ'))]));
    }finally{amount.dispose();note.dispose();}
  }
  Future<void> deleteBatchExpenseDialog(Map<String,Object?> expense) async {
    final confirmed=await showDialog<bool>(context:context,builder:(ctx)=>AlertDialog(title:const Text('حذف مصروف الدفعة'),content:Text('هل تريد حذف «${expense['note']}» بقيمة ${money(expense['amount'] as num)}؟'),actions:[
      TextButton(onPressed:()=>Navigator.pop(ctx,false),child:const Text('إلغاء')),
      FilledButton(onPressed:()=>Navigator.pop(ctx,true),style:FilledButton.styleFrom(backgroundColor:Colors.red),child:const Text('حذف'))
    ]));
    if(confirmed==true){await DB.instance.deleteBatchExpense(expense['id'] as int);if(mounted)setState(reloadEntries);}
  }
  Future<void> editExpense(Map<String,Object?> row) async {
    final amount=TextEditingController(text:(row['amount'] as num).toString());
    final note=TextEditingController(text:row['note'] as String? ?? '');
    try{
      await showDialog<void>(context:context,builder:(ctx)=>AlertDialog(
        title:const Text('تعديل المصروف'),
        content:Column(mainAxisSize:MainAxisSize.min,children:[
          TextField(controller:amount,keyboardType:TextInputType.number,decoration:const InputDecoration(labelText:'مبلغ المصروف (ريال)',prefixIcon:Icon(Icons.payments))),
          TextField(controller:note,maxLines:3,decoration:const InputDecoration(labelText:'بيان المصروف',prefixIcon:Icon(Icons.notes))),
        ]),
        actions:[TextButton(onPressed:()=>Navigator.pop(ctx),child:const Text('إلغاء')),FilledButton.icon(icon:const Icon(Icons.save),label:const Text('حفظ التعديل'),onPressed:()async{
          final value=int.tryParse(amount.text.trim());
          if(value==null||value<=0){showMessage(ctx,'أدخل مبلغًا صحيحًا أكبر من صفر');return;}
          if(note.text.trim().isEmpty){showMessage(ctx,'اكتب بيان المصروف لتسهيل المراجعة');return;}
          try{await DB.instance.updateExpense(row['id'] as int,value,note.text);if(ctx.mounted)Navigator.pop(ctx);if(mounted)setState(reloadEntries);}
          catch(e){showMessage(ctx,e.toString().replaceFirst('Exception: ',''));}
        })]
      ));
    }finally{amount.dispose();note.dispose();}
  }
  Future<void> deleteExpense(Map<String,Object?> row) async {
    final confirmed=await showDialog<bool>(context:context,builder:(ctx)=>AlertDialog(
      title:const Text('حذف المصروف'),
      content:Text('هل تريد حذف المصروف «' + (row['note'] as String) + '» بقيمة ' + money(row['amount'] as num) + '؟ سيتم تحديث إجمالي المصروفات والربح تلقائيًا.'),
      actions:[TextButton(onPressed:()=>Navigator.pop(ctx,false),child:const Text('إلغاء')),FilledButton(onPressed:()=>Navigator.pop(ctx,true),style:FilledButton.styleFrom(backgroundColor:Colors.red),child:const Text('حذف'))]
    ));
    if(confirmed!=true)return;
    try{await DB.instance.deleteExpense(row['id'] as int);if(mounted)setState(reloadEntries);}
    catch(e){if(mounted)showMessage(context,e.toString().replaceFirst('Exception: ',''));}
  }
  Future<void> addExpense() async {
    final amount=TextEditingController(),note=TextEditingController();
    try {
      await showDialog<void>(context:context,builder:(ctx)=>AlertDialog(
        title:const Text('تسجيل مصروف خاص'),
        content:SizedBox(width:double.maxFinite,height:MediaQuery.of(ctx).size.height*0.38,
          child:SingleChildScrollView(child:Column(mainAxisSize:MainAxisSize.min,children:[
            TextField(controller:amount,keyboardType:TextInputType.number,decoration:const InputDecoration(labelText:'مبلغ المصروف (ريال)',prefixIcon:Icon(Icons.payments))),
            TextField(controller:note,maxLines:3,decoration:const InputDecoration(labelText:'بيان المصروف / ملاحظات',prefixIcon:Icon(Icons.notes))),
            const SizedBox(height:8),
            const Text('المصروفات خاصة ولا تظهر في فواتير العملاء أو كشوفهم.')
          ]))),
        actions:[TextButton(onPressed:()=>Navigator.pop(ctx),child:const Text('إلغاء')),
          FilledButton.icon(icon:const Icon(Icons.save),onPressed:()async{
            final value=int.tryParse(amount.text.trim());
            if(value==null||value<=0){showMessage(ctx,'أدخل مبلغًا صحيحًا أكبر من صفر');return;}
            if(note.text.trim().isEmpty){showMessage(ctx,'اكتب بيان المصروف لتسهيل المراجعة');return;}
            try{await DB.instance.addExpense(value,note.text);if(ctx.mounted)Navigator.pop(ctx);if(mounted)setState(reloadEntries);}
            catch(e){showMessage(ctx,e.toString().replaceFirst('Exception: ',''));}
          },label:const Text('حفظ المصروف'))]
      ));
    } finally {
      amount.dispose();note.dispose();
    }
  }
  Future<void> exportBatchPdf(Map<String,Object?> purchase) async {
    try{
      final report=await DB.instance.privateBatchStatement(purchase['id'] as int);
      final batch=report['batch'] as Map<String,Object?>;
      final allocations=report['allocations'] as List<Map<String,Object?>>;
      final expenseRows=report['expenseRows'] as List<Map<String,Object?>>;
      final font=await loadArabicPdfFont();
      try{
        final number=(Object? value)=>NumberFormat('#,##0.##','en').format(value is num?value:0);
        final doc=pw.Document();
        doc.addPage(pw.MultiPage(
          pageFormat:pdf.PdfPageFormat.a4,
          margin:const pw.EdgeInsets.all(28),
          header:(ctx)=>pw.Container(alignment:pw.Alignment.centerRight,child:pdfText('تونة بلس • كشف دفعة شراء',font,fontSize:18,color:pdf.PdfColor.fromHex('#B78B34'))),
          footer:(ctx)=>pw.Container(alignment:pw.Alignment.center,child:pdfText('صفحة ${ctx.pageNumber} من ${ctx.pagesCount}',font,fontSize:9,align:ShapedTextAlign.center)),
          build:(ctx)=>[
            pw.Directionality(textDirection:pw.TextDirection.rtl,child:pw.Column(crossAxisAlignment:pw.CrossAxisAlignment.stretch,children:[
              pdfText('دفعة شراء رقم ${batch['id']}',font,fontSize:15),
              pdfText('تاريخ الشراء: ${(batch['created'] as String).substring(0,10)}',font),
              pdfText('الوزن الإجمالي: ${number(batch['gross_kg'])} كجم • الصافي: ${number(report['netKg'])} كجم',font),
              pdfText('تكلفة الشراء الأساسية: ${number(report['cost'])} ر.ي',font),
              pdfText('مصاريف الدفعة: ${number(report['batchExpenses'])} ر.ي',font),
              pdfText('رأس المال: ${number(report['capital'])} ر.ي',font,fontSize:12),
              pdfText('تكلفة الكيلو الصافي: ${number(report['unitCost'])} ر.ي',font),
              pdfText('المباع: ${number(report['soldKg'])} كجم • المتبقي: ${number(report['remainingKg'])} كجم',font),
              pdfText('الإيراد: ${number(report['revenue'])} ر.ي • تكلفة المباع: ${number(report['costOfSold'])} ر.ي',font),
              pdfText('الربح النهائي بعد تصفية الدفعة: ${number(report['profit'])} ر.ي',font,fontSize:12),
              pw.SizedBox(height:12),
              pdfText('تفاصيل المصروفات',font,fontSize:14),
              if(expenseRows.isEmpty)pdfText('لا توجد مصروفات للدفعة.',font),
              if(expenseRows.isNotEmpty)pw.Table(border:pw.TableBorder.all(color:pdf.PdfColor.fromHex('#D6C6A5'),width:0.4),children:[
                pw.TableRow(decoration:pw.BoxDecoration(color:pdf.PdfColor.fromHex('#2C2924')),children:[pdfCell('التاريخ',font,header:true),pdfCell('البيان',font,header:true),pdfCell('المبلغ',font,header:true)]),
                ...expenseRows.map((expense)=>pw.TableRow(children:[
                  pdfCell((expense['created'] as String).substring(0,10),font),
                  pdfCell(expense['note']?.toString()??'—',font),
                  pdfCell(number(expense['amount'])+' ر.ي',font),
                ]))
              ]),
              pw.SizedBox(height:8),
              pdfText('تفاصيل المبيعات',font,fontSize:14),
              pw.Table(border:pw.TableBorder.all(color:pdf.PdfColor.fromHex('#D6C6A5'),width:0.4),children:[
                pw.TableRow(decoration:pw.BoxDecoration(color:pdf.PdfColor.fromHex('#2C2924')),children:[pdfCell('الفاتورة',font,header:true),pdfCell('التاريخ',font,header:true),pdfCell('الوزن',font,header:true),pdfCell('الإيراد',font,header:true)]),
                ...allocations.map((sale)=>pw.TableRow(children:[
                  pdfCell(sale['invoice']?.toString()??'—',font),
                  pdfCell((sale['created'] as String).substring(0,10),font),
                  pdfCell(number(sale['kg'])+' كجم',font),
                  pdfCell(number(sale['revenue'])+' ر.ي',font),
                ]))
              ]),
              if(allocations.isEmpty)pdfText('لا توجد مبيعات مسجلة لهذه الدفعة.',font),
              if((batch['note'] as String? ?? '').isNotEmpty)pdfText('ملاحظة: ${batch['note']}',font),
            ]))
          ],
        ));
        await Printing.layoutPdf(onLayout:(_)async=>await doc.save());
      }finally{font.dispose();}
    }catch(e){if(mounted)showMessage(context,'تعذر تصدير كشف الدفعة: ${e.toString().replaceFirst('Exception: ','')}');}
  }
  Future<void> showBatchStatement(Map<String,Object?> purchase) async {
    try {
      final report=await DB.instance.privateBatchStatement(purchase['id'] as int);
      if(!mounted)return;
      final batch=report['batch'] as Map<String,Object?>;
      final allocations=report['allocations'] as List<Map<String,Object?>>;
      await showDialog<void>(context:context,builder:(ctx)=>AlertDialog(
        title:const Text('كشف شراء مستقل'),
        content:SizedBox(width:double.maxFinite,height:MediaQuery.of(ctx).size.height*0.68,child:SingleChildScrollView(child:Column(crossAxisAlignment:CrossAxisAlignment.stretch,children:[
          Text(batch['name']?.toString().isNotEmpty==true?batch['name'].toString():'دفعة رقم ${batch['id']}',style:const TextStyle(fontSize:18,fontWeight:FontWeight.bold,color:gold)),
          Text('تاريخ الشراء: ${dateLabel(batch['created'] as String)}'),
          if((batch['note'] as String? ?? '').isNotEmpty)Text('ملاحظة: ${batch['note']}'),
          const Divider(),
          Text('الوزن الإجمالي: ${(batch['gross_kg'] as num).toStringAsFixed(2)} كجم'),
          Text('الوزن الصافي: ${(report['netKg'] as num).toStringAsFixed(2)} كجم'),
          Text('تكلفة الشراء: ${money(report['cost'] as num)}'),
          Text('مصاريف الدفعة: ${money(report['batchExpenses'] as num)}'),
          Text('رأس المال الإجمالي للدفعة: ${money(report['capital'] as num)}',style:const TextStyle(fontWeight:FontWeight.bold)),
          Text('تكلفة الكيلو الصافي: ${money(report['unitCost'] as num)}'),
          const Divider(),
          Text('الوزن المباع من هذه الشحنة: ${(report['soldKg'] as num).toStringAsFixed(3)} كجم'),
          Text('المتبقي: ${(report['remainingKg'] as num).toStringAsFixed(3)} كجم'),
          Text('إيرادات المبيعات الموزعة: ${money(report['revenue'] as num)}'),
          Text('تكلفة وزن المباع: ${money(report['costOfSold'] as num)}'),
          Text('مصاريف الدفعة المحملة على الوزن المباع: ${money(report['expenseShare'] as num)}'),
          Text((report['profitReliable'] as bool? ?? false)?((report['profitFinal'] as bool? ?? false)?'الربح النهائي للدفعة بعد بيع كامل الكمية: ${money(report['profit'] as num)}':'الربح المحقق من الكمية المباعة: ${money(report['profit'] as num)} • ما زال هناك مخزون'):'الربح غير محسوب لوجود خلل في توزيع المخزون',style:TextStyle(color:(report['profitReliable'] as bool? ?? false)?gold:Colors.orange,fontWeight:FontWeight.bold)),
          const SizedBox(height:10),
          const Text('مصروفات هذه الدفعة',style:TextStyle(fontWeight:FontWeight.bold)),
          if((report['expenseRows'] as List).isEmpty)const Text('لا توجد مصروفات مسجلة لهذه الدفعة.'),
          ...((report['expenseRows'] as List<Map<String,Object?>>).map((expense)=>Card(child:ListTile(
            dense:true,title:Text(money(expense['amount'] as num)),subtitle:Text('${expense['note']} • ${dateLabel(expense['created'] as String)}'),
            trailing:PopupMenuButton<String>(onSelected:(action){if(action=='edit'){editBatchExpenseDialog(expense);}else if(action=='delete'){deleteBatchExpenseDialog(expense);}},itemBuilder:(_)=>const [PopupMenuItem(value:'edit',child:Text('تعديل')),PopupMenuItem(value:'delete',child:Text('حذف'))]),
          )))),
          const SizedBox(height:8),
          const Text('تفصيل المبيعات الموزعة على الشحنة',style:TextStyle(fontWeight:FontWeight.bold)),
          if(allocations.isEmpty)const Text('لم تُوزع مبيعات على هذه الشحنة بعد.'),
          ...allocations.map((s)=>Card(child:ListTile(
            dense:true,title:Text('${s['invoice']??'فاتورة'} • ${(s['kg'] as num).toStringAsFixed(3)} كجم'),
            subtitle:Text('${dateLabel(s['created'] as String)}\nالإيراد: ${money(s['revenue'] as num)}'),
            isThreeLine:true,
          ))),
          if((report['unallocatedSoldKg'] as num)>0.0001)Text('تنبيه: يوجد وزن مبيعات غير موزع على الشحنات بمقدار ${(report['unallocatedSoldKg'] as num).toStringAsFixed(3)} كجم؛ يلزم مراجعة المخزون قبل اعتماد الربح.',style:const TextStyle(color:Colors.orange,fontWeight:FontWeight.bold)),
            const Text('كل فاتورة مرتبطة بالدفعة التي اخترتها عند البيع. مصروفات الدفعة تدخل في رأس مالها وتكلفتها، ولا يتم خلطها مع الدفعات الأخرى.',style:TextStyle(fontSize:12)),
        ]))),
        actions:[TextButton(onPressed:()=>Navigator.pop(ctx),child:const Text('إغلاق'))],
      ));
    }catch(e){if(mounted)showMessage(context,e.toString().replaceFirst('Exception: ',''));}
  }
  @override Widget build(BuildContext context)=>Scaffold(appBar:AppBar(title:const Text('حسابات الشراء والمصروفات الخاصة')),body:FutureBuilder<List<Map<String,Object?>>>(future:entries,builder:(context,s){
    if(s.hasError)return Center(child:Text('خطأ: ${s.error}'));
    if(!s.hasData)return const Center(child:CircularProgressIndicator());
    final rows=s.data!;
    final gross=rows.fold<num>(0,(a,r)=>a+(r['gross_kg'] as num));
    final net=rows.fold<num>(0,(a,r)=>a+(r['net_kg'] as num));
    final costs=rows.fold<num>(0,(a,r)=>a+(r['total_cost'] as num));
    final loss=gross-net;final eff=net==0?0:costs/net;
    return ListView(padding:const EdgeInsets.fromLTRB(12,12,12,128),children:[
      const Text('بيانات سرية لصاحب المتجر فقط',textAlign:TextAlign.center,style:TextStyle(color:gold,fontWeight:FontWeight.bold)),
      GridView.count(shrinkWrap:true,physics:const NeverScrollableScrollPhysics(),crossAxisCount:2,childAspectRatio:1.5,children:[
        Card(child:ListTile(title:const Text('إجمالي الشراء'),subtitle:Text('${gross.toStringAsFixed(2)} كجم'))),
        Card(child:ListTile(title:const Text('الوزن الصافي'),subtitle:Text('${net.toStringAsFixed(2)} كجم'))),
        Card(child:ListTile(title:const Text('إجمالي رأس المال'),subtitle:Text(money(costs)))),
        Card(child:ListTile(title:const Text('الفاقد'),subtitle:Text('${loss.toStringAsFixed(2)} كجم'))),
      ]),
      Card(child:ListTile(title:const Text('التكلفة الحقيقية للكيلو الصافي'),subtitle:Text(money(eff),style:const TextStyle(color:gold,fontWeight:FontWeight.bold)))),
      Card(child:ListTile(title:const Text('فرق المبيعات المسجلة والمشتريات المسجلة (تقريبي)'),subtitle:FutureBuilder<Map<String,num>>(future:DB.instance.totals(),builder:(context,t){if(!t.hasData)return const Text('...');return Text(money(t.data!['sales']!-costs-(t.data!['expenses']??0)));}))),
      FilledButton.icon(onPressed:addEntry,icon:const Icon(Icons.add),label:const Text('إضافة عملية شراء')),
      const SizedBox(height:8),      OutlinedButton.icon(onPressed:showGlobalInventory,icon:const Icon(Icons.inventory),label:const Text('الجرد الشامل ومقارنة الوزن الفعلي')),
      const SizedBox(height:8),
      FutureBuilder<List<Map<String,Object?>>>(future:expenseEntries,builder:(context,e){
        if(!e.hasData)return const Card(child:ListTile(title:Text('إجمالي المصروفات'),subtitle:Text('جارٍ التحميل...')));
        final expenseTotal=e.data!.fold<num>(0,(sum,row)=>sum+(row['amount'] as num));
        return Column(children:[
          Card(child:ListTile(title:const Text('إجمالي المصروفات العامة القديمة (غير مربوطة بدفعة)'),subtitle:Text(money(expenseTotal),style:const TextStyle(color:gold,fontWeight:FontWeight.bold)))),
          const Padding(padding:EdgeInsets.only(bottom:6),child:Text('مصاريف الشحنات الجديدة تُسجل داخل الدفعة وتظهر في كشفها المستقل.',style:TextStyle(fontSize:12,color:Colors.orange))),
          FilledButton.tonalIcon(onPressed:addExpense,icon:const Icon(Icons.add),label:const Text('إضافة مصروف')),
          if(e.data!.isNotEmpty)const Align(alignment:Alignment.centerRight,child:Text('سجل المصروفات',style:TextStyle(fontWeight:FontWeight.bold))),
            ...e.data!.map((row) {
              return Card(
                child: ListTile(
                  title: Text(money(row['amount'] as num)),
                  subtitle: Text('${row['note']}\n${dateLabel(row['created'] as String)}'),
                  isThreeLine: true,
                  leading: const Icon(Icons.money_off, color: gold),
                  trailing: PopupMenuButton<String>(
                    onSelected: (action) {
                      if (action == 'edit') {
                        editExpense(row);
                      } else if (action == 'delete') {
                        deleteExpense(row);
                      }
                    },
                    itemBuilder: (_) => const [
                      PopupMenuItem(value: 'edit', child: Text('تعديل المصروف')),
                      PopupMenuItem(value: 'delete', child: Text('حذف المصروف')),
                    ],
                    child: const Icon(Icons.more_vert),
                  ),
                ),
              );
            }),
        ]);
      }),
      const Divider(),const Text('سجل المشتريات',style:TextStyle(fontWeight:FontWeight.bold)),
      if(rows.isEmpty)const Padding(padding:EdgeInsets.all(18),child:Text('لم تسجل مشتريات بعد',textAlign:TextAlign.center)),
      ...rows.map((r){final g=r['gross_kg'] as num,n=r['net_kg'] as num,pc=r['purchase_price'] as num,tc=r['total_cost'] as num;return Card(child:ListTile(title:Text('${r['name']?.toString().isNotEmpty==true?r['name']:'دفعة رقم ${r['id']}'} • ${dateLabel(r['created'] as String)}'),subtitle:Text('إجمالي: ${g.toStringAsFixed(2)} كجم • صافي: ${n.toStringAsFixed(2)} كجم • فاقد: ${(g-n).toStringAsFixed(2)} كجم\nشراء الكيلو: ${money(pc)} • الإجمالي: ${money(tc)}'),isThreeLine:true,trailing:Row(mainAxisSize:MainAxisSize.min,children:[IconButton(tooltip:'حذف الدفعة بالكامل',icon:const Icon(Icons.delete_forever,color:Colors.red),onPressed:()=>confirmDeleteBatch(r)),PopupMenuButton<String>(onSelected:(action)async{if(action=='statement'){await showBatchStatement(r);}else if(action=='pdf'){await exportBatchPdf(r);}else if(action=='expense'){await addBatchExpenseDialog(r['id'] as int);}else if(action=='edit'){await editEntry(r);}},itemBuilder:(_)=>const [PopupMenuItem(value:'statement',child:Text('كشف الشحنة والربح')),PopupMenuItem(value:'pdf',child:Text('تصدير كشف الدفعة PDF')),PopupMenuItem(value:'expense',child:Text('إضافة مصروف للدفعة')),PopupMenuItem(value:'edit',child:Text('تعديل عملية الشراء'))],child:const Icon(Icons.more_vert))])));})
    ]);
  }));
}
class FullInventoryPage extends StatefulWidget {
  const FullInventoryPage({super.key});
  @override State<FullInventoryPage> createState()=>_FullInventoryPageState();
}
class _FullInventoryPageState extends State<FullInventoryPage> {
  late Future<void> loading;
  List<Map<String,Object?>> batches=[];
  List<Map<String,Object?>> reports=[];
  Map<String,num> totals={};
  @override void initState(){super.initState();loading=load();}
  Future<void> load() async {
    batches=await DB.instance.batchStocks();
    totals=await DB.instance.totals();
    reports=[];
    for(final b in batches){reports.add(await DB.instance.privateBatchStatement(b['id'] as int));}
  }
  Widget stat(String label,String value,IconData icon,Color accent)=>Card(child:Padding(padding:const EdgeInsets.symmetric(horizontal:12,vertical:14),child:Column(mainAxisAlignment:MainAxisAlignment.center,crossAxisAlignment:CrossAxisAlignment.start,mainAxisSize:MainAxisSize.min,children:[
    Icon(icon,color:accent,size:22),const SizedBox(height:7),Text(label,style:TextStyle(color:Theme.of(context).colorScheme.onSurfaceVariant,fontSize:12,height:1.2),maxLines:2,overflow:TextOverflow.ellipsis),
    const SizedBox(height:7),SizedBox(width:double.infinity,child:FittedBox(fit:BoxFit.scaleDown,alignment:Alignment.centerRight,child:Text(value,style:TextStyle(color:accent,fontSize:16,fontWeight:FontWeight.bold),maxLines:1,softWrap:false))),
  ])));
  @override Widget build(BuildContext context)=>Scaffold(appBar:AppBar(title:const Column(crossAxisAlignment:CrossAxisAlignment.start,mainAxisSize:MainAxisSize.min,children:[Text('الجرد الشامل'),Text('جرد تفصيلي لكل دفعات الشراء',style:TextStyle(fontSize:12,fontWeight:FontWeight.normal))])),body:FutureBuilder<void>(future:loading,builder:(context,s){
    if(s.hasError)return Center(child:Text('تعذر تحميل الجرد: ${s.error}'));
    if(s.connectionState!=ConnectionState.done)return const Center(child:CircularProgressIndicator());
    final gross=batches.fold<num>(0,(sum,b)=>sum+(b['gross_kg'] as num));
    final net=batches.fold<num>(0,(sum,b)=>sum+(b['net_kg'] as num));
    final sold=batches.fold<num>(0,(sum,b)=>sum+(b['sold_kg'] as num));
    final remaining=batches.fold<num>(0,(sum,b)=>sum+(b['remaining_kg'] as num));
    final cost=batches.fold<num>(0,(sum,b)=>sum+(b['total_cost'] as num));
    return ListView(padding:const EdgeInsets.all(12),children:[
      Card(color:const Color(0xFF19384F),child:Padding(padding:const EdgeInsets.all(16),child:Row(children:[const Icon(Icons.inventory_2_rounded,color:gold,size:30),const SizedBox(width:12),Expanded(child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[const Text('الجرد التفصيلي',style:TextStyle(color:Colors.white,fontWeight:FontWeight.bold,fontSize:18)),const SizedBox(height:4),Text('عدد الدفعات: ${batches.length}',style:const TextStyle(color:Colors.white70))]))]))),
      GridView.count(shrinkWrap:true,physics:const NeverScrollableScrollPhysics(),crossAxisCount:2,childAspectRatio:1.12,mainAxisSpacing:10,crossAxisSpacing:10,children:[
        stat('الوزن الإجمالي','${gross.toStringAsFixed(3)} كجم',Icons.scale,Color(0xFF2875A8)),
        stat('الصافي بعد التقطيع','${net.toStringAsFixed(3)} كجم',Icons.cut,Color(0xFF28A6A0)),
        stat('الوزن المباع','${sold.toStringAsFixed(3)} كجم',Icons.shopping_cart,Color(0xFF2875A8)),
        stat('المخزون المتبقي','${remaining.toStringAsFixed(3)} كجم',Icons.inventory,Color(0xFFE39A38)),
        stat('تكلفة الشراء',money(cost),Icons.payments,Color(0xFFE39A38)),
        stat('إيرادات المبيعات',money(totals['sales']??0),Icons.receipt_long,Color(0xFF28A6A0)),
      ]),
      Card(child:Padding(padding:const EdgeInsets.all(14),child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
        const Text('تفاصيل الدفعات — جدول الجرد',style:TextStyle(fontWeight:FontWeight.bold,fontSize:16)),
        const SizedBox(height:5),const Text('اسحب الجدول أفقيًا لعرض الأعمدة الإضافية.',style:TextStyle(fontSize:11,color:Colors.grey)),const SizedBox(height:10),
        if(reports.isEmpty)const Center(child:Padding(padding:EdgeInsets.all(18),child:Text('لا توجد دفعات مسجلة.'))),
        if(reports.isNotEmpty)SingleChildScrollView(scrollDirection:Axis.horizontal,child:DataTable(
          columnSpacing:18,headingRowHeight:48,dataRowMinHeight:52,dataRowMaxHeight:68,headingRowColor:WidgetStateProperty.all(gold.withValues(alpha:0.18)),
          columns:const [DataColumn(label:Text('الدفعة')),DataColumn(label:Text('الصافي كجم')),DataColumn(label:Text('مباع كجم')),DataColumn(label:Text('متبقي كجم')),DataColumn(label:Text('تكلفة المباع')),DataColumn(label:Text('الربح المحقق'))],
          rows:reports.map((report){final batch=report['batch'] as Map<String,Object?>;final reliable=report['profitReliable'] as bool? ?? false;return DataRow(cells:[
            DataCell(Text(batch['name']?.toString().isNotEmpty==true?batch['name'].toString():'دفعة ${batch['id']}')),
            DataCell(Text((report['netKg'] as num).toStringAsFixed(3))),
            DataCell(Text((report['soldKg'] as num).toStringAsFixed(3))),
            DataCell(Text((report['remainingKg'] as num).toStringAsFixed(3))),
            DataCell(Text(money(report['costOfSold'] as num))),
            DataCell(Text(reliable?money(report['profit'] as num):'غير متاح',style:TextStyle(color:reliable?Color(0xFF28A6A0):Colors.orange,fontWeight:FontWeight.bold))),
          ]);}).toList(),
        )),
      ]))),
      Card(child:Padding(padding:const EdgeInsets.all(14),child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
        const Text('ملخص الحسابات',style:TextStyle(fontWeight:FontWeight.bold,fontSize:16)),const SizedBox(height:8),
        Text('تكلفة البضاعة المباعة: ${money(totals['costOfSold']??0)}'),Text('إجمالي المصروفات: ${money(totals['expenses']??0)}'),
        Text('صافي الربح: ${money(totals['netProfit']??0)}',style:const TextStyle(color:Color(0xFF28A6A0),fontWeight:FontWeight.bold)),
      ]))),
      const SizedBox(height:10),SizedBox(width:double.infinity,child:FilledButton.icon(onPressed:()=>Navigator.pop(context),icon:const Icon(Icons.arrow_back),label:const Text('عودة إلى حسابات الشراء'))),
    ]);
  }));
}

class SettingsPage extends StatefulWidget{const SettingsPage({super.key});@override State<SettingsPage> createState()=>_SettingsPageState();}
class _SettingsPageState extends State<SettingsPage>{
  final store=TextEditingController(),phone=TextEditingController(),price=TextEditingController(),bank=TextEditingController(),owner=TextEditingController(),address=TextEditingController();
  @override void initState(){super.initState();load();}
  Future<void> load()async{store.text=await DB.instance.setting('shop','تونة بلس');phone.text=await DB.instance.setting('phone','777521058');price.text=await DB.instance.setting('price','6500');bank.text=await DB.instance.setting('bank','254127488');owner.text=await DB.instance.setting('owner','محمد صالح بن صالح علي الخلاقي');address.text=await DB.instance.setting('address','فوه المتضررين بجانب مسجد هائل خلف البريد');}
  Future<void> save()async{await DB.instance.setSetting('shop',store.text);await DB.instance.setSetting('phone',phone.text);await DB.instance.setSetting('price',price.text);await DB.instance.setSetting('bank',bank.text);await DB.instance.setSetting('owner',owner.text);await DB.instance.setSetting('address',address.text);if(mounted){showMessage(context,'تم حفظ الإعدادات');Navigator.pop(context);}}
  @override Widget build(BuildContext context)=>Scaffold(appBar:AppBar(title:const Text('إعدادات المتجر')),body:SafeArea(child:ListView(padding:const EdgeInsets.fromLTRB(16,16,16,48),children:[
    TextField(controller:store,decoration:const InputDecoration(labelText:'اسم المتجر')),
    TextField(controller:phone,keyboardType:TextInputType.phone,decoration:const InputDecoration(labelText:'رقم التواصل')),
    TextField(controller:price,keyboardType:TextInputType.number,decoration:const InputDecoration(labelText:'سعر الكيلو الافتراضي (قابل للتغيير عند كل بيع)')),
    const SizedBox(height:14),const Text('بيانات الفواتير',style:TextStyle(color:gold,fontSize:18,fontWeight:FontWeight.bold)),
    TextField(controller:bank,keyboardType:TextInputType.number,decoration:const InputDecoration(labelText:'رقم الحساب البنكي')),
    TextField(controller:owner,decoration:const InputDecoration(labelText:'اسم صاحب الحساب')),
    TextField(controller:address,maxLines:2,decoration:const InputDecoration(labelText:'عنوان المتجر')),
    const SizedBox(height:20),OutlinedButton.icon(style:OutlinedButton.styleFrom(minimumSize:const Size.fromHeight(52),padding:const EdgeInsets.symmetric(horizontal:12,vertical:14)),onPressed:()=>Navigator.push(context,MaterialPageRoute(builder:(_)=>const PrivateCostPage())),icon:const Icon(Icons.lock),label:const Text('حسابات الشراء الخاصة (لا تظهر للزبائن)')),const SizedBox(height:12),FilledButton(style:FilledButton.styleFrom(minimumSize:const Size.fromHeight(52)),onPressed:save,child:const Text('حفظ'))
  ])));
}

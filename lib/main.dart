import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:image_picker/image_picker.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:razorpay_flutter/razorpay_flutter.dart';

const String kAppBrandName = 'Tile and Sanitary Hub';

/// शुरुआत के 2 मुख्य टैब
const String kTabDoWork = 'DO_WORK'; // तुमको काम करना है
const String kTabGetWorkDone = 'GET_WORK_DONE'; // काम कराना है

/// सब्सक्रिप्शन व टाइमिंग नियम
const int kFreeTrialDays = 10;
const int kTrialWarningDaysThreshold = 3; // आखिरी 3 दिन में चेतावनी
const int kMonthlyPlanRupees = 100;
const int kMonthlyPlanDays = 30;
const int kAutoDeleteAfterFinalizedMs = 24 * 60 * 60 * 1000; // 24 घंटे

const String kPrefPhoneKey = 'bid_hub_phone';
const String kPrefTrialStartMs = 'trial_start_ms_v1';
const String kPrefPaidUntilMs = 'paid_until_ms_v1';
const String kPrefRazorpayKeyId = 'razorpay_live_key_id_v1';
const String kPrefRazorpayKeyLocked = 'razorpay_live_key_locked_v1';
const String kPrefLocalHistoryList = 'local_finalized_works_history_v1';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();

  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: Brightness.dark,
    ),
  );

  await Firebase.initializeApp(
    options: const FirebaseOptions(
      apiKey: "AIzaSyDummyKeyForEndoworkProductionReady2026",
      appId: "1:999888777666:android:viziaworkapp",
      messagingSenderId: "999888777666",
      projectId: "viziawork",
      databaseURL: "https://viziawork-default-rtdb.firebaseio.com/",
    ),
  );

  runApp(const BidWorkHubApp());
}

class BidWorkHubApp extends StatelessWidget {
  const BidWorkHubApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: kAppBrandName,
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF1E3A8A),
          primary: const Color(0xFF1E3A8A),
          secondary: const Color(0xFF059669),
          surface: const Color(0xFFF8FAFC),
        ),
        scaffoldBackgroundColor: const Color(0xFFF1F5F9),
        appBarTheme: const AppBarTheme(
          backgroundColor: Colors.white,
          elevation: 0.5,
          foregroundColor: Color(0xFF0F172A),
        ),
      ),
      home: const EntryGateScreen(),
    );
  }
}

/// ---------------------------------------------------------------------------
/// 1. 10 दिन फ़्री ट्रायल + ₹100 / 30 दिन सब्सक्रिप्शन सर्विस
/// ---------------------------------------------------------------------------
class SubscriptionService {
  static Future<int> ensureTrialStartMs() async {
    final prefs = await SharedPreferences.getInstance();
    int? startMs = prefs.getInt(kPrefTrialStartMs);
    if (startMs == null || startMs <= 0) {
      startMs = DateTime.now().millisecondsSinceEpoch;
      await prefs.setInt(kPrefTrialStartMs, startMs);
    }
    return startMs;
  }

  static Future<int> getPaidUntilMs() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getInt(kPrefPaidUntilMs) ?? 0;
  }

  static Future<void> activate30DaysPlan() async {
    final prefs = await SharedPreferences.getInstance();
    final int nowMs = DateTime.now().millisecondsSinceEpoch;
    final int currentPaidUntil = prefs.getInt(kPrefPaidUntilMs) ?? 0;
    final int baseMs = currentPaidUntil > nowMs ? currentPaidUntil : nowMs;
    final int nextExpiry =
        baseMs + (kMonthlyPlanDays * 24 * 60 * 60 * 1000);
    await prefs.setInt(kPrefPaidUntilMs, nextExpiry);
  }

  static Future<bool> hasPaidPlanActive() async {
    final int nowMs = DateTime.now().millisecondsSinceEpoch;
    final int paidUntil = await getPaidUntilMs();
    return paidUntil > nowMs;
  }

  static Future<bool> hasActiveAccess() async {
    if (await hasPaidPlanActive()) return true;
    final int nowMs = DateTime.now().millisecondsSinceEpoch;
    final int trialStart = await ensureTrialStartMs();
    final int trialEnd =
        trialStart + (kFreeTrialDays * 24 * 60 * 60 * 1000);
    return nowMs < trialEnd;
  }

  static Future<int> remainingTrialDays() async {
    final int nowMs = DateTime.now().millisecondsSinceEpoch;
    final int trialStart = await ensureTrialStartMs();
    final int trialEnd =
        trialStart + (kFreeTrialDays * 24 * 60 * 60 * 1000);
    if (nowMs >= trialEnd) return 0;
    final int diffMs = trialEnd - nowMs;
    return (diffMs / (24 * 60 * 60 * 1000)).ceil().clamp(0, kFreeTrialDays);
  }

  static Future<bool> shouldShowTrialWarning() async {
    if (await hasPaidPlanActive()) return false;
    final int daysLeft = await remainingTrialDays();
    return daysLeft > 0 && daysLeft <= kTrialWarningDaysThreshold;
  }

  static Future<String> statusLabel() async {
    final int nowMs = DateTime.now().millisecondsSinceEpoch;
    final int paidUntil = await getPaidUntilMs();
    if (paidUntil > nowMs) {
      final int daysLeft =
          ((paidUntil - nowMs) / (24 * 60 * 60 * 1000)).ceil();
      return '₹100 प्लान चालू ($daysLeft दिन बाकी)';
    }
    final int trialDays = await remainingTrialDays();
    if (trialDays > 0) {
      return 'फ़्री ट्रायल ($trialDays/10 दिन बाकी)';
    }
    return '10 दिन ट्रायल समाप्त — पहले सब्सक्रिप्शन लें';
  }
}

/// ---------------------------------------------------------------------------
/// 2. Razorpay Live Key लोकल स्टोरेज (गियर आइकन से सेव व लॉक)
/// ---------------------------------------------------------------------------
class RazorpayKeyStore {
  static Future<bool> isKeyLocked() async {
    final prefs = await SharedPreferences.getInstance();
    final bool locked = prefs.getBool(kPrefRazorpayKeyLocked) ?? false;
    final String key = (prefs.getString(kPrefRazorpayKeyId) ?? '').trim();
    return locked && key.isNotEmpty;
  }

  static Future<String> getKeyId() async {
    final prefs = await SharedPreferences.getInstance();
    return (prefs.getString(kPrefRazorpayKeyId) ?? '').trim();
  }

  static Future<bool> saveAndHideGear(String rawKeyId) async {
    final String clean = rawKeyId.trim();
    if (clean.isEmpty) return false;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(kPrefRazorpayKeyId, clean);
    await prefs.setBool(kPrefRazorpayKeyLocked, true);
    return true;
  }
}

/// ---------------------------------------------------------------------------
/// 3. लोकल हिस्ट्री स्टोरेज (बिड फाइनल होने पर सेव)
/// ---------------------------------------------------------------------------
class LocalWorkHistoryStore {
  static Future<void> saveFinalizedWork(
    Map<String, dynamic> workMap, {
    required String roleTag,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    final List<String> rawList =
        prefs.getStringList(kPrefLocalHistoryList) ?? <String>[];

    final String workId = (workMap['id'] ?? '').toString();
    final Map<String, dynamic> entry = {
      ...workMap,
      'historyRole': roleTag,
      'savedLocallyAt': DateTime.now().millisecondsSinceEpoch,
    };

    final List<String> updated = [];
    for (final itemStr in rawList) {
      try {
        final decoded = jsonDecode(itemStr);
        if (decoded is Map && workId.isNotEmpty && decoded['id'] == workId) {
          continue;
        }
      } catch (_) {}
      updated.add(itemStr);
    }

    updated.insert(0, jsonEncode(entry));
    await prefs.setStringList(kPrefLocalHistoryList, updated);
  }

  static Future<List>> getAllWorks() async {
    final prefs = await SharedPreferences.getInstance();
    final List<String> rawList =
        prefs.getStringList(kPrefLocalHistoryList) ?? <String>[];
    final List> result = [];
    for (final itemStr in rawList) {
      try {
        final decoded = jsonDecode(itemStr);
        if (decoded is Map) {
          result.add(Map<String, dynamic>.from(decoded));
        }
      } catch (_) {}
    }
    return result;
  }
}

/// ---------------------------------------------------------------------------
/// 4. सीधा ₹100 Razorpay गेटवे हेल्पर
/// ---------------------------------------------------------------------------
class DirectRazorpayCheckout {
  final Razorpay _razorpay = Razorpay();
  VoidCallback? _onSuccess;
  void Function(String)? _onError;

  void init({
    required VoidCallback onSuccess,
    void Function(String message)? onError,
  }) {
    _onSuccess = onSuccess;
    _onError = onError;
    _razorpay.on(Razorpay.EVENT_PAYMENT_SUCCESS, _handleSuccess);
    _razorpay.on(Razorpay.EVENT_PAYMENT_ERROR, _handleError);
    _razorpay.on(Razorpay.EVENT_EXTERNAL_WALLET, _handleExternalWallet);
  }

  void dispose() {
    _razorpay.clear();
  }

  void _handleSuccess(PaymentSuccessResponse response) async {
    await SubscriptionService.activate30DaysPlan();
    _onSuccess?.call();
  }

  void _handleError(PaymentFailureResponse response) {
    _onError?.call(response.message ?? 'पेमेंट पूरा नहीं हो सका।');
  }

  void _handleExternalWallet(ExternalWalletResponse response) {}

  Future<void> openRupees100Gateway({
    required BuildContext context,
    String phone = '',
    String name = '',
  }) async {
    final String liveKey = await RazorpayKeyStore.getKeyId();
    if (liveKey.isEmpty) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'पहले गियर आइकन (⚙️) से Razorpay Live Key ID सेव करें।',
            ),
            backgroundColor: Colors.red,
          ),
        );
      }
      return;
    }

    final options = {
      'key': liveKey,
      'amount': kMonthlyPlanRupees * 100, // ₹100 = 10000 paise
      'currency': 'INR',
      'name': kAppBrandName,
      'description': '₹100 / महीना (30 दिन सब्सक्रिप्शन)',
      'prefill': {
        'contact': phone,
        'name': name,
      },
      'theme': {
        'color': '#1E3A8A',
      },
    };

    try {
      _razorpay.open(options);
    } catch (e) {
      _onError?.call('पेमेंट गेटवे नहीं खुल सका: $e');
    }
  }
}

/// ---------------------------------------------------------------------------
/// 5. फुल-स्क्रीन सब्सक्रिप्शन लॉक बैनर (बिना सब्सक्रिप्शन ऐप नहीं खुलेगा)
/// ---------------------------------------------------------------------------
class SubscriptionLockedFullScreen extends StatefulWidget {
  final HubUserModel? user;
  final VoidCallback onUnlocked;

  const SubscriptionLockedFullScreen({
    super.key,
    this.user,
    required this.onUnlocked,
  });

  @override
  State<SubscriptionLockedFullScreen> createState() =>
      _SubscriptionLockedFullScreenState();
}

class _SubscriptionLockedFullScreenState
    extends State<SubscriptionLockedFullScreen> {
  final DirectRazorpayCheckout _checkout = DirectRazorpayCheckout();

  @override
  void initState() {
    super.initState();
    _checkout.init(
      onSuccess: () {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('₹100 पेमेंट सफल! 30 दिन का सब्सक्रिप्शन चालू हो गया।'),
            backgroundColor: Color(0xFF059669),
          ),
        );
        widget.onUnlocked();
      },
      onError: (msg) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(msg), backgroundColor: Colors.red),
        );
      },
    );
  }

  @override
  void dispose() {
    _checkout.dispose();
    super.dispose();
  }

  Future<void> _openHistory() async {
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => const LocalWorkHistoryScreen()),
    );
  }

  Future<void> _resetUserId() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(kPrefPhoneKey);
    if (!mounted) return;
    Navigator.pushAndRemoveUntil(
      context,
      MaterialPageRoute(builder: (_) => const InitialTwoTabsScreen()),
      (_) => false,
    );
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      child: Scaffold(
        backgroundColor: const Color(0xFF0F172A),
        appBar: AppBar(
          backgroundColor: const Color(0xFF0F172A),
          foregroundColor: Colors.white,
          elevation: 0,
          title: const Text(
            kAppBrandName,
            style: TextStyle(fontWeight: FontWeight.w900, fontSize: 18),
          ),
          actions: [
            const OneTimeRazorpayGearAction(),
            IconButton(
              tooltip: 'पुराने काम (लोकल)',
              onPressed: _openHistory,
              icon: const Icon(Icons.history_rounded, color: Colors.white70),
            ),
            if (widget.user != null)
              IconButton(
                tooltip: 'ID बदलें',
                onPressed: _resetUserId,
                icon: const Icon(Icons.logout_rounded, color: Colors.white70),
              ),
          ],
        ),
        body: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(20),
              child: Container(
                width: double.infinity,
                padding: const EdgeInsets.all(22),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(24),
                  border: Border.all(color: const Color(0xFFEF4444), width: 2),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 72,
                      height: 72,
                      decoration: BoxDecoration(
                        color: const Color(0xFFFEF2F2),
                        shape: BoxShape.circle,
                        border: Border.all(
                            color: const Color(0xFFEF4444), width: 1.5),
                      ),
                      child: const Icon(
                        Icons.lock_rounded,
                        size: 38,
                        color: Color(0xFFDC2626),
                      ),
                    ),
                    const SizedBox(height: 16),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 5),
                      decoration: BoxDecoration(
                        color: const Color(0xFFFEF2F2),
                        borderRadius: BorderRadius.circular(20),
                      ),
                      child: const Text(
                        'चेतावनी: 10 दिन फ़्री ट्रायल पूरा हो गया',
                        style: TextStyle(
                          color: Color(0xFFB91C1C),
                          fontWeight: FontWeight.w800,
                          fontSize: 12,
                        ),
                      ),
                    ),
                    const SizedBox(height: 14),
                    const Text(
                      'पहले सब्सक्रिप्शन लें, बाद में ऐप चलाएं',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 22,
                        fontWeight: FontWeight.w900,
                        color: Color(0xFF0F172A),
                      ),
                    ),
                    const SizedBox(height: 10),
                    const Text(
                      'आपका 10 दिन का फ़्री समय समाप्त हो चुका है। जब तक ₹100 / महीना (30 दिन) सब्सक्रिप्शन नहीं लिया जाएगा, तब तक ऐप के काम और बिड सेक्शन बंद रहेंगे।',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 13.5,
                        color: Color(0xFF475569),
                        height: 1.5,
                      ),
                    ),
                    const SizedBox(height: 18),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: const Color(0xFFF0FDF4),
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(color: const Color(0xFF86EFAC)),
                      ),
                      child: const Column(
                        children: [
                          Text(
                            'मासिक प्लान: ₹100 / 30 दिन',
                            style: TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.w900,
                              color: Color(0xFF065F46),
                            ),
                          ),
                          SizedBox(height: 4),
                          Text(
                            'पेमेंट होते ही पूरा ऐप तुरंत 30 दिन के लिए खुल जाएगा',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              color: Color(0xFF047857),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 20),
                    SizedBox(
                      width: double.infinity,
                      child: ElevatedButton.icon(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: const Color(0xFF059669),
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(vertical: 16),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                          ),
                        ),
                        onPressed: () => _checkout.openRupees100Gateway(
                          context: context,
                          phone: widget.user?.phone ?? '',
                          name: widget.user?.name ?? '',
                        ),
                        icon: const Icon(Icons.payment_rounded, size: 22),
                        label: const Text(
                          '₹100 सब्सक्रिप्शन लें (पेमेंट खोलें)',
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w900,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

Uint8List? _decodeBase64Image(String raw) {
  final String trimmed = raw.trim();
  if (trimmed.isEmpty) return null;
  try {
    final String cleanBase64 =
        trimmed.contains(',') ? trimmed.split(',').last.trim() : trimmed;
    return base64Decode(cleanBase64);
  } catch (_) {
    return null;
  }
}

Future<List<String>> _pickMultipleImagesAsBase64() async {
  final ImagePicker picker = ImagePicker();
  final List<XFile> pickedList = await picker.pickMultiImage(
    maxWidth: 800,
    imageQuality: 55,
  );
  if (pickedList.isEmpty) return [];

  final List<String> encoded = [];
  for (final XFile xfile in pickedList) {
    try {
      final Uint8List bytes = await xfile.readAsBytes();
      if (bytes.isNotEmpty) {
        encoded.add(base64Encode(bytes));
      }
    } catch (_) {}
  }
  return encoded;
}

Widget _buildBase64Thumb({
  required String base64Str,
  required double width,
  required double height,
  required Widget fallback,
}) {
  final Uint8List? bytes = _decodeBase64Image(base64Str);
  if (bytes == null || bytes.isEmpty) {
    return fallback;
  }
  return Image.memory(
    bytes,
    width: width,
    height: height,
    fit: BoxFit.cover,
    gaplessPlayback: true,
    errorBuilder: (_, __, ___) => fallback,
  );
}

void _openZoomablePhotosViewer({
  required BuildContext context,
  required List<String> photos,
  int initialIndex = 0,
}) {
  if (photos.isEmpty) return;
  final int safeIndex = initialIndex.clamp(0, photos.length - 1);

  Navigator.push(
    context,
    MaterialPageRoute(
      builder: (_) => _ZoomablePhotoGalleryScreen(
        photos: photos,
        initialIndex: safeIndex,
      ),
    ),
  );
}

class _ZoomablePhotoGalleryScreen extends StatefulWidget {
  final List<String> photos;
  final int initialIndex;

  const _ZoomablePhotoGalleryScreen({
    required this.photos,
    required this.initialIndex,
  });

  @override
  State<_ZoomablePhotoGalleryScreen> createState() =>
      _ZoomablePhotoGalleryScreenState();
}

class _ZoomablePhotoGalleryScreenState
    extends State<_ZoomablePhotoGalleryScreen> {
  late final PageController _pageCtrl;
  late int _currentIdx;

  @override
  void initState() {
    super.initState();
    _currentIdx = widget.initialIndex;
    _pageCtrl = PageController(initialPage: _currentIdx);
  }

  @override
  void dispose() {
    _pageCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: Text(
          'फ़ोटो ${_currentIdx + 1} / ${widget.photos.length} (ज़ूम इन/आउट करें)',
          style: const TextStyle(fontSize: 15),
        ),
      ),
      body: PageView.builder(
        controller: _pageCtrl,
        itemCount: widget.photos.length,
        onPageChanged: (i) => setState(() => _currentIdx = i),
        itemBuilder: (context, index) {
          final Uint8List? bytes = _decodeBase64Image(widget.photos[index]);
          if (bytes == null || bytes.isEmpty) {
            return const Center(
              child: Text('फ़ोटो नहीं खुल सकी',
                  style: TextStyle(color: Colors.white)),
            );
          }
          return InteractiveViewer(
            minScale: 0.8,
            maxScale: 5.0,
            panEnabled: true,
            scaleEnabled: true,
            child: Center(
              child: Image.memory(
                bytes,
                fit: BoxFit.contain,
              ),
            ),
          );
        },
      ),
    );
  }
}

String _cleanPhoneNumber(String rawPhone) {
  final String digits = rawPhone.replaceAll(RegExp(r'[^0-9]'), '');
  if (digits.length == 10) {
    return '91$digits';
  }
  return digits;
}

String _normalizePhoneKey(String rawPhone) {
  final String digits = rawPhone.replaceAll(RegExp(r'[^0-9]'), '');
  if (digits.length > 10 && digits.startsWith('91')) {
    return digits.substring(digits.length - 10);
  }
  return digits;
}

String _tabTitle(String tabType) {
  return tabType == kTabDoWork ? 'तुमको काम करना है' : 'काम कराना है';
}

class HubUserModel {
  final String phone;
  final String password;
  final String address;
  final String entryCategory;
  final String roleTitle;
  final String name;
  final bool canBid;
  final int createdAt;

  HubUserModel({
    required this.phone,
    required this.password,
    required this.address,
    required this.entryCategory,
    required this.roleTitle,
    required this.name,
    required this.canBid,
    required this.createdAt,
  });

  Map<String, dynamic> toMap() {
    return {
      'phone': phone,
      'password': password,
      'address': address,
      'entryCategory': entryCategory,
      'roleTitle': roleTitle,
      'name': name,
      'canBid': canBid,
      'createdAt': createdAt,
    };
  }

  factory HubUserModel.fromMap(String key, Map<dynamic, dynamic> map) {
    final String entryCat = (map['entryCategory'] ?? kTabGetWorkDone).toString();
    final bool bidder = map['canBid'] == true || entryCat == kTabDoWork;

    return HubUserModel(
      phone: _normalizePhoneKey(key),
      password: (map['password'] ?? '').toString(),
      address: (map['address'] ?? '').toString(),
      entryCategory: entryCat,
      roleTitle:
          (map['roleTitle'] ?? (bidder ? 'काम करने वाला' : 'मालिक')).toString(),
      name: (map['name'] ?? '').toString(),
      canBid: bidder,
      createdAt: (map['createdAt'] is int)
          ? map['createdAt'] as int
          : int.tryParse(map['createdAt']?.toString() ?? '0') ?? 0,
    );
  }
}

class WorkPostModel {
  final String id;
  final String customerPhone;
  final String customerName;
  final String customerAddress;
  final String title;
  final String description;
  final String budgetHint;
  final List<String> photoList;
  final String status; // OPEN | FINALIZED
  final String finalBidderPhone;
  final String finalBidderName;
  final double finalAmount;
  final int finalizedAt; // बिड कन्फ़र्म होने का समय (ms)
  final int createdAt;

  WorkPostModel({
    required this.id,
    required this.customerPhone,
    required this.customerName,
    required this.customerAddress,
    required this.title,
    required this.description,
    required this.budgetHint,
    required this.photoList,
    required this.status,
    this.finalBidderPhone = '',
    this.finalBidderName = '',
    this.finalAmount = 0,
    this.finalizedAt = 0,
    required this.createdAt,
  });

  String get firstPhoto => photoList.isNotEmpty ? photoList.first : '';

  bool get isExpired24Hours {
    if (status != 'FINALIZED' || finalizedAt <= 0) return false;
    return (DateTime.now().millisecondsSinceEpoch - finalizedAt) >=
        kAutoDeleteAfterFinalizedMs;
  }

  Map<String, dynamic> toMap() {
    return {
      'id': id,
      'customerPhone': customerPhone,
      'customerName': customerName,
      'customerAddress': customerAddress,
      'title': title,
      'description': description,
      'budgetHint': budgetHint,
      'photoList': photoList,
      'photoBase64': firstPhoto,
      'status': status,
      'finalBidderPhone': finalBidderPhone,
      'finalBidderName': finalBidderName,
      'finalAmount': finalAmount,
      'finalizedAt': finalizedAt,
      'createdAt': createdAt,
    };
  }

  factory WorkPostModel.fromMap(String id, Map<dynamic, dynamic> map) {
    final List<String> parsedPhotos = [];
    final dynamic rawList = map['photoList'];
    if (rawList is List) {
      for (final item in rawList) {
        final s = (item ?? '').toString().trim();
        if (s.isNotEmpty) parsedPhotos.add(s);
      }
    } else if (rawList is Map) {
      rawList.forEach((_, v) {
        final s = (v ?? '').toString().trim();
        if (s.isNotEmpty) parsedPhotos.add(s);
      });
    }
    if (parsedPhotos.isEmpty) {
      final legacy = (map['photoBase64'] ?? '').toString().trim();
      if (legacy.isNotEmpty) parsedPhotos.add(legacy);
    }

    return WorkPostModel(
      id: id,
      customerPhone: _normalizePhoneKey((map['customerPhone'] ?? '').toString()),
      customerName: (map['customerName'] ?? 'ग्राहक').toString(),
      customerAddress: (map['customerAddress'] ?? '').toString(),
      title: (map['title'] ?? 'काम').toString(),
      description: (map['description'] ?? '').toString(),
      budgetHint: (map['budgetHint'] ?? '').toString(),
      photoList: parsedPhotos,
      status: (map['status'] ?? 'OPEN').toString(),
      finalBidderPhone:
          _normalizePhoneKey((map['finalBidderPhone'] ?? '').toString()),
      finalBidderName: (map['finalBidderName'] ?? '').toString(),
      finalAmount: (map['finalAmount'] is num)
          ? (map['finalAmount'] as num).toDouble()
          : double.tryParse(map['finalAmount']?.toString() ?? '0') ?? 0,
      finalizedAt: (map['finalizedAt'] is int)
          ? map['finalizedAt'] as int
          : int.tryParse(map['finalizedAt']?.toString() ?? '0') ?? 0,
      createdAt: (map['createdAt'] is int)
          ? map['createdAt'] as int
          : int.tryParse(map['createdAt']?.toString() ?? '0') ?? 0,
    );
  }
}

class BidOfferModel {
  final String id;
  final String bidderPhone;
  final String bidderName;
  final String bidderRole;
  final double bidAmount;
  final String note;
  final int createdAt;

  BidOfferModel({
    required this.id,
    required this.bidderPhone,
    required this.bidderName,
    required this.bidderRole,
    required this.bidAmount,
    required this.note,
    required this.createdAt,
  });

  Map<String, dynamic> toMap() {
    return {
      'bidderPhone': bidderPhone,
      'bidderName': bidderName,
      'bidderRole': bidderRole,
      'bidAmount': bidAmount,
      'note': note,
      'createdAt': createdAt,
    };
  }

  factory BidOfferModel.fromMap(String id, Map<dynamic, dynamic> map) {
    return BidOfferModel(
      id: id,
      bidderPhone: _normalizePhoneKey((map['bidderPhone'] ?? '').toString()),
      bidderName: (map['bidderName'] ?? 'काम करने वाला').toString(),
      bidderRole: (map['bidderRole'] ?? 'काम करने वाला').toString(),
      bidAmount: (map['bidAmount'] is num)
          ? (map['bidAmount'] as num).toDouble()
          : double.tryParse(map['bidAmount']?.toString() ?? '0') ?? 0,
      note: (map['note'] ?? '').toString(),
      createdAt: (map['createdAt'] is int)
          ? map['createdAt'] as int
          : int.tryParse(map['createdAt']?.toString() ?? '0') ?? 0,
    );
  }
}

Future<void> _openWhatsAppContact(BuildContext context, String phone) async {
  final String wa = _cleanPhoneNumber(phone);
  if (wa.isEmpty) return;
  final Uri uri = Uri.parse('https://wa.me/$wa');
  if (!await launchUrl(uri, mode: LaunchMode.externalApplication) &&
      context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('WhatsApp नहीं खुल सका।')),
    );
  }
}

/// ---------------------------------------------------------------------------
/// गियर आइकन (⚙️) — Razorpay Live Key सेव करते ही गायब हो जाएगा
/// ---------------------------------------------------------------------------
class OneTimeRazorpayGearAction extends StatefulWidget {
  final VoidCallback? onSaved;
  const OneTimeRazorpayGearAction({super.key, this.onSaved});

  @override
  State<OneTimeRazorpayGearAction> createState() =>
      _OneTimeRazorpayGearActionState();
}

class _OneTimeRazorpayGearActionState extends State<OneTimeRazorpayGearAction> {
  bool _visible = false;
  bool _checked = false;

  @override
  void initState() {
    super.initState();
    _loadState();
  }

  Future<void> _loadState() async {
    final bool locked = await RazorpayKeyStore.isKeyLocked();
    if (!mounted) return;
    setState(() {
      _visible = !locked;
      _checked = true;
    });
  }

  Future<void> _openSetupDialog() async {
    final ctrl = TextEditingController();
    final bool? saved = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: const Text('Razorpay Live Key सेट करें'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'एक बार सेव करने के बाद यह गियर आइकन हट जाएगा। कृपया अपनी Live Key ID (rzp_live_...) डालें।',
              style: TextStyle(fontSize: 13),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: ctrl,
              decoration: const InputDecoration(
                labelText: 'Razorpay Key ID',
                hintText: 'rzp_live_xxxxxxxxxxxx',
                border: OutlineInputBorder(),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('रद्द करें'),
          ),
          ElevatedButton(
            onPressed: () async {
              final ok = await RazorpayKeyStore.saveAndHideGear(ctrl.text);
              if (!ok) return;
              if (ctx.mounted) Navigator.pop(ctx, true);
            },
            child: const Text('सेव करें'),
          ),
        ],
      ),
    );
    ctrl.dispose();

    if (saved == true && mounted) {
      setState(() => _visible = false);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Razorpay Live Key सेव हो गई — गियर आइकन हट गया।'),
        ),
      );
      widget.onSaved?.call();
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_checked || !_visible) return const SizedBox.shrink();
    return IconButton(
      tooltip: 'Razorpay Live Key सेट करें',
      onPressed: _openSetupDialog,
      icon: const Icon(Icons.settings_rounded, color: Color(0xFF1E3A8A)),
    );
  }
}

/// ---------------------------------------------------------------------------
/// लोकल स्टोरेज में सेव पुराने काम देखने की स्क्रीन
/// ---------------------------------------------------------------------------
class LocalWorkHistoryScreen extends StatefulWidget {
  const LocalWorkHistoryScreen({super.key});

  @override
  State<LocalWorkHistoryScreen> createState() => _LocalWorkHistoryScreenState();
}

class _LocalWorkHistoryScreenState extends State<LocalWorkHistoryScreen> {
  List> _items = [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _loadHistory();
  }

  Future<void> _loadHistory() async {
    final List> list =
        await LocalWorkHistoryStore.getAllWorks();
    if (!mounted) return;
    setState(() {
      _items = list;
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('पुराने काम (लोकल स्टोरेज)')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _items.isEmpty
              ? const Center(
                  child: Padding(
                    padding: EdgeInsets.all(24),
                    child: Text(
                      'अभी आपके फ़ोन के लोकल स्टोरेज में कोई कन्फ़र्म काम सेव नहीं है। बिड कन्फ़र्म होते ही काम यहाँ सेव हो जाएगा।',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: Color(0xFF475569)),
                    ),
                  ),
                )
              : ListView.builder(
                  padding: const EdgeInsets.all(12),
                  itemCount: _items.length,
                  itemBuilder: (context, idx) {
                    final item = _items[idx];
                    final post = WorkPostModel.fromMap(
                      (item['id'] ?? 'local_$idx').toString(),
                      item,
                    );
                    final String roleTag =
                        (item['historyRole'] ?? '').toString();
                    return Card(
                      margin: const EdgeInsets.only(bottom: 12),
                      color: Colors.white,
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                ClipRRect(
                                  borderRadius: BorderRadius.circular(10),
                                  child: _buildBase64Thumb(
                                    base64Str: post.firstPhoto,
                                    width: 64,
                                    height: 64,
                                    fallback: Container(
                                      width: 64,
                                      height: 64,
                                      color: const Color(0xFFE2E8F0),
                                      child: const Icon(Icons.history_rounded),
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        post.title,
                                        style: const TextStyle(
                                          fontSize: 16,
                                          fontWeight: FontWeight.w800,
                                        ),
                                      ),
                                      Text(
                                        'फाइनल राशि: ₹${post.finalAmount.toStringAsFixed(0)} • ${post.finalBidderName}',
                                        style: const TextStyle(
                                          fontSize: 13,
                                          fontWeight: FontWeight.w700,
                                          color: Color(0xFF059669),
                                        ),
                                      ),
                                      Text(
                                        'ग्राहक: ${post.customerName} (${post.customerPhone}) • ${post.customerAddress}',
                                        style: const TextStyle(
                                          fontSize: 12,
                                          color: Color(0xFF475569),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                            if (roleTag.isNotEmpty) ...[
                              const SizedBox(height: 6),
                              Text(
                                'रिकॉर्ड प्रकार: $roleTag',
                                style: const TextStyle(
                                    fontSize: 11, color: Color(0xFF64748B)),
                              ),
                            ],
                          ],
                        ),
                      ),
                    );
                  },
                ),
    );
  }
}

class EntryGateScreen extends StatefulWidget {
  const EntryGateScreen({super.key});

  @override
  State<EntryGateScreen> createState() => _EntryGateScreenState();
}

class _EntryGateScreenState extends State<EntryGateScreen> {
  bool _checking = true;
  bool _lockedBySubscription = false;
  HubUserModel? _loadedUser;

  @override
  void initState() {
    super.initState();
    _checkUserAndSubscription();
  }

  Future<void> _checkUserAndSubscription() async {
    setState(() => _checking = true);
    await SubscriptionService.ensureTrialStartMs();
    await Future.delayed(const Duration(milliseconds: 200));

    final prefs = await SharedPreferences.getInstance();
    final phone = _normalizePhoneKey(prefs.getString(kPrefPhoneKey) ?? '');
    HubUserModel? userObj;

    if (phone.isNotEmpty) {
      try {
        final snap = await FirebaseDatabase.instance
            .ref()
            .child('bid_hub_users')
            .child(phone)
            .get();
        if (snap.exists && snap.value is Map) {
          userObj =
              HubUserModel.fromMap(phone, snap.value as Map<dynamic, dynamic>);
        }
      } catch (_) {}
    }

    final bool hasAccess = await SubscriptionService.hasActiveAccess();
    if (!mounted) return;

    if (!hasAccess) {
      setState(() {
        _loadedUser = userObj;
        _lockedBySubscription = true;
        _checking = false;
      });
      return;
    }

    if (userObj != null) {
      Navigator.pushReplacement(
        context,
        MaterialPageRoute(
          builder: (_) => WorkBidsDashboardScreen(currentUser: userObj!),
        ),
      );
      return;
    }

    Navigator.pushReplacement(
      context,
      MaterialPageRoute(builder: (_) => const InitialTwoTabsScreen()),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_checking) {
      return const Scaffold(
        backgroundColor: Color(0xFF1E3A8A),
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.gavel_rounded, size: 62, color: Colors.white),
              SizedBox(height: 12),
              Text(
                kAppBrandName,
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 23,
                  fontWeight: FontWeight.w900,
                ),
              ),
              SizedBox(height: 18),
              CircularProgressIndicator(color: Colors.white),
            ],
          ),
        ),
      );
    }

    if (_lockedBySubscription) {
      return SubscriptionLockedFullScreen(
        user: _loadedUser,
        onUnlocked: _checkUserAndSubscription,
      );
    }

    return const InitialTwoTabsScreen();
  }
}

class InitialTwoTabsScreen extends StatefulWidget {
  const InitialTwoTabsScreen({super.key});

  @override
  State<InitialTwoTabsScreen> createState() => _InitialTwoTabsScreenState();
}

class _InitialTwoTabsScreenState extends State<InitialTwoTabsScreen> {
  bool _hasAccess = true;

  @override
  void initState() {
    super.initState();
    _checkAccess();
  }

  Future<void> _checkAccess() async {
    final active = await SubscriptionService.hasActiveAccess();
    if (!mounted) return;
    setState(() => _hasAccess = active);
  }

  void _openCreateIdForm(BuildContext context, String tabType) {
    if (!_hasAccess) {
      setState(() {});
      return;
    }
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => CreateIdScreen(selectedTab: tabType),
      ),
    );
  }

  Widget _tabCard({
    required BuildContext context,
    required String tabType,
    required String title,
    required String subtitle,
    required IconData icon,
    required Color color,
  }) {
    return Material(
      color: Colors.white,
      borderRadius: BorderRadius.circular(20),
      elevation: 2,
      child: InkWell(
        borderRadius: BorderRadius.circular(20),
        onTap: () => _openCreateIdForm(context, tabType),
        child: Container(
          padding: const EdgeInsets.all(22),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: color.withOpacity(0.4), width: 1.5),
          ),
          child: Row(
            children: [
              Container(
                width: 60,
                height: 60,
                decoration: BoxDecoration(
                  color: color.withOpacity(0.12),
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Icon(icon, size: 34, color: color),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: const TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w900,
                        color: Color(0xFF0F172A),
                      ),
                    ),
                    const SizedBox(height: 5),
                    Text(
                      subtitle,
                      style: const TextStyle(
                        fontSize: 13,
                        color: Color(0xFF475569),
                      ),
                    ),
                  ],
                ),
              ),
              Icon(Icons.arrow_forward_ios_rounded, size: 20, color: color),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!_hasAccess) {
      return SubscriptionLockedFullScreen(onUnlocked: _checkAccess);
    }

    return Scaffold(
      appBar: AppBar(
        title: const Text(kAppBrandName),
        actions: const [OneTimeRazorpayGearAction()],
      ),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const SizedBox(height: 8),
              const Text(
                'शुरुआत करने के लिए चुनें',
                style: TextStyle(fontSize: 23, fontWeight: FontWeight.w900),
              ),
              const SizedBox(height: 6),
              const Text(
                'खुली ID बनाएं — 10 दिन फ़्री ट्रायल और उसके बाद ₹100/महीना सब्सक्रिप्शन।',
                style: TextStyle(fontSize: 13, color: Color(0xFF475569)),
              ),
              const SizedBox(height: 24),
              _tabCard(
                context: context,
                tabType: kTabDoWork,
                title: 'तुमको काम करना है',
                subtitle: 'काम देखें और अपनी बिड लगाएं',
                icon: Icons.construction_rounded,
                color: const Color(0xFF1E3A8A),
              ),
              const SizedBox(height: 18),
              _tabCard(
                context: context,
                tabType: kTabGetWorkDone,
                title: 'काम कराना है',
                subtitle: 'काम डालें और आई हुई बिड कन्फ़र्म करें',
                icon: Icons.add_task_rounded,
                color: const Color(0xFF059669),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class CreateIdScreen extends StatefulWidget {
  final String selectedTab;
  const CreateIdScreen({super.key, required this.selectedTab});

  @override
  State<CreateIdScreen> createState() => _CreateIdScreenState();
}

class _CreateIdScreenState extends State<CreateIdScreen> {
  final TextEditingController _phoneCtrl = TextEditingController();
  final TextEditingController _passCtrl = TextEditingController();
  final TextEditingController _addressCtrl = TextEditingController();
  final TextEditingController _nameCtrl = TextEditingController();
  bool _obscure = true;
  bool _saving = false;

  @override
  void dispose() {
    _phoneCtrl.dispose();
    _passCtrl.dispose();
    _addressCtrl.dispose();
    _nameCtrl.dispose();
    super.dispose();
  }

  Future<void> _saveIdAndOpenDashboard() async {
    if (!await SubscriptionService.hasActiveAccess()) {
      if (!mounted) return;
      Navigator.pushReplacement(
        context,
        MaterialPageRoute(
          builder: (_) => SubscriptionLockedFullScreen(
            onUnlocked: () {
              if (mounted) setState(() {});
            },
          ),
        ),
      );
      return;
    }

    final String phoneKey = _normalizePhoneKey(_phoneCtrl.text.trim());
    final String pass = _passCtrl.text;
    final String addr = _addressCtrl.text.trim();
    final String name = _nameCtrl.text.trim();

    if (phoneKey.length < 10) {
      _err('कृपया सही 10-अंकों का मोबाइल नंबर डालें।');
      return;
    }
    if (pass.length < 4) {
      _err('पासवर्ड कम से कम 4 अक्षरों का डालें।');
      return;
    }
    if (addr.isEmpty) {
      _err('कृपया अपना एड्रेस डालें।');
      return;
    }

    setState(() => _saving = true);
    try {
      final ref =
          FirebaseDatabase.instance.ref().child('bid_hub_users').child(phoneKey);
      final snap = await ref.get();

      if (snap.exists && snap.value is Map) {
        final existing =
            HubUserModel.fromMap(phoneKey, snap.value as Map<dynamic, dynamic>);
        if (existing.password.isNotEmpty && existing.password != pass) {
          _err('इस मोबाइल नंबर के लिए पासवर्ड गलत है।');
          return;
        }
      }

      final bool canBid = widget.selectedTab == kTabDoWork;
      final String finalName =
          name.isNotEmpty ? name : '${_tabTitle(widget.selectedTab)} ($phoneKey)';

      final profile = HubUserModel(
        phone: phoneKey,
        password: pass,
        address: addr,
        entryCategory: widget.selectedTab,
        roleTitle: canBid ? 'काम करने वाला' : 'मालिक',
        name: finalName,
        canBid: canBid,
        createdAt: DateTime.now().millisecondsSinceEpoch,
      );

      await ref.set(profile.toMap());
      await SubscriptionService.ensureTrialStartMs();

      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(kPrefPhoneKey, phoneKey);

      if (!mounted) return;
      Navigator.pushAndRemoveUntil(
        context,
        MaterialPageRoute(
          builder: (_) => WorkBidsDashboardScreen(currentUser: profile),
        ),
        (_) => false,
      );
    } catch (e) {
      _err('एरर: $e');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  void _err(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(msg), backgroundColor: Colors.red),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text('${_tabTitle(widget.selectedTab)} — ID बनाएं'),
        actions: const [OneTimeRazorpayGearAction()],
      ),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                controller: _phoneCtrl,
                keyboardType: TextInputType.phone,
                maxLength: 10,
                decoration: const InputDecoration(
                  labelText: 'मोबाइल नंबर *',
                  prefixText: '+91 ',
                  filled: true,
                  fillColor: Colors.white,
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _passCtrl,
                obscureText: _obscure,
                decoration: InputDecoration(
                  labelText: 'पासवर्ड *',
                  filled: true,
                  fillColor: Colors.white,
                  border: const OutlineInputBorder(),
                  suffixIcon: IconButton(
                    icon: Icon(
                        _obscure ? Icons.visibility_off : Icons.visibility),
                    onPressed: () => setState(() => _obscure = !_obscure),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _addressCtrl,
                maxLines: 2,
                decoration: const InputDecoration(
                  labelText: 'एड्रेस *',
                  filled: true,
                  fillColor: Colors.white,
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _nameCtrl,
                decoration: const InputDecoration(
                  labelText: 'नाम (वैकल्पिक)',
                  filled: true,
                  fillColor: Colors.white,
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 20),
              ElevatedButton(
                onPressed: _saving ? null : _saveIdAndOpenDashboard,
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFF1E3A8A),
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(vertical: 15),
                ),
                child: _saving
                    ? const SizedBox(
                        width: 22,
                        height: 22,
                        child: CircularProgressIndicator(
                          color: Colors.white,
                          strokeWidth: 2.5,
                        ),
                      )
                    : const Text(
                        'ID बनाएं और डैशबोर्ड खोलें',
                        style: TextStyle(
                            fontSize: 16, fontWeight: FontWeight.bold),
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class WorkBidsDashboardScreen extends StatefulWidget {
  final HubUserModel currentUser;
  const WorkBidsDashboardScreen({super.key, required this.currentUser});

  @override
  State<WorkBidsDashboardScreen> createState() => _WorkBidsDashboardScreenState();
}

class _WorkBidsDashboardScreenState extends State<WorkBidsDashboardScreen> {
  final DatabaseReference _worksRef =
      FirebaseDatabase.instance.ref().child('work_bids_posts');
  final DatabaseReference _usersRef =
      FirebaseDatabase.instance.ref().child('bid_hub_users');
  final TextEditingController _searchCtrl = TextEditingController();
  final DirectRazorpayCheckout _checkout = DirectRazorpayCheckout();

  String _search = '';
  String _planStatusText = 'जांच रहे हैं...';
  bool _hasAccess = true;
  bool _hasPaidPlan = false;
  int _trialDaysLeft = kFreeTrialDays;
  bool _showWarning = false;

  @override
  void initState() {
    super.initState();
    _checkout.init(
      onSuccess: () async {
        await _refreshSubscriptionState();
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('₹100 का पेमेंट सफल! 30 दिन का प्लान चालू हो गया।'),
            backgroundColor: Color(0xFF059669),
          ),
        );
      },
      onError: (msg) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(msg), backgroundColor: Colors.red),
        );
      },
    );
    _refreshSubscriptionState();
  }

  Future<void> _refreshSubscriptionState() async {
    final bool active = await SubscriptionService.hasActiveAccess();
    final bool paid = await SubscriptionService.hasPaidPlanActive();
    final int daysLeft = await SubscriptionService.remainingTrialDays();
    final bool warn = await SubscriptionService.shouldShowTrialWarning();
    final String label = await SubscriptionService.statusLabel();
    if (!mounted) return;
    setState(() {
      _hasAccess = active;
      _hasPaidPlan = paid;
      _trialDaysLeft = daysLeft;
      _showWarning = warn;
      _planStatusText = label;
    });
  }

  Future<void> _triggerDirectRupees100Payment(HubUserModel me) async {
    await _checkout.openRupees100Gateway(
      context: context,
      phone: me.phone,
      name: me.name,
    );
  }

  /// बिड कन्फ़र्म होने के 24 घंटे बाद ऑटोमैटिक डिलीट (और पहले लोकल में सुरक्षित)
  Future<void> _purgeExpired24hPosts(List<WorkPostModel> allPosts) async {
    for (final w in allPosts) {
      if (w.isExpired24Hours) {
        final String myPhone = _normalizePhoneKey(widget.currentUser.phone);
        if (myPhone == _normalizePhoneKey(w.customerPhone) ||
            myPhone == _normalizePhoneKey(w.finalBidderPhone)) {
          await LocalWorkHistoryStore.saveFinalizedWork(
            w.toMap(),
            roleTag: myPhone == _normalizePhoneKey(w.customerPhone)
                ? 'काम डालने वाला (मालिक)'
                : 'काम करने वाला',
          );
        }
        try {
          await _worksRef.child(w.id).remove();
        } catch (_) {}
      }
    }
  }

  void _openLocalHistory() {
    Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => const LocalWorkHistoryScreen()),
    );
  }

  Future<void> _switchOrLogoutId() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(kPrefPhoneKey);
    if (!mounted) return;
    Navigator.pushAndRemoveUntil(
      context,
      MaterialPageRoute(builder: (_) => const InitialTwoTabsScreen()),
      (_) => false,
    );
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    _checkout.dispose();
    super.dispose();
  }

  Future<void> _openPostWorkSheet(HubUserModel me) async {
    await _refreshSubscriptionState();
    if (!_hasAccess || !mounted) return;

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => PostWorkSheet(
        worksRef: _worksRef,
        currentUser: me,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!_hasAccess && !_hasPaidPlan) {
      return SubscriptionLockedFullScreen(
        user: widget.currentUser,
        onUnlocked: _refreshSubscriptionState,
      );
    }

    return StreamBuilder<DatabaseEvent>(
      stream: _usersRef.child(widget.currentUser.phone).onValue,
      builder: (context, meSnap) {
        HubUserModel me = widget.currentUser;
        final rawMe = meSnap.data?.snapshot.value;
        if (rawMe is Map) {
          me = HubUserModel.fromMap(widget.currentUser.phone, rawMe);
        }

        final bool isEndingSoonWarning =
            _hasAccess && !_hasPaidPlan && _showWarning;

        return Scaffold(
          appBar: AppBar(
            title: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  kAppBrandName,
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.w900),
                ),
                Text(
                  '${me.name} • $_planStatusText',
                  style: const TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: Color(0xFF059669),
                  ),
                ),
              ],
            ),
            actions: [
              OneTimeRazorpayGearAction(onSaved: _refreshSubscriptionState),
              IconButton(
                tooltip: 'पुराने काम (लोकल हिस्ट्री)',
                onPressed: _openLocalHistory,
                icon: const Icon(Icons.history_rounded,
                    color: Color(0xFF1E3A8A)),
              ),
              IconButton(
                tooltip: '₹100/महीना पेमेंट गेटवे खोलें',
                onPressed: () => _triggerDirectRupees100Payment(me),
                icon: const Icon(Icons.workspace_premium_rounded,
                    color: Color(0xFF059669)),
              ),
              IconButton(
                tooltip: 'दूसरी ID बनाएं / बदलें',
                onPressed: _switchOrLogoutId,
                icon: const Icon(Icons.logout_rounded,
                    color: Color(0xFF475569)),
              ),
            ],
          ),
          body: Column(
            children: [
              if (isEndingSoonWarning)
                Container(
                  width: double.infinity,
                  color: const Color(0xFFFFFBEB),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  child: Row(
                    children: [
                      const Icon(
                        Icons.warning_amber_rounded,
                        color: Color(0xFFD97706),
                        size: 22,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'चेतावनी: फ़्री ट्रायल में सिर्फ़ $_trialDaysLeft दिन बाकी हैं! इसके बाद बिना ₹100 सब्सक्रिप्शन ऐप लॉक हो जाएगा।',
                          style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w800,
                            color: Color(0xFF92400E),
                          ),
                        ),
                      ),
                      ElevatedButton(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: const Color(0xFF059669),
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(
                              horizontal: 10, vertical: 6),
                        ),
                        onPressed: () => _triggerDirectRupees100Payment(me),
                        child: const Text('₹100 प्लान',
                            style: TextStyle(
                                fontSize: 12, fontWeight: FontWeight.bold)),
                      ),
                    ],
                  ),
                ),
              Container(
                color: Colors.white,
                padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
                child: Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _searchCtrl,
                        onChanged: (v) => setState(() => _search = v),
                        decoration: InputDecoration(
                          hintText: 'काम या इलाका खोजें...',
                          hintStyle: const TextStyle(
                              fontSize: 14, color: Color(0xFF94A3B8)),
                          prefixIcon: const Icon(Icons.search_rounded,
                              color: Color(0xFF1E3A8A)),
                          suffixIcon: _search.isNotEmpty
                              ? IconButton(
                                  icon: const Icon(Icons.clear_rounded),
                                  onPressed: () {
                                    _searchCtrl.clear();
                                    setState(() => _search = '');
                                  },
                                )
                              : null,
                          filled: true,
                          fillColor: const Color(0xFFF1F5F9),
                          contentPadding:
                              const EdgeInsets.symmetric(vertical: 10),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(14),
                            borderSide: BorderSide.none,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    OutlinedButton.icon(
                      onPressed: _openLocalHistory,
                      icon: const Icon(Icons.history_rounded, size: 18),
                      label: const Text('पुराने काम'),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1),
              Expanded(
                child: StreamBuilder<DatabaseEvent>(
                  stream: _worksRef.onValue,
                  builder: (context, snapshot) {
                    if (snapshot.connectionState == ConnectionState.waiting) {
                      return const Center(child: CircularProgressIndicator());
                    }

                    final List<WorkPostModel> allFetched = [];
                    final List<WorkPostModel> posts = [];
                    final raw = snapshot.data?.snapshot.value;
                    if (raw is Map) {
                      raw.forEach((k, v) {
                        if (v is Map) {
                          final w = WorkPostModel.fromMap(k.toString(), v);
                          allFetched.add(w);
                          if (w.isExpired24Hours) return;

                          final q = _search.trim().toLowerCase();
                          final qOk = q.isEmpty ||
                              w.title.toLowerCase().contains(q) ||
                              w.description.toLowerCase().contains(q) ||
                              w.customerAddress.toLowerCase().contains(q) ||
                              w.customerName.toLowerCase().contains(q);
                          if (qOk) posts.add(w);
                        }
                      });
                    }

                    if (allFetched.any((w) => w.isExpired24Hours)) {
                      WidgetsBinding.instance.addPostFrameCallback((_) {
                        _purgeExpired24hPosts(allFetched);
                      });
                    }

                    posts.sort((a, b) => b.createdAt.compareTo(a.createdAt));

                    if (posts.isEmpty) {
                      return Center(
                        child: Padding(
                          padding: const EdgeInsets.all(24),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(Icons.work_outline_rounded,
                                  size: 56, color: Color(0xFF94A3B8)),
                              const SizedBox(height: 10),
                              const Text(
                                'अभी कोई काम नहीं डाला गया है',
                                style: TextStyle(
                                    fontSize: 16, fontWeight: FontWeight.bold),
                              ),
                              const SizedBox(height: 6),
                              const Text(
                                'काम डालना हो तो नीचे "+ काम डालें" दबाएं।',
                                textAlign: TextAlign.center,
                                style: TextStyle(color: Color(0xFF64748B)),
                              ),
                              const SizedBox(height: 14),
                              ElevatedButton.icon(
                                onPressed: () => _openPostWorkSheet(me),
                                icon: const Icon(Icons.add),
                                label: const Text('काम डालें'),
                              ),
                            ],
                          ),
                        ),
                      );
                    }

                    return ListView.builder(
                      padding: const EdgeInsets.fromLTRB(12, 12, 12, 88),
                      itemCount: posts.length,
                      itemBuilder: (context, index) {
                        final post = posts[index];
                        final bool isFinal = post.status == 'FINALIZED';
                        return Card(
                          margin: const EdgeInsets.only(bottom: 12),
                          color: Colors.white,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(16),
                          ),
                          child: InkWell(
                            borderRadius: BorderRadius.circular(16),
                            onTap: () {
                              Navigator.push(
                                context,
                                MaterialPageRoute(
                                  builder: (_) => WorkBidsDetailScreen(
                                    work: post,
                                    workRef: _worksRef.child(post.id),
                                    currentUser: me,
                                  ),
                                ),
                              );
                            },
                            child: Padding(
                              padding: const EdgeInsets.all(12),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      ClipRRect(
                                        borderRadius: BorderRadius.circular(10),
                                        child: _buildBase64Thumb(
                                          base64Str: post.firstPhoto,
                                          width: 68,
                                          height: 68,
                                          fallback: Container(
                                            width: 68,
                                            height: 68,
                                            color: const Color(0xFFE2E8F0),
                                            child: const Icon(
                                                Icons.build_rounded,
                                                color: Color(0xFF1E3A8A)),
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 12),
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Row(
                                              children: [
                                                Expanded(
                                                  child: Text(
                                                    post.title,
                                                    style: const TextStyle(
                                                      fontSize: 16,
                                                      fontWeight:
                                                          FontWeight.w800,
                                                    ),
                                                  ),
                                                ),
                                                Container(
                                                  padding:
                                                      const EdgeInsets.symmetric(
                                                          horizontal: 8,
                                                          vertical: 3),
                                                  decoration: BoxDecoration(
                                                    color: isFinal
                                                        ? const Color(0xFFD1FAE5)
                                                        : const Color(
                                                            0xFFFEF3C7),
                                                    borderRadius:
                                                        BorderRadius.circular(
                                                            12),
                                                  ),
                                                  child: Text(
                                                    isFinal
                                                        ? 'डील फाइनल (24h में हटेगी)'
                                                        : 'बिड जारी',
                                                    style: TextStyle(
                                                      fontSize: 11,
                                                      fontWeight:
                                                          FontWeight.w800,
                                                      color: isFinal
                                                          ? const Color(
                                                              0xFF065F46)
                                                          : const Color(
                                                              0xFF92400E),
                                                    ),
                                                  ),
                                                ),
                                              ],
                                            ),
                                            const SizedBox(height: 2),
                                            Text(
                                              'काम वाला: ${post.customerName} • ${post.photoList.length} फ़ोटो • ${post.customerAddress}',
                                              style: const TextStyle(
                                                  fontSize: 12,
                                                  color: Color(0xFF475569)),
                                            ),
                                            if (post.description.isNotEmpty) ...[
                                              const SizedBox(height: 4),
                                              Text(
                                                post.description,
                                                maxLines: 2,
                                                overflow: TextOverflow.ellipsis,
                                                style: const TextStyle(
                                                    fontSize: 13,
                                                    color: Color(0xFF1E293B)),
                                              ),
                                            ],
                                          ],
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 10),
                                  if (isFinal)
                                    Container(
                                      width: double.infinity,
                                      padding: const EdgeInsets.all(8),
                                      decoration: BoxDecoration(
                                        color: const Color(0xFFF0FDF4),
                                        borderRadius: BorderRadius.circular(10),
                                      ),
                                      child: Text(
                                        'कन्फ़र्म डील: ₹${post.finalAmount.toStringAsFixed(0)} (${post.finalBidderName}) • लोकल में सेव, 24 घंटे बाद ऑटो-हटेगी',
                                        style: const TextStyle(
                                          fontSize: 12,
                                          fontWeight: FontWeight.w700,
                                          color: Color(0xFF065F46),
                                        ),
                                      ),
                                    )
                                  else
                                    Row(
                                      mainAxisAlignment:
                                          MainAxisAlignment.spaceBetween,
                                      children: [
                                        Text(
                                          post.budgetHint.isNotEmpty
                                              ? 'अनुमान: ${post.budgetHint}'
                                              : 'फ़ोटो ज़ूम देखें व बिड लगाएं',
                                          style: const TextStyle(
                                            fontSize: 12,
                                            fontWeight: FontWeight.w700,
                                            color: Color(0xFF1E3A8A),
                                          ),
                                        ),
                                        const Text(
                                          'फ़ोटो व बिड देखें →',
                                          style: TextStyle(
                                            fontSize: 13,
                                            fontWeight: FontWeight.w800,
                                            color: Color(0xFF059669),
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
                  },
                ),
              ),
            ],
          ),
          floatingActionButton: FloatingActionButton.extended(
            onPressed: () => _openPostWorkSheet(me),
            backgroundColor: const Color(0xFF1E3A8A),
            foregroundColor: Colors.white,
            icon: const Icon(Icons.add_rounded),
            label: const Text('काम डालें',
                style: TextStyle(fontWeight: FontWeight.bold)),
          ),
        );
      },
    );
  }
}

class PostWorkSheet extends StatefulWidget {
  final DatabaseReference worksRef;
  final HubUserModel currentUser;

  const PostWorkSheet({
    super.key,
    required this.worksRef,
    required this.currentUser,
  });

  @override
  State<PostWorkSheet> createState() => _PostWorkSheetState();
}

class _PostWorkSheetState extends State<PostWorkSheet> {
  final TextEditingController _titleCtrl = TextEditingController();
  final TextEditingController _descCtrl = TextEditingController();
  final TextEditingController _budgetCtrl = TextEditingController();
  late final TextEditingController _addrCtrl;

  final List<String> _photos = [];
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _addrCtrl = TextEditingController(text: widget.currentUser.address);
  }

  @override
  void dispose() {
    _titleCtrl.dispose();
    _descCtrl.dispose();
    _budgetCtrl.dispose();
    _addrCtrl.dispose();
    super.dispose();
  }

  Future<void> _addPhotos() async {
    final List<String> picked = await _pickMultipleImagesAsBase64();
    if (picked.isNotEmpty && mounted) {
      setState(() {
        _photos.addAll(picked);
      });
    }
  }

  Future<void> _saveWork() async {
    final title = _titleCtrl.text.trim();
    if (title.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('कृपया काम लिखें।'),
          backgroundColor: Colors.red,
        ),
      );
      return;
    }

    setState(() => _saving = true);
    try {
      final newRef = widget.worksRef.push();
      final post = WorkPostModel(
        id: newRef.key ?? '',
        customerPhone: widget.currentUser.phone,
        customerName: widget.currentUser.name,
        customerAddress: _addrCtrl.text.trim().isEmpty
            ? widget.currentUser.address
            : _addrCtrl.text.trim(),
        title: title,
        description: _descCtrl.text.trim(),
        budgetHint: _budgetCtrl.text.trim(),
        photoList: List<String>.from(_photos),
        status: 'OPEN',
        createdAt: DateTime.now().millisecondsSinceEpoch,
      );
      await newRef.set(post.toMap());
      if (mounted) Navigator.pop(context);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('एरर: $e'), backgroundColor: Colors.red),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(
        bottom: MediaQuery.of(context).viewInsets.bottom + 20,
        left: 16,
        right: 16,
        top: 16,
      ),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Text('काम डालने का फॉर्म',
                    style:
                        TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
                Text(
                  '${_photos.length} फ़ोटो चुनी (3–5 फ़ोटो डालें)',
                  style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: Color(0xFF1E3A8A)),
                ),
              ],
            ),
            const SizedBox(height: 10),
            SizedBox(
              height: 92,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: _photos.length + 1,
                separatorBuilder: (_, __) => const SizedBox(width: 8),
                itemBuilder: (context, index) {
                  if (index == _photos.length) {
                    return InkWell(
                      onTap: _addPhotos,
                      borderRadius: BorderRadius.circular(12),
                      child: Container(
                        width: 92,
                        height: 92,
                        decoration: BoxDecoration(
                          color: const Color(0xFFEFF6FF),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                              color: const Color(0xFF1E3A8A), width: 1.5),
                        ),
                        child: const Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(Icons.add_photo_alternate_rounded,
                                color: Color(0xFF1E3A8A), size: 28),
                            SizedBox(height: 4),
                            Text(
                              'फ़ोटो जोड़ें',
                              style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w700,
                                  color: Color(0xFF1E3A8A)),
                            ),
                          ],
                        ),
                      ),
                    );
                  }

                  final String b64 = _photos[index];
                  return Stack(
                    children: [
                      GestureDetector(
                        onTap: () => _openZoomablePhotosViewer(
                          context: context,
                          photos: _photos,
                          initialIndex: index,
                        ),
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(12),
                          child: _buildBase64Thumb(
                            base64Str: b64,
                            width: 92,
                            height: 92,
                            fallback: Container(
                              width: 92,
                              height: 92,
                              color: const Color(0xFFE2E8F0),
                              child: const Icon(Icons.image),
                            ),
                          ),
                        ),
                      ),
                      Positioned(
                        top: 2,
                        right: 2,
                        child: GestureDetector(
                          onTap: () => setState(() => _photos.removeAt(index)),
                          child: Container(
                            decoration: const BoxDecoration(
                              color: Colors.black87,
                              shape: BoxShape.circle,
                            ),
                            padding: const EdgeInsets.all(2),
                            child: const Icon(Icons.close,
                                size: 16, color: Colors.white),
                          ),
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _titleCtrl,
              decoration: const InputDecoration(
                labelText: 'काम क्या है? *',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _descCtrl,
              maxLines: 2,
              decoration: const InputDecoration(
                labelText: 'काम की जानकारी',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _budgetCtrl,
              decoration: const InputDecoration(
                labelText: 'अनुमानित बजट / नोट (वैकल्पिक)',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _addrCtrl,
              decoration: const InputDecoration(
                labelText: 'काम की जगह का एड्रेस',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 14),
            ElevatedButton(
              onPressed: _saving ? null : _saveWork,
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFF1E3A8A),
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(vertical: 14),
              ),
              child: _saving
                  ? const SizedBox(
                      width: 22,
                      height: 22,
                      child: CircularProgressIndicator(
                        color: Colors.white,
                        strokeWidth: 2.5,
                      ),
                    )
                  : const Text('काम पोस्ट करें',
                      style: TextStyle(fontWeight: FontWeight.bold)),
            ),
          ],
        ),
      ),
    );
  }
}

class WorkBidsDetailScreen extends StatefulWidget {
  final WorkPostModel work;
  final DatabaseReference workRef;
  final HubUserModel currentUser;

  const WorkBidsDetailScreen({
    super.key,
    required this.work,
    required this.workRef,
    required this.currentUser,
  });

  @override
  State<WorkBidsDetailScreen> createState() => _WorkBidsDetailScreenState();
}

class _WorkBidsDetailScreenState extends State<WorkBidsDetailScreen> {
  late final DatabaseReference _bidsRef;
  final TextEditingController _bidAmountCtrl = TextEditingController();
  final TextEditingController _bidNoteCtrl = TextEditingController();
  bool _placingBid = false;
  static const double _stepAmount = 100.0;

  @override
  void initState() {
    super.initState();
    _bidsRef = widget.workRef.child('bids');
  }

  @override
  void dispose() {
    _bidAmountCtrl.dispose();
    _bidNoteCtrl.dispose();
    super.dispose();
  }

  void _adjustBidBy(double delta) {
    final double current = double.tryParse(_bidAmountCtrl.text.trim()) ?? 0;
    final double next = (current + delta).clamp(0, 100000000);
    _bidAmountCtrl.text = next == 0 ? '' : next.toStringAsFixed(0);
    _bidAmountCtrl.selection = TextSelection.fromPosition(
      TextPosition(offset: _bidAmountCtrl.text.length),
    );
  }

  Future<void> _placeBid() async {
    final bool active = await SubscriptionService.hasActiveAccess();
    if (!active) {
      if (!mounted) return;
      Navigator.pushAndRemoveUntil(
        context,
        MaterialPageRoute(
          builder: (_) => SubscriptionLockedFullScreen(
            user: widget.currentUser,
            onUnlocked: () {
              if (!mounted) return;
              Navigator.pushReplacement(
                context,
                MaterialPageRoute(
                  builder: (_) =>
                      WorkBidsDashboardScreen(currentUser: widget.currentUser),
                ),
              );
            },
          ),
        ),
        (_) => false,
      );
      return;
    }

    final double? amount = double.tryParse(_bidAmountCtrl.text.trim());
    if (amount == null || amount <= 0) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('कृपया सही बिड राशि (₹) डालें या +/- से सेट करें।'),
          backgroundColor: Colors.red,
        ),
      );
      return;
    }

    setState(() => _placingBid = true);
    try {
      final bidRef = _bidsRef.push();
      final offer = BidOfferModel(
        id: bidRef.key ?? '',
        bidderPhone: widget.currentUser.phone,
        bidderName: widget.currentUser.name,
        bidderRole: widget.currentUser.roleTitle,
        bidAmount: amount,
        note: _bidNoteCtrl.text.trim(),
        createdAt: DateTime.now().millisecondsSinceEpoch,
      );
      await bidRef.set(offer.toMap());
      _bidAmountCtrl.clear();
      _bidNoteCtrl.clear();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
              content: Text('बिड दर्ज हो गई! मालिक अब बिड देखकर कन्फ़र्म करेगा।')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('बिड में एरर: $e'), backgroundColor: Colors.red),
        );
      }
    } finally {
      if (mounted) setState(() => _placingBid = false);
    }
  }

  Future<void> _ownerConfirmBid(
    WorkPostModel currentWork,
    BidOfferModel chosenBid,
  ) async {
    final bool? ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('मालिक: बिड कन्फ़र्म करें?'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('काम: ${currentWork.title}'),
            Text('बिड अमाउंट: ₹${chosenBid.bidAmount.toStringAsFixed(0)}'),
            Text('काम करने वाला: ${chosenBid.bidderName}'),
            const SizedBox(height: 8),
            const Text(
              '• यह काम लोकल स्टोरेज में सेव हो जाएगा और कन्फ़र्म होने के 24 घंटे बाद यहाँ से ऑटोमैटिक हट जाएगा।',
              style: TextStyle(fontSize: 12, color: Color(0xFF065F46)),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('रद्द करें'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFF059669),
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('बिड कन्फ़र्म करें'),
          ),
        ],
      ),
    );

    if (ok != true) return;

    final int nowMs = DateTime.now().millisecondsSinceEpoch;
    await widget.workRef.update({
      'status': 'FINALIZED',
      'finalBidderPhone': chosenBid.bidderPhone,
      'finalBidderName': chosenBid.bidderName,
      'finalAmount': chosenBid.bidAmount,
      'finalizedAt': nowMs,
    });

    final finalizedMap = {
      ...currentWork.toMap(),
      'id': currentWork.id,
      'status': 'FINALIZED',
      'finalBidderPhone': chosenBid.bidderPhone,
      'finalBidderName': chosenBid.bidderName,
      'finalAmount': chosenBid.bidAmount,
      'finalizedAt': nowMs,
    };

    await LocalWorkHistoryStore.saveFinalizedWork(
      finalizedMap,
      roleTag: 'काम डालने वाला (मालिक)',
    );

    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
              'बिड कन्फ़र्म! ₹${chosenBid.bidAmount.toStringAsFixed(0)} फाइनल — 24 घंटे बाद पोस्ट ऑटोमैटिक हटेगी।'),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<DatabaseEvent>(
      stream: widget.workRef.onValue,
      builder: (context, workSnap) {
        WorkPostModel work = widget.work;
        final rawWork = workSnap.data?.snapshot.value;
        if (rawWork is Map) {
          work = WorkPostModel.fromMap(widget.work.id, rawWork);
        }

        final String myPhone = _normalizePhoneKey(widget.currentUser.phone);
        final bool isOwner =
            _normalizePhoneKey(work.customerPhone) == myPhone;
        final bool isFinalized = work.status == 'FINALIZED';

        if (isFinalized &&
            _normalizePhoneKey(work.finalBidderPhone) == myPhone) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            LocalWorkHistoryStore.saveFinalizedWork(
              work.toMap(),
              roleTag: 'काम करने वाला',
            );
          });
        }

        return Scaffold(
          appBar: AppBar(title: Text(work.title)),
          body: Column(
            children: [
              Container(
                width: double.infinity,
                color: Colors.white,
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'काम वाला: ${work.customerName} • पता: ${work.customerAddress}',
                      style: const TextStyle(
                          fontSize: 12, color: Color(0xFF475569)),
                    ),
                    if (work.description.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Text(work.description,
                          style: const TextStyle(fontSize: 14)),
                    ],
                    if (work.photoList.isNotEmpty) ...[
                      const SizedBox(height: 10),
                      Text(
                        'काम की फ़ोटो (${work.photoList.length}) — ज़ूम करने के लिए फ़ोटो दबाएं:',
                        style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: Color(0xFF1E3A8A)),
                      ),
                      const SizedBox(height: 6),
                      SizedBox(
                        height: 88,
                        child: ListView.separated(
                          scrollDirection: Axis.horizontal,
                          itemCount: work.photoList.length,
                          separatorBuilder: (_, __) =>
                              const SizedBox(width: 8),
                          itemBuilder: (context, pIdx) {
                            return GestureDetector(
                              onTap: () => _openZoomablePhotosViewer(
                                context: context,
                                photos: work.photoList,
                                initialIndex: pIdx,
                              ),
                              child: ClipRRect(
                                borderRadius: BorderRadius.circular(10),
                                child: _buildBase64Thumb(
                                  base64Str: work.photoList[pIdx],
                                  width: 88,
                                  height: 88,
                                  fallback: Container(
                                    width: 88,
                                    height: 88,
                                    color: const Color(0xFFE2E8F0),
                                    child: const Icon(Icons.image),
                                  ),
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                    ],
                    if (isFinalized) ...[
                      const SizedBox(height: 10),
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: const Color(0xFFECFDF5),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: const Color(0xFF6EE7B7)),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text(
                              'कन्फ़र्म बिड (डील फाइनल — 24 घंटे बाद ऑटो-हटेगी)',
                              style: TextStyle(
                                  fontWeight: FontWeight.w900,
                                  color: Color(0xFF065F46)),
                            ),
                            Text(
                                'फाइनल राशि: ₹${work.finalAmount.toStringAsFixed(0)} — ${work.finalBidderName}'),
                            const SizedBox(height: 6),
                            Text('ग्राहक/मालिक नंबर: ${work.customerPhone}'),
                            Text(
                                'काम करने वाले का नंबर: ${work.finalBidderPhone}'),
                            const SizedBox(height: 6),
                            if (work.finalBidderPhone.isNotEmpty &&
                                _normalizePhoneKey(work.finalBidderPhone) !=
                                    myPhone)
                              ElevatedButton.icon(
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: const Color(0xFF059669),
                                  foregroundColor: Colors.white,
                                ),
                                onPressed: () => _openWhatsAppContact(
                                    context, work.finalBidderPhone),
                                icon: const Icon(Icons.chat_rounded, size: 18),
                                label: const Text(
                                    'काम करने वाले को WhatsApp करें'),
                              ),
                            if (work.customerPhone.isNotEmpty &&
                                _normalizePhoneKey(work.customerPhone) !=
                                    myPhone)
                              ElevatedButton.icon(
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: const Color(0xFF059669),
                                  foregroundColor: Colors.white,
                                ),
                                onPressed: () => _openWhatsAppContact(
                                    context, work.customerPhone),
                                icon: const Icon(Icons.chat_rounded, size: 18),
                                label: const Text('मालिक को WhatsApp करें'),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              if (!isFinalized && !isOwner)
                Container(
                  margin: const EdgeInsets.fromLTRB(12, 10, 12, 4),
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const Text(
                        'अपनी बिड लगाएं (- / + से कम या ज्यादा करें)',
                        style: TextStyle(
                          fontWeight: FontWeight.w800,
                          color: Color(0xFF0F172A),
                        ),
                      ),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          IconButton.filledTonal(
                            onPressed: () => _adjustBidBy(-_stepAmount),
                            icon: const Icon(Icons.remove_rounded),
                            tooltip: '₹100 कम करें',
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: TextField(
                              controller: _bidAmountCtrl,
                              keyboardType: TextInputType.number,
                              textAlign: TextAlign.center,
                              decoration: const InputDecoration(
                                labelText: 'बिड अमाउंट (₹) *',
                                isDense: true,
                                border: OutlineInputBorder(),
                              ),
                            ),
                          ),
                          const SizedBox(width: 6),
                          IconButton.filledTonal(
                            onPressed: () => _adjustBidBy(_stepAmount),
                            icon: const Icon(Icons.add_rounded),
                            tooltip: '₹100 बढ़ाएं',
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      TextField(
                        controller: _bidNoteCtrl,
                        decoration: const InputDecoration(
                          labelText: 'नोट / समय (वैकल्पिक)',
                          isDense: true,
                          border: OutlineInputBorder(),
                        ),
                      ),
                      const SizedBox(height: 8),
                      ElevatedButton(
                        onPressed: _placingBid ? null : _placeBid,
                        style: ElevatedButton.styleFrom(
                          backgroundColor: const Color(0xFF1E3A8A),
                          foregroundColor: Colors.white,
                        ),
                        child: const Text('बिड लगाएं',
                            style: TextStyle(fontWeight: FontWeight.bold)),
                      ),
                    ],
                  ),
                ),
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 8, 14, 4),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    isOwner
                        ? 'लगी हुई बिड्स (मालिक यहाँ से बिड कन्फ़र्म करें)'
                        : 'लगी हुई बिड्स',
                    style: const TextStyle(
                        fontWeight: FontWeight.w800, fontSize: 15),
                  ),
                ),
              ),
              Expanded(
                child: StreamBuilder<DatabaseEvent>(
                  stream: _bidsRef.onValue,
                  builder: (context, bidSnap) {
                    if (bidSnap.connectionState == ConnectionState.waiting) {
                      return const Center(child: CircularProgressIndicator());
                    }

                    final List<BidOfferModel> bids = [];
                    final rawBids = bidSnap.data?.snapshot.value;
                    if (rawBids is Map) {
                      rawBids.forEach((k, v) {
                        if (v is Map) {
                          bids.add(BidOfferModel.fromMap(k.toString(), v));
                        }
                      });
                    }
                    bids.sort((a, b) => a.bidAmount.compareTo(b.bidAmount));

                    if (bids.isEmpty) {
                      return const Center(
                        child: Text('अभी इस काम पर कोई बिड नहीं लगी है।'),
                      );
                    }

                    return ListView.builder(
                      padding: const EdgeInsets.fromLTRB(12, 4, 12, 24),
                      itemCount: bids.length,
                      itemBuilder: (context, idx) {
                        final bid = bids[idx];
                        final bool isConfirmedBid = isFinalized &&
                            _normalizePhoneKey(work.finalBidderPhone) ==
                                _normalizePhoneKey(bid.bidderPhone) &&
                            work.finalAmount == bid.bidAmount;

                        return Card(
                          margin: const EdgeInsets.only(bottom: 10),
                          color: isConfirmedBid
                              ? const Color(0xFFF0FDF4)
                              : Colors.white,
                          child: ListTile(
                            title: Text(
                              '₹${bid.bidAmount.toStringAsFixed(0)} — ${bid.bidderName}',
                              style: const TextStyle(
                                  fontWeight: FontWeight.w800, fontSize: 15),
                            ),
                            subtitle: bid.note.isNotEmpty
                                ? Text('नोट: ${bid.note}')
                                : null,
                            trailing: isConfirmedBid
                                ? const Icon(Icons.check_circle_rounded,
                                    color: Color(0xFF059669))
                                : (!isFinalized && isOwner)
                                    ? ElevatedButton(
                                        style: ElevatedButton.styleFrom(
                                          backgroundColor:
                                              const Color(0xFF059669),
                                          foregroundColor: Colors.white,
                                        ),
                                        onPressed: () =>
                                            _ownerConfirmBid(work, bid),
                                        child: const Text('कन्फ़र्म'),
                                      )
                                    : null,
                          ),
                        );
                      },
                    );
                  },
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

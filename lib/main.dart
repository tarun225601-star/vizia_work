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

const String kAppBrandName = 'Endo Work';
const String kTabDoWork = 'DO_WORK';
const String kTabGetWorkDone = 'GET_WORK_DONE';

const double kWorkCommissionRate = 0.05;
const double kInstantLabourCredit = 20.0;
const int kAutoDeleteAfterFinalizedMs = 24 * 60 * 60 * 1000;

const String kPrefPhoneKey = 'endo_work_phone';
const String kPrefLocalHistoryList = 'endo_finalized_works_v1';
const String kPrefRazorpayKey = 'endo_razorpay_key_v1';
const String kPrefRazorpayLocked = 'endo_razorpay_locked_v1';

class WorkCommissionService {
  static double commission(double workAmount) =>
      workAmount <= 0 ? 0 : workAmount * kWorkCommissionRate;

  static double netAfterCommission(double workAmount) =>
      workAmount <= 0 ? 0 : workAmount - commission(workAmount);
}

class AntiBypassGuard {
  static bool containsPhoneNumber(String text) {
    final digitsOnly = text.replaceAll(RegExp(r'[^0-9]'), '');
    if (digitsOnly.length >= 10) return true;
    return RegExp(r'(\+91|0)?[6-9]\d{4,}|\d{3}[-.\s]?\d{3}[-.\s]?\d{4}')
        .hasMatch(text);
  }

  static String sanitizeNote(String text) {
    if (!containsPhoneNumber(text)) return text;
    return text.replaceAll(RegExp(r'\d'), '*');
  }
}

class TrustRankingService {
  static double bidScore({
    required int completedWorksInApp,
    required bool commissionCleared,
    required int bypassStrikes,
    required double bidAmount,
  }) {
    double score = 0;
    score += completedWorksInApp * 35;
    if (commissionCleared) score += 25;
    score -= bypassStrikes * 90;
    score -= (bidAmount / 10000).clamp(0, 15);
    return score;
  }
}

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
      apiKey: 'AIzaSyDummyKeyForEndoworkProductionReady2026',
      appId: '1:999888777666:android:viziaworkapp',
      messagingSenderId: '999888777666',
      projectId: 'viziawork',
      databaseURL: 'https://viziawork-default-rtdb.firebaseio.com/',
    ),
  );

  runApp(const EndoWorkApp());
}

class EndoWorkApp extends StatelessWidget {
  const EndoWorkApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: kAppBrandName,
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF0F172A),
          primary: const Color(0xFF0F172A),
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

String _normalizePhoneKey(String rawPhone) {
  final String digits = rawPhone.replaceAll(RegExp(r'[^0-9]'), '');
  if (digits.length > 10 && digits.startsWith('91')) {
    return digits.substring(digits.length - 10);
  }
  return digits;
}

String _cleanPhoneNumber(String rawPhone) {
  final String digits = rawPhone.replaceAll(RegExp(r'[^0-9]'), '');
  return digits.length == 10 ? '91$digits' : digits;
}

String _tabTitle(String tabType) =>
    tabType == kTabDoWork ? 'काम करना है (मिस्त्री/टीम)' : 'काम कराना है (मालिक)';

class LocalWorkHistoryStore {
  static Future<void> saveFinalizedWork(
    Map<String, dynamic> workMap, {
    required String roleTag,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    final List<String> rawList =
        prefs.getStringList(kPrefLocalHistoryList) ?? <String>[];
    final String workId = (workMap['id'] ?? '').toString();

    final Map<String, dynamic> entry = <String, dynamic>{
      ...workMap,
      'historyRole': roleTag,
      'savedLocallyAt': DateTime.now().millisecondsSinceEpoch,
    };

    final List<String> updated = <String>[];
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
    final List> result = >[];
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
    maxWidth: 960,
    imageQuality: 60,
  );
  if (pickedList.isEmpty) return <String>[];

  final List<String> encoded = <String>[];
  for (final xfile in pickedList) {
    try {
      final Uint8List bytes = await xfile.readAsBytes();
      if (bytes.isNotEmpty) encoded.add(base64Encode(bytes));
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
  if (bytes == null || bytes.isEmpty) return fallback;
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
          'फ़ोटो ${_currentIdx + 1} / ${widget.photos.length}',
          style: const TextStyle(fontSize: 16),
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
                  style: TextStyle(color: Colors.white, fontSize: 17)),
            );
          }
          return InteractiveViewer(
            minScale: 0.7,
            maxScale: 5.0,
            child: Center(child: Image.memory(bytes, fit: BoxFit.contain)),
          );
        },
      ),
    );
  }
}

class HubUserModel {
  final String phone;
  final String password;
  final String address;
  final String entryCategory;
  final String roleTitle;
  final String name;
  final bool canBid;
  final int completedWorks;
  final bool commissionCleared;
  final int bypassStrikes;
  final double walletBalance;
  final double lockedTokenBalance;
  final int createdAt;

  HubUserModel({
    required this.phone,
    required this.password,
    required this.address,
    required this.entryCategory,
    required this.roleTitle,
    required this.name,
    required this.canBid,
    this.completedWorks = 0,
    this.commissionCleared = true,
    this.bypassStrikes = 0,
    this.walletBalance = 500,
    this.lockedTokenBalance = 0,
    required this.createdAt,
  });

  Map<String, dynamic> toMap() => <String, dynamic>{
        'phone': phone,
        'password': password,
        'address': address,
        'entryCategory': entryCategory,
        'roleTitle': roleTitle,
        'name': name,
        'canBid': canBid,
        'completedWorks': completedWorks,
        'commissionCleared': commissionCleared,
        'bypassStrikes': bypassStrikes,
        'walletBalance': walletBalance,
        'lockedTokenBalance': lockedTokenBalance,
        'createdAt': createdAt,
      };

  factory HubUserModel.fromMap(String key, Map map) {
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
      completedWorks: (map['completedWorks'] as num?)?.toInt() ?? 0,
      commissionCleared: map['commissionCleared'] != false,
      bypassStrikes: (map['bypassStrikes'] as num?)?.toInt() ?? 0,
      walletBalance: (map['walletBalance'] as num?)?.toDouble() ?? 500,
      lockedTokenBalance: (map['lockedTokenBalance'] as num?)?.toDouble() ?? 0,
      createdAt: (map['createdAt'] as num?)?.toInt() ?? 0,
    );
  }
}

class LabourProfileModel {
  final String id;
  final String name;
  final String skill;
  final String phone;
  final String area;
  final double bhadaRate;
  final bool isAvailable;
  final String ownerPhone;
  final int createdAt;

  LabourProfileModel({
    required this.id,
    required this.name,
    required this.skill,
    required this.phone,
    required this.area,
    required this.bhadaRate,
    required this.isAvailable,
    required this.ownerPhone,
    required this.createdAt,
  });

  Map<String, dynamic> toMap() => <String, dynamic>{
        'id': id,
        'name': name,
        'skill': skill,
        'phone': phone,
        'area': area,
        'bhadaRate': bhadaRate,
        'isAvailable': isAvailable,
        'ownerPhone': ownerPhone,
        'createdAt': createdAt,
      };

  factory LabourProfileModel.fromMap(String id, Map map) => LabourProfileModel(
        id: id,
        name: (map['name'] ?? 'मिस्त्री').toString(),
        skill: (map['skill'] ?? 'लेबर').toString(),
        phone: _normalizePhoneKey((map['phone'] ?? '').toString()),
        area: (map['area'] ?? '').toString(),
        bhadaRate: (map['bhadaRate'] as num?)?.toDouble() ?? 0,
        isAvailable: map['isAvailable'] != false,
        ownerPhone: _normalizePhoneKey((map['ownerPhone'] ?? '').toString()),
        createdAt: (map['createdAt'] as num?)?.toInt() ?? 0,
      );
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
  final String status;
  final String finalBidderPhone;
  final String finalBidderName;
  final double finalAmount;
  final double finalCommission;
  final int finalizedAt;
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
    this.finalCommission = 0,
    this.finalizedAt = 0,
    required this.createdAt,
  });

  String get firstPhoto => photoList.isNotEmpty ? photoList.first : '';

  bool get isExpired24Hours {
    if (status != 'FINALIZED' || finalizedAt <= 0) return false;
    return (DateTime.now().millisecondsSinceEpoch - finalizedAt) >=
        kAutoDeleteAfterFinalizedMs;
  }

  Map<String, dynamic> toMap() => <String, dynamic>{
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
        'finalCommission': finalCommission,
        'finalizedAt': finalizedAt,
        'createdAt': createdAt,
      };

  factory WorkPostModel.fromMap(String id, Map map) {
    final List<String> parsedPhotos = <String>[];
    final rawList = map['photoList'];
    if (rawList is List) {
      for (final item in rawList) {
        final s = (item ?? '').toString().trim();
        if (s.isNotEmpty) parsedPhotos.add(s);
      }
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
      finalAmount: (map['finalAmount'] as num?)?.toDouble() ?? 0,
      finalCommission: (map['finalCommission'] as num?)?.toDouble() ?? 0,
      finalizedAt: (map['finalizedAt'] as num?)?.toInt() ?? 0,
      createdAt: (map['createdAt'] as num?)?.toInt() ?? 0,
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
  final int completedWorks;
  final bool commissionCleared;
  final int bypassStrikes;
  final int createdAt;

  BidOfferModel({
    required this.id,
    required this.bidderPhone,
    required this.bidderName,
    required this.bidderRole,
    required this.bidAmount,
    required this.note,
    this.completedWorks = 0,
    this.commissionCleared = true,
    this.bypassStrikes = 0,
    required this.createdAt,
  });

  double get priorityScore => TrustRankingService.bidScore(
        completedWorksInApp: completedWorks,
        commissionCleared: commissionCleared,
        bypassStrikes: bypassStrikes,
        bidAmount: bidAmount,
      );

  Map<String, dynamic> toMap() => <String, dynamic>{
        'bidderPhone': bidderPhone,
        'bidderName': bidderName,
        'bidderRole': bidderRole,
        'bidAmount': bidAmount,
        'note': note,
        'completedWorks': completedWorks,
        'commissionCleared': commissionCleared,
        'bypassStrikes': bypassStrikes,
        'createdAt': createdAt,
      };

  factory BidOfferModel.fromMap(String id, Map map) => BidOfferModel(
        id: id,
        bidderPhone: _normalizePhoneKey((map['bidderPhone'] ?? '').toString()),
        bidderName: (map['bidderName'] ?? 'काम करने वाला').toString(),
        bidderRole: (map['bidderRole'] ?? 'काम करने वाला').toString(),
        bidAmount: (map['bidAmount'] as num?)?.toDouble() ?? 0,
        note: (map['note'] ?? '').toString(),
        completedWorks: (map['completedWorks'] as num?)?.toInt() ?? 0,
        commissionCleared: map['commissionCleared'] != false,
        bypassStrikes: (map['bypassStrikes'] as num?)?.toInt() ?? 0,
        createdAt: (map['createdAt'] as num?)?.toInt() ?? 0,
      );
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

class EntryGateScreen extends StatefulWidget {
  const EntryGateScreen({super.key});
  @override
  State<EntryGateScreen> createState() => _EntryGateScreenState();
}

class _EntryGateScreenState extends State<EntryGateScreen> {
  @override
  void initState() {
    super.initState();
    _checkUser();
  }

  Future<void> _checkUser() async {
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
          userObj = HubUserModel.fromMap(phone, snap.value as Map);
        }
      } catch (_) {}
    }
    if (!mounted) return;
    Navigator.pushReplacement(
      context,
      MaterialPageRoute(
        builder: (_) => userObj != null
            ? EndoWorkDashboardScreen(
                currentUser: userObj,
                initialTabIndex: userObj.canBid ? 0 : 1,
              )
            : const InitialTwoTabsScreen(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return const Scaffold(
      backgroundColor: Color(0xFF0F172A),
      body: Center(child: CircularProgressIndicator(color: Colors.white)),
    );
  }
}

class InitialTwoTabsScreen extends StatelessWidget {
  const InitialTwoTabsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text(kAppBrandName)),
      body: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              'Endo Work मार्केटप्लेस',
              style: TextStyle(fontSize: 26, fontWeight: FontWeight.w900),
            ),
            const SizedBox(height: 6),
            const Text(
              'वर्क पर 5% टोकन क्रेडिट • कैंसल होने पर क्रेडिट वापस • 1-Click लेबर ₹20 + भाड़ा।',
              style: TextStyle(fontSize: 15, color: Color(0xFF475569)),
            ),
            const SizedBox(height: 28),
            ElevatedButton(
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => const CreateIdScreen(selectedTab: kTabDoWork),
                ),
              ),
              style: ElevatedButton.styleFrom(
                padding: const EdgeInsets.symmetric(vertical: 16),
              ),
              child: const Text(
                'Work (काम करना है / बिड लगाएं)',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
              ),
            ),
            const SizedBox(height: 14),
            ElevatedButton(
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) =>
                      const CreateIdScreen(selectedTab: kTabGetWorkDone),
                ),
              ),
              style: ElevatedButton.styleFrom(
                padding: const EdgeInsets.symmetric(vertical: 16),
              ),
              child: const Text(
                'Available / काम कराना है',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
              ),
            ),
          ],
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
  final _phoneCtrl = TextEditingController();
  final _passCtrl = TextEditingController();
  final _addressCtrl = TextEditingController();
  final _nameCtrl = TextEditingController();
  bool _saving = false;

  Future<void> _saveId() async {
    final phoneKey = _normalizePhoneKey(_phoneCtrl.text.trim());
    if (phoneKey.length < 10 || _passCtrl.text.length < 4) return;
    setState(() => _saving = true);
    try {
      final canBid = widget.selectedTab == kTabDoWork;
      final profile = HubUserModel(
        phone: phoneKey,
        password: _passCtrl.text,
        address: _addressCtrl.text.trim(),
        entryCategory: widget.selectedTab,
        roleTitle: canBid ? 'काम करने वाला' : 'मालिक',
        name: _nameCtrl.text.trim().isEmpty
            ? '${canBid ? "मिस्त्री" : "मालिक"} ($phoneKey)'
            : _nameCtrl.text.trim(),
        canBid: canBid,
        walletBalance: 500,
        lockedTokenBalance: 0,
        createdAt: DateTime.now().millisecondsSinceEpoch,
      );
      await FirebaseDatabase.instance
          .ref()
          .child('bid_hub_users')
          .child(phoneKey)
          .set(profile.toMap());
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(kPrefPhoneKey, phoneKey);
      if (!mounted) return;
      final int startTab = canBid ? 0 : 1;
      Navigator.pushAndRemoveUntil(
        context,
        MaterialPageRoute(
          builder: (_) => EndoWorkDashboardScreen(
            currentUser: profile,
            initialTabIndex: startTab,
          ),
        ),
        (_) => false,
      );
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text('${_tabTitle(widget.selectedTab)} — ID')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          TextField(
            controller: _phoneCtrl,
            keyboardType: TextInputType.phone,
            style: const TextStyle(fontSize: 17),
            decoration: const InputDecoration(labelText: 'मोबाइल नंबर *'),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _passCtrl,
            obscureText: true,
            style: const TextStyle(fontSize: 17),
            decoration: const InputDecoration(labelText: 'पासवर्ड *'),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _addressCtrl,
            style: const TextStyle(fontSize: 17),
            decoration: const InputDecoration(labelText: 'इलाका / पता *'),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _nameCtrl,
            style: const TextStyle(fontSize: 17),
            decoration: const InputDecoration(labelText: 'नाम'),
          ),
          const SizedBox(height: 20),
          ElevatedButton(
            onPressed: _saving ? null : _saveId,
            style: ElevatedButton.styleFrom(
              padding: const EdgeInsets.symmetric(vertical: 15),
            ),
            child: const Text(
              'ID बनाएं और आगे बढ़ें',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
            ),
          ),
        ],
      ),
    );
  }
}

class LocalWorkHistoryScreen extends StatefulWidget {
  const LocalWorkHistoryScreen({super.key});
  @override
  State<LocalWorkHistoryScreen> createState() => _LocalWorkHistoryScreenState();
}

class _LocalWorkHistoryScreenState extends State<LocalWorkHistoryScreen> {
  List> _items = >[];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final list = await LocalWorkHistoryStore.getAllWorks();
    if (!mounted) return;
    setState(() {
      _items = list;
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('पुराने कन्फ़र्म काम')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _items.isEmpty
              ? const Center(
                  child: Text('अभी कोई पुराना काम सेव नहीं है।',
                      style: TextStyle(fontSize: 17)),
                )
              : ListView.builder(
                  padding: const EdgeInsets.all(12),
                  itemCount: _items.length,
                  itemBuilder: (context, idx) {
                    final m = _items[idx];
                    final p = WorkPostModel.fromMap(
                        (m['id'] ?? 'local_$idx').toString(), m);
                    final comm = WorkCommissionService.commission(p.finalAmount);
                    return Card(
                      margin: const EdgeInsets.only(bottom: 12),
                      child: ListTile(
                        title: Text(p.title,
                            style: const TextStyle(
                                fontSize: 18, fontWeight: FontWeight.w800)),
                        subtitle: Text(
                          'फाइनल: ₹${p.finalAmount.toStringAsFixed(0)} • 5% टोकन: ₹${comm.toStringAsFixed(0)}',
                          style: const TextStyle(fontSize: 15),
                        ),
                      ),
                    );
                  },
                ),
    );
  }
}

class EndoWorkDashboardScreen extends StatefulWidget {
  final HubUserModel currentUser;
  final int initialTabIndex;
  const EndoWorkDashboardScreen({
    super.key,
    required this.currentUser,
    this.initialTabIndex = 0,
  });
  @override
  State<EndoWorkDashboardScreen> createState() =>
      _EndoWorkDashboardScreenState();
}

class _EndoWorkDashboardScreenState extends State<EndoWorkDashboardScreen> {
  final _worksRef = FirebaseDatabase.instance.ref().child('work_bids_posts');
  final _labourRef = FirebaseDatabase.instance.ref().child('labour_profiles');
  final _searchCtrl = TextEditingController();

  late int _selectedTab; // 0 = Work, 1 = Available (1-Click)
  int _bulkLabourCount = 3; // 3 se 5 labour ek saath bulane ke liye
  String _searchQuery = '';
  bool _onlyMyWorks = false;
  bool _razorpayLocked = false;
  String _razorpayKey = '';

  double _walletBalance = 500;
  double _lockedTokenBalance = 0;

  @override
  void initState() {
    super.initState();
    _selectedTab = widget.initialTabIndex.clamp(0, 1);
    _walletBalance = widget.currentUser.walletBalance;
    _lockedTokenBalance = widget.currentUser.lockedTokenBalance;
    _loadRazorpayConfig();
    _syncWalletFromFirebase();
  }

  Future<void> _loadRazorpayConfig() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    setState(() {
      _razorpayKey = prefs.getString(kPrefRazorpayKey) ?? '';
      _razorpayLocked = prefs.getBool(kPrefRazorpayLocked) ?? false;
    });
  }

  Future<void> _syncWalletFromFirebase() async {
    try {
      final snap = await FirebaseDatabase.instance
          .ref()
          .child('bid_hub_users')
          .child(widget.currentUser.phone)
          .get();
      if (snap.exists && snap.value is Map && mounted) {
        final u =
            HubUserModel.fromMap(widget.currentUser.phone, snap.value as Map);
        setState(() {
          _walletBalance = u.walletBalance;
          _lockedTokenBalance = u.lockedTokenBalance;
        });
      }
    } catch (_) {}
  }

  Future<void> _saveWalletState() async {
    await FirebaseDatabase.instance
        .ref()
        .child('bid_hub_users')
        .child(widget.currentUser.phone)
        .update(<String, dynamic>{
      'walletBalance': _walletBalance,
      'lockedTokenBalance': _lockedTokenBalance,
    });
  }

  Future<void> _openRazorpayGearDialog() async {
    if (_razorpayLocked) return;
    final ctrl = TextEditingController(text: _razorpayKey);
    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Razorpay Key Setup (One-Time)'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text(
              'एक बार Key सेव होते ही Gear Icon और Key बॉक्स हट जाएगा।',
              style: TextStyle(fontSize: 13),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: ctrl,
              decoration: const InputDecoration(
                labelText: 'Razorpay Key ID (rzp_live_...)',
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
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('सेव व लॉक करें'),
          ),
        ],
      ),
    );
    if (saved == true && ctrl.text.trim().isNotEmpty) {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(kPrefRazorpayKey, ctrl.text.trim());
      await prefs.setBool(kPrefRazorpayLocked, true);
      if (!mounted) return;
      setState(() {
        _razorpayKey = ctrl.text.trim();
        _razorpayLocked = true;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Razorpay Key सेव हो गई और लॉक हो गई।')),
      );
    }
  }

  Future<void> _addTokenTopup(double amount) async {
    setState(() => _walletBalance += amount);
    await _saveWalletState();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          '₹${amount.toStringAsFixed(0)} क्रेडिट वॉलेट में जुड़ा${_razorpayKey.isNotEmpty ? " (Key: $_razorpayKey)" : ""}।',
        ),
      ),
    );
  }

  Future<void> _openCreateLabourSheet() async {
    final nameCtrl = TextEditingController();
    final skillCtrl = TextEditingController(text: 'मिस्त्री');
    final phoneCtrl = TextEditingController();
    final areaCtrl = TextEditingController(text: widget.currentUser.address);
    final bhadaCtrl = TextEditingController(text: '150');
    bool available = true;

    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModalState) => Padding(
          padding: EdgeInsets.only(
            bottom: MediaQuery.of(ctx).viewInsets.bottom + 18,
            left: 16,
            right: 16,
            top: 18,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                'नई लेबर / मिस्त्री प्रोफ़ाइल बनाएं',
                style: TextStyle(fontSize: 19, fontWeight: FontWeight.w900),
              ),
              const SizedBox(height: 10),
              TextField(
                  controller: nameCtrl,
                  decoration: const InputDecoration(labelText: 'नाम *')),
              TextField(
                  controller: skillCtrl,
                  decoration: const InputDecoration(
                      labelText: 'काम (मिस्त्री / हेल्पर / प्लंबर)')),
              TextField(
                  controller: phoneCtrl,
                  keyboardType: TextInputType.phone,
                  decoration: const InputDecoration(labelText: 'मोबाइल नंबर *')),
              TextField(
                  controller: areaCtrl,
                  decoration: const InputDecoration(labelText: 'इलाका')),
              TextField(
                  controller: bhadaCtrl,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(labelText: 'भाड़ा (₹)')),
              SwitchListTile(
                title: const Text('अभी खाली (Available)'),
                value: available,
                onChanged: (v) => setModalState(() => available = v),
              ),
              const SizedBox(height: 10),
              ElevatedButton(
                onPressed: () async {
                  if (nameCtrl.text.trim().isEmpty ||
                      phoneCtrl.text.trim().length < 10) {
                    return;
                  }
                  final ref = _labourRef.push();
                  final model = LabourProfileModel(
                    id: ref.key ?? '',
                    name: nameCtrl.text.trim(),
                    skill: skillCtrl.text.trim().isEmpty
                        ? 'लेबर'
                        : skillCtrl.text.trim(),
                    phone: _normalizePhoneKey(phoneCtrl.text.trim()),
                    area: areaCtrl.text.trim(),
                    bhadaRate: double.tryParse(bhadaCtrl.text.trim()) ?? 0,
                    isAvailable: available,
                    ownerPhone: widget.currentUser.phone,
                    createdAt: DateTime.now().millisecondsSinceEpoch,
                  );
                  await ref.set(model.toMap());
                  if (ctx.mounted) Navigator.pop(ctx);
                },
                child: const Text('प्रोफ़ाइल सेव करें'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _deleteLabourProfile(String id) async {
    await _labourRef.child(id).remove();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('प्रोफ़ाइल डिलीट हो गई।')),
    );
  }

  Future<void> _bookLabourOneClick(LabourProfileModel labour) async {
    final totalCost = kInstantLabourCredit + labour.bhadaRate;
    if (_walletBalance < kInstantLabourCredit) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('वॉलेट में ₹20 क्रेडिट कम है। टॉप-अप करें।')),
      );
      return;
    }
    setState(() => _walletBalance -= kInstantLabourCredit);
    await _saveWalletState();
    await _labourRef
        .child(labour.id)
        .update(<String, dynamic>{'isAvailable': false});
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          '${labour.name} बुक हो गया! ₹20 क्रेडिट कटा + भाड़ा ₹${labour.bhadaRate.toStringAsFixed(0)} (कुल ₹${totalCost.toStringAsFixed(0)})।',
        ),
      ),
    );
    if (labour.phone.isNotEmpty) {
      await _openWhatsAppContact(context, labour.phone);
    }
  }

  Future<void> _bookBulkLabour(List<LabourProfileModel> availableList) async {
    final int count = _bulkLabourCount.clamp(3, 5);
    if (availableList.length < count) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'अभी सिर्फ़ ${availableList.length} लेबर/मिस्त्री खाली हैं ($count चाहिए)।',
          ),
        ),
      );
      return;
    }
    final double creditNeeded = kInstantLabourCredit * count;
    if (_walletBalance < creditNeeded) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'वॉलेट में ₹${creditNeeded.toStringAsFixed(0)} क्रेडिट कम है। टॉप-अप करें।',
          ),
        ),
      );
      return;
    }

    final selected = availableList.take(count).toList();
    double totalBhada = 0;
    for (final l in selected) {
      totalBhada += l.bhadaRate;
      await _labourRef
          .child(l.id)
          .update(<String, dynamic>{'isAvailable': false});
    }

    setState(() => _walletBalance -= creditNeeded);
    await _saveWalletState();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          '$count लेबर/मिस्त्री बुक! क्रेडिट ₹${creditNeeded.toStringAsFixed(0)} + कुल भाड़ा ₹${totalBhada.toStringAsFixed(0)}।',
        ),
      ),
    );
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _logoutAndSwitchId() async {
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
    final bool isOwner = !widget.currentUser.canBid;

    return Scaffold(
      appBar: AppBar(
        toolbarHeight: 64,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              kAppBrandName,
              style: TextStyle(fontSize: 21, fontWeight: FontWeight.w900),
            ),
            Text(
              'वॉलेट: ₹${_walletBalance.toStringAsFixed(0)} • लॉक: ₹${_lockedTokenBalance.toStringAsFixed(0)}',
              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
            ),
          ],
        ),
        actions: [
          if (!_razorpayLocked)
            IconButton(
              tooltip: 'Razorpay Setup',
              icon: const Icon(Icons.settings_rounded, size: 25),
              onPressed: _openRazorpayGearDialog,
            ),
          IconButton(
            tooltip: '₹500 क्रेडिट जोड़ें',
            icon: const Icon(Icons.account_balance_wallet_rounded, size: 25),
            onPressed: () => _addTokenTopup(500),
          ),
          IconButton(
            tooltip: 'पुराने काम',
            icon: const Icon(Icons.history_rounded, size: 25),
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const LocalWorkHistoryScreen()),
            ),
          ),
          IconButton(
            tooltip: 'ID बदलें',
            icon: const Icon(Icons.logout_rounded,
                size: 25, color: Color(0xFFDC2626)),
            onPressed: _logoutAndSwitchId,
          ),
        ],
      ),
      body: Column(
        children: [
          Container(
            color: Colors.white,
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
            child: Column(
              children: [
                Row(
                  children: [
                    Expanded(
                      child: ElevatedButton(
                        onPressed: () => setState(() => _selectedTab = 0),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: _selectedTab == 0
                              ? const Color(0xFF0F172A)
                              : const Color(0xFFE2E8F0),
                          foregroundColor: _selectedTab == 0
                              ? Colors.white
                              : const Color(0xFF0F172A),
                        ),
                        child: const Text('Work (5% टोकन)',
                            style: TextStyle(fontWeight: FontWeight.w800)),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: ElevatedButton(
                        onPressed: () => setState(() => _selectedTab = 1),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: _selectedTab == 1
                              ? const Color(0xFF059669)
                              : const Color(0xFFE2E8F0),
                          foregroundColor: _selectedTab == 1
                              ? Colors.white
                              : const Color(0xFF0F172A),
                        ),
                        child: const Text('Available (1-Click)',
                            style: TextStyle(fontWeight: FontWeight.w800)),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: _searchCtrl,
                  style: const TextStyle(fontSize: 16),
                  onChanged: (v) =>
                      setState(() => _searchQuery = v.trim().toLowerCase()),
                  decoration: InputDecoration(
                    hintText: _selectedTab == 0
                        ? 'काम या इलाका खोजें...'
                        : 'मिस्त्री / लेबर या इलाका खोजें...',
                    prefixIcon: const Icon(Icons.search_rounded),
                    filled: true,
                    fillColor: const Color(0xFFF1F5F9),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: BorderSide.none,
                    ),
                  ),
                ),
                if (_selectedTab == 0 && isOwner) ...[
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      FilterChip(
                        label: const Text('सिर्फ़ मेरे काम'),
                        selected: _onlyMyWorks,
                        onSelected: (v) => setState(() => _onlyMyWorks = v),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
          Expanded(
            child: _selectedTab == 0
                ? _buildFullWidthWorksList()
                : _buildAvailableLabourTab(),
          ),
        ],
      ),
      floatingActionButton: _selectedTab == 0
          ? (isOwner
              ? FloatingActionButton.extended(
                  onPressed: () => showModalBottomSheet(
                    context: context,
                    isScrollControlled: true,
                    builder: (_) => EndoPostWorkSheet(
                      worksRef: _worksRef,
                      currentUser: widget.currentUser,
                    ),
                  ),
                  icon: const Icon(Icons.add_rounded),
                  label: const Text('काम डालें'),
                )
              : null)
          : FloatingActionButton.extended(
              onPressed: _openCreateLabourSheet,
              icon: const Icon(Icons.person_add_alt_1_rounded),
              label: const Text('मिस्त्री जोड़ें'),
            ),
    );
  }

  Widget _buildAvailableLabourTab() {
    return StreamBuilder<DatabaseEvent>(
      stream: _labourRef.onValue,
      builder: (context, snap) {
        final list = <LabourProfileModel>[];
        final raw = snap.data?.snapshot.value;
        if (raw is Map) {
          raw.forEach((k, v) {
            if (v is Map) {
              final item = LabourProfileModel.fromMap(k.toString(), v);
              if (_searchQuery.isNotEmpty) {
                final hay =
                    '${item.name} ${item.skill} ${item.area}'.toLowerCase();
                if (!hay.contains(_searchQuery)) return;
              }
              list.add(item);
            }
          });
        }
        final availableList = list.where((e) => e.isAvailable).toList();
        final freeCount = availableList.length;
        final busyCount = list.length - freeCount;
        final double bulkCredit = kInstantLabourCredit * _bulkLabourCount;

        return Column(
          children: [
            Container(
              width: double.infinity,
              color: const Color(0xFFECFDF5),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              child: Text(
                'खाली: $freeCount • काम पर: $busyCount • क्रेडिट: ₹20/लेबर + भाड़ा',
                style: const TextStyle(
                  fontWeight: FontWeight.w800,
                  color: Color(0xFF065F46),
                ),
              ),
            ),
            Card(
              margin: const EdgeInsets.fromLTRB(12, 8, 12, 4),
              child: Padding(
                padding: const EdgeInsets.all(10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Text(
                      'एक साथ 3 से 5 लेबर/मिस्त्री बुलाएं:',
                      style: TextStyle(fontWeight: FontWeight.w800),
                    ),
                    const SizedBox(height: 6),
                    Row(
                      children: [
                        for (final n in <int>[3, 4, 5]) ...[
                          ChoiceChip(
                            label: Text('$n लेबर'),
                            selected: _bulkLabourCount == n,
                            onSelected: (_) =>
                                setState(() => _bulkLabourCount = n),
                          ),
                          const SizedBox(width: 8),
                        ],
                        const Spacer(),
                        ElevatedButton(
                          onPressed: () => _bookBulkLabour(availableList),
                          child: Text(
                            'बुक (₹${bulkCredit.toStringAsFixed(0)} + भाड़ा)',
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            Expanded(
              child: list.isEmpty
                  ? const Center(
                      child: Text('अभी कोई लेबर/मिस्त्री प्रोफ़ाइल नहीं है।'))
                  : ListView.builder(
                      padding: const EdgeInsets.fromLTRB(12, 8, 12, 90),
                      itemCount: list.length,
                      itemBuilder: (context, i) {
                        final l = list[i];
                        return Card(
                          margin: const EdgeInsets.only(bottom: 10),
                          child: ListTile(
                            title: Text(
                              '${l.name} (${l.skill})',
                              style:
                                  const TextStyle(fontWeight: FontWeight.w800),
                            ),
                            subtitle: Text(
                              '${l.area} • भाड़ा ₹${l.bhadaRate.toStringAsFixed(0)} • ${l.isAvailable ? "खाली" : "काम पर"}',
                            ),
                            trailing: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (l.isAvailable)
                                  ElevatedButton(
                                    onPressed: () => _bookLabourOneClick(l),
                                    child: const Text('1-Click'),
                                  ),
                                IconButton(
                                  icon: const Icon(Icons.delete_outline_rounded,
                                      color: Color(0xFFDC2626)),
                                  onPressed: () => _deleteLabourProfile(l.id),
                                ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildFullWidthWorksList() {
    final myPhone = _normalizePhoneKey(widget.currentUser.phone);
    return StreamBuilder<DatabaseEvent>(
      stream: _worksRef.onValue,
      builder: (context, snap) {
        final posts = <WorkPostModel>[];
        final raw = snap.data?.snapshot.value;
        if (raw is Map) {
          raw.forEach((k, v) {
            if (v is Map) {
              final p = WorkPostModel.fromMap(k.toString(), v);
              if (p.isExpired24Hours) return;
              if (_onlyMyWorks &&
                  _normalizePhoneKey(p.customerPhone) != myPhone) {
                return;
              }
              if (_searchQuery.isNotEmpty) {
                final hay =
                    '${p.title} ${p.customerAddress} ${p.description}'.toLowerCase();
                if (!hay.contains(_searchQuery)) return;
              }
              posts.add(p);
            }
          });
        }
        posts.sort((a, b) => b.createdAt.compareTo(a.createdAt));
        if (posts.isEmpty) {
          return const Center(
            child: Text('अभी कोई काम नहीं मिला।',
                style: TextStyle(fontSize: 18)),
          );
        }
        return ListView.builder(
          padding: const EdgeInsets.fromLTRB(10, 10, 10, 96),
          itemCount: posts.length,
          itemBuilder: (context, i) {
            final p = posts[i];
            final hasPhotos = p.photoList.isNotEmpty;
            return Card(
              margin: const EdgeInsets.only(bottom: 14),
              clipBehavior: Clip.antiAlias,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
              ),
              child: InkWell(
                onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => EndoWorkBidScreen(
                      work: p,
                      workRef: _worksRef.child(p.id),
                      currentUser: widget.currentUser,
                    ),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (hasPhotos)
                      GestureDetector(
                        onTap: () => _openZoomablePhotosViewer(
                          context: context,
                          photos: p.photoList,
                          initialIndex: 0,
                        ),
                        child: _buildBase64Thumb(
                          base64Str: p.firstPhoto,
                          width: double.infinity,
                          height: 220,
                          fallback: const SizedBox(
                            height: 180,
                            child: Center(child: Icon(Icons.image, size: 48)),
                          ),
                        ),
                      ),
                    Padding(
                      padding: const EdgeInsets.all(14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            p.title,
                            style: const TextStyle(
                              fontSize: 20,
                              fontWeight: FontWeight.w900,
                              color: Color(0xFF0F172A),
                            ),
                          ),
                          if (p.customerAddress.isNotEmpty) ...[
                            const SizedBox(height: 4),
                            Text(
                              p.customerAddress,
                              style: const TextStyle(
                                  fontSize: 14, color: Color(0xFF475569)),
                            ),
                          ],
                          const SizedBox(height: 8),
                          Text(
                            p.status == 'FINALIZED'
                                ? 'फाइनल: ₹${p.finalAmount.toStringAsFixed(0)} • 5% टोकन: ₹${WorkCommissionService.commission(p.finalAmount).toStringAsFixed(0)}'
                                : p.status == 'CANCELLED'
                                    ? 'कैंसल • टोकन क्रेडिट वॉलेट में वापस'
                                    : 'बिड चालू • 5% टोकन क्रेडिट',
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w800,
                              color: p.status == 'CANCELLED'
                                  ? const Color(0xFFDC2626)
                                  : const Color(0xFF059669),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }
}

class EndoPostWorkSheet extends StatefulWidget {
  final DatabaseReference worksRef;
  final HubUserModel currentUser;
  const EndoPostWorkSheet({
    super.key,
    required this.worksRef,
    required this.currentUser,
  });
  @override
  State<EndoPostWorkSheet> createState() => _EndoPostWorkSheetState();
}

class _EndoPostWorkSheetState extends State<EndoPostWorkSheet> {
  final _titleCtrl = TextEditingController();
  final _addressCtrl = TextEditingController();
  final _descCtrl = TextEditingController();
  final List<String> _photos = <String>[];
  bool _saving = false;

  Future<void> _pickPhotos() async {
    final picked = await _pickMultipleImagesAsBase64();
    if (picked.isNotEmpty && mounted) {
      setState(() => _photos.addAll(picked));
    }
  }

  Future<void> _submit() async {
    if (widget.currentUser.canBid || _titleCtrl.text.trim().isEmpty) return;
    setState(() => _saving = true);
    try {
      final ref = widget.worksRef.push();
      final post = WorkPostModel(
        id: ref.key ?? '',
        customerPhone: widget.currentUser.phone,
        customerName: widget.currentUser.name,
        customerAddress: _addressCtrl.text.trim().isEmpty
            ? widget.currentUser.address
            : _addressCtrl.text.trim(),
        title: _titleCtrl.text.trim(),
        description: _descCtrl.text.trim(),
        budgetHint: '5% टोकन क्रेडिट',
        photoList: List<String>.from(_photos),
        status: 'OPEN',
        createdAt: DateTime.now().millisecondsSinceEpoch,
      );
      await ref.set(post.toMap());
      if (mounted) Navigator.pop(context);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(
        bottom: MediaQuery.of(context).viewInsets.bottom + 18,
        left: 16,
        right: 16,
        top: 18,
      ),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              'नया काम डालें (5% टोकन क्रेडिट)',
              style: TextStyle(fontSize: 20, fontWeight: FontWeight.w900),
            ),
            const SizedBox(height: 12),
            ElevatedButton.icon(
              onPressed: _pickPhotos,
              icon: const Icon(Icons.add_photo_alternate_rounded),
              label: Text('फ़ोटो जोड़ें (${_photos.length} चुनी गई)'),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _titleCtrl,
              decoration: const InputDecoration(labelText: 'काम क्या है? *'),
            ),
            TextField(
              controller: _addressCtrl,
              decoration: const InputDecoration(labelText: 'इलाका / पता'),
            ),
            TextField(
              controller: _descCtrl,
              maxLines: 2,
              decoration: const InputDecoration(labelText: 'विवरण'),
            ),
            const SizedBox(height: 16),
            ElevatedButton(
              onPressed: _saving ? null : _submit,
              child: const Text('काम पोस्ट करें'),
            ),
          ],
        ),
      ),
    );
  }
}

class EndoWorkBidScreen extends StatefulWidget {
  final WorkPostModel work;
  final DatabaseReference workRef;
  final HubUserModel currentUser;
  const EndoWorkBidScreen({
    super.key,
    required this.work,
    required this.workRef,
    required this.currentUser,
  });
  @override
  State<EndoWorkBidScreen> createState() => _EndoWorkBidScreenState();
}

class _EndoWorkBidScreenState extends State<EndoWorkBidScreen> {
  final _amtCtrl = TextEditingController(text: '5000');
  final _noteCtrl = TextEditingController();

  void _adjustBid(double delta) {
    final current = double.tryParse(_amtCtrl.text.trim()) ?? 0;
    final next = (current + delta).clamp(500, 10000000);
    setState(() => _amtCtrl.text = next.toStringAsFixed(0));
  }

  Future<void> _placeBid() async {
    final amt = double.tryParse(_amtCtrl.text.trim()) ?? 0;
    if (amt <= 0) return;
    final cleanNote = AntiBypassGuard.sanitizeNote(_noteCtrl.text.trim());
    final ref = widget.workRef.child('bids').push();
    final bid = BidOfferModel(
      id: ref.key ?? '',
      bidderPhone: widget.currentUser.phone,
      bidderName: widget.currentUser.name,
      bidderRole: widget.currentUser.roleTitle,
      bidAmount: amt,
      note: cleanNote,
      completedWorks: widget.currentUser.completedWorks,
      commissionCleared: widget.currentUser.commissionCleared,
      bypassStrikes: widget.currentUser.bypassStrikes,
      createdAt: DateTime.now().millisecondsSinceEpoch,
    );
    await ref.set(bid.toMap());
    _noteCtrl.clear();
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('बिड लग गई।')),
      );
    }
  }

  Future<void> _confirmBid(BidOfferModel bid) async {
    final tokenAmt = WorkCommissionService.commission(bid.bidAmount);
    final userRef = FirebaseDatabase.instance
        .ref()
        .child('bid_hub_users')
        .child(bid.bidderPhone);
    final snap = await userRef.get();
    double wallet = 500;
    double locked = 0;
    if (snap.exists && snap.value is Map) {
      final u = HubUserModel.fromMap(bid.bidderPhone, snap.value as Map);
      wallet = u.walletBalance;
      locked = u.lockedTokenBalance;
    }
    if (wallet < tokenAmt) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'ठेकेदार के वॉलेट में 5% टोकन (₹${tokenAmt.toStringAsFixed(0)}) कम है।',
            ),
          ),
        );
      }
      return;
    }
    await userRef.update(<String, dynamic>{
      'walletBalance': wallet - tokenAmt,
      'lockedTokenBalance': locked + tokenAmt,
    });

    final nowMs = DateTime.now().millisecondsSinceEpoch;
    await widget.workRef.update(<String, dynamic>{
      'status': 'FINALIZED',
      'finalBidderPhone': bid.bidderPhone,
      'finalBidderName': bid.bidderName,
      'finalAmount': bid.bidAmount,
      'finalCommission': tokenAmt,
      'finalizedAt': nowMs,
    });
    await LocalWorkHistoryStore.saveFinalizedWork(
      <String, dynamic>{
        ...widget.work.toMap(),
        'status': 'FINALIZED',
        'finalAmount': bid.bidAmount,
        'finalCommission': tokenAmt,
      },
      roleTag: 'मालिक',
    );
  }

  Future<void> _cancelWorkAndRefundToken() async {
    final tokenAmt = widget.work.finalCommission > 0
        ? widget.work.finalCommission
        : WorkCommissionService.commission(widget.work.finalAmount);
    if (widget.work.finalBidderPhone.isNotEmpty && tokenAmt > 0) {
      final userRef = FirebaseDatabase.instance
          .ref()
          .child('bid_hub_users')
          .child(widget.work.finalBidderPhone);
      final snap = await userRef.get();
      if (snap.exists && snap.value is Map) {
        final u = HubUserModel.fromMap(
            widget.work.finalBidderPhone, snap.value as Map);
        final nextLocked =
            (u.lockedTokenBalance - tokenAmt).clamp(0.0, double.infinity);
        await userRef.update(<String, dynamic>{
          'walletBalance': u.walletBalance + tokenAmt,
          'lockedTokenBalance': nextLocked,
        });
      }
    }
    await widget.workRef.update(<String, dynamic>{'status': 'CANCELLED'});
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          'काम कैंसल हुआ — ₹${tokenAmt.toStringAsFixed(0)} क्रेडिट अगले काम के लिए वॉलेट में वापस।',
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final myPhone = _normalizePhoneKey(widget.currentUser.phone);
    final isOwner = _normalizePhoneKey(widget.work.customerPhone) == myPhone;
    final amt = double.tryParse(_amtCtrl.text.trim()) ?? 0;
    final comm5 = WorkCommissionService.commission(amt);

    return Scaffold(
      appBar: AppBar(
        title: Text(widget.work.title,
            style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w800)),
        actions: [
          if (isOwner && widget.work.status == 'FINALIZED')
            TextButton(
              onPressed: _cancelWorkAndRefundToken,
              child: const Text('कैंसल',
                  style: TextStyle(color: Color(0xFFDC2626))),
            ),
        ],
      ),
      body: Column(
        children: [
          if (!isOwner && widget.work.status == 'OPEN')
            Card(
              margin: const EdgeInsets.all(12),
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  children: [
                    Row(
                      children: [
                        IconButton.filledTonal(
                          onPressed: () => _adjustBid(-500),
                          icon: const Icon(Icons.remove_rounded),
                        ),
                        Expanded(
                          child: TextField(
                            controller: _amtCtrl,
                            textAlign: TextAlign.center,
                            keyboardType: TextInputType.number,
                            onChanged: (_) => setState(() {}),
                            decoration:
                                const InputDecoration(labelText: 'बिड (₹)'),
                          ),
                        ),
                        IconButton.filledTonal(
                          onPressed: () => _adjustBid(500),
                          icon: const Icon(Icons.add_rounded),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(
                      '5% टोकन क्रेडिट: ₹${comm5.toStringAsFixed(0)} • नेट: ₹${WorkCommissionService.netAfterCommission(amt).toStringAsFixed(0)}',
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                    TextField(
                      controller: _noteCtrl,
                      decoration: const InputDecoration(labelText: 'नोट'),
                    ),
                    const SizedBox(height: 8),
                    SizedBox(
                      width: double.infinity,
                      child: ElevatedButton(
                        onPressed: _placeBid,
                        child: const Text('बिड लगाएं'),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          Expanded(
            child: StreamBuilder<DatabaseEvent>(
              stream: widget.workRef.child('bids').onValue,
              builder: (context, snap) {
                final bids = <BidOfferModel>[];
                final raw = snap.data?.snapshot.value;
                if (raw is Map) {
                  raw.forEach((k, v) {
                    if (v is Map) {
                      bids.add(BidOfferModel.fromMap(k.toString(), v));
                    }
                  });
                }
                bids.sort((a, b) => b.priorityScore.compareTo(a.priorityScore));
                return ListView.builder(
                  itemCount: bids.length,
                  itemBuilder: (context, i) {
                    final b = bids[i];
                    final unlocked = widget.work.status == 'FINALIZED' &&
                        widget.work.finalBidderPhone == b.bidderPhone;
                    return Card(
                      margin: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 6),
                      child: ListTile(
                        leading: CircleAvatar(child: Text('#${i + 1}')),
                        title: Text(
                          '₹${b.bidAmount.toStringAsFixed(0)} — ${b.bidderName}',
                          style: const TextStyle(fontWeight: FontWeight.w800),
                        ),
                        subtitle: Text(
                          'काम: ${b.completedWorks} • स्कोर: ${b.priorityScore.toStringAsFixed(0)}',
                        ),
                        trailing: isOwner && widget.work.status == 'OPEN'
                            ? ElevatedButton(
                                onPressed: () => _confirmBid(b),
                                child: const Text('कन्फ़र्म'),
                              )
                            : (unlocked && b.bidderPhone.isNotEmpty
                                ? IconButton(
                                    icon: const Icon(Icons.chat,
                                        color: Color(0xFF059669)),
                                    onPressed: () => _openWhatsAppContact(
                                        context, b.bidderPhone),
                                  )
                                : null),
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
  }
}

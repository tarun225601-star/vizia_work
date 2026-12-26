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

// शुरुआत में सिर्फ़ वर्क (काम) पर 5% कमीशन
const double kWorkCommissionRate = 0.05;
const int kAutoDeleteAfterFinalizedMs = 24 * 60 * 60 * 1000;

const String kPrefPhoneKey = 'endo_work_phone';
const String kPrefLocalHistoryList = 'endo_finalized_works_v1';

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
  static Future saveFinalizedWork(
    Map workMap, {
    required String roleTag,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    final List rawList = prefs.getStringList(kPrefLocalHistoryList) ?? [];
    final String workId = (workMap['id'] ?? '').toString();

    final Map entry = {
      ...workMap,
      'historyRole': roleTag,
      'savedLocallyAt': DateTime.now().millisecondsSinceEpoch,
    };

    final List updated = [];
    for (final itemStr in rawList) {
      try {
        final decoded = jsonDecode(itemStr.toString());
        if (decoded is Map && workId.isNotEmpty && decoded['id'] == workId) {
          continue;
        }
      } catch (_) {}
      updated.add(itemStr.toString());
    }

    updated.insert(0, jsonEncode(entry));
    final List typed = updated.map((e) => e.toString()).toList();
    await prefs.setStringList(kPrefLocalHistoryList, List.castFrom(typed));
  }

  static Future getAllWorks() async {
    final prefs = await SharedPreferences.getInstance();
    final List rawList = prefs.getStringList(kPrefLocalHistoryList) ?? [];
    final List result = [];
    for (final itemStr in rawList) {
      try {
        final decoded = jsonDecode(itemStr.toString());
        if (decoded is Map) result.add(Map.from(decoded));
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

Future _pickMultipleImagesAsBase64() async {
  final ImagePicker picker = ImagePicker();
  final List pickedList = await picker.pickMultiImage(
    maxWidth: 960,
    imageQuality: 60,
  );
  if (pickedList.isEmpty) return [];

  final List encoded = [];
  for (final xfile in pickedList) {
    try {
      final Uint8List bytes = await (xfile as XFile).readAsBytes();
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
  required List photos,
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
  final List photos;
  final int initialIndex;
  const _ZoomablePhotoGalleryScreen({
    required this.photos,
    required this.initialIndex,
  });

  @override
  State createState() => _ZoomablePhotoGalleryScreenState();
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
          'फ़ोटो ${_currentIdx + 1} / ${widget.photos.length} (ज़ूम इन/आउट)',
          style: const TextStyle(fontSize: 16),
        ),
      ),
      body: PageView.builder(
        controller: _pageCtrl,
        itemCount: widget.photos.length,
        onPageChanged: (i) => setState(() => _currentIdx = i),
        itemBuilder: (context, index) {
          final Uint8List? bytes =
              _decodeBase64Image(widget.photos[index].toString());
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
    required this.createdAt,
  });

  Map toMap() => {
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
      createdAt: (map['createdAt'] as num?)?.toInt() ?? 0,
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
  final List photoList;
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

  String get firstPhoto => photoList.isNotEmpty ? photoList.first.toString() : '';

  bool get isExpired24Hours {
    if (status != 'FINALIZED' || finalizedAt <= 0) return false;
    return (DateTime.now().millisecondsSinceEpoch - finalizedAt) >=
        kAutoDeleteAfterFinalizedMs;
  }

  Map toMap() => {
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
    final List parsedPhotos = [];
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

  Map toMap() => {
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

Future _openWhatsAppContact(BuildContext context, String phone) async {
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
  State createState() => _EntryGateScreenState();
}

class _EntryGateScreenState extends State<EntryGateScreen> {
  @override
  void initState() {
    super.initState();
    _checkUser();
  }

  Future _checkUser() async {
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
            ? EndoWorkDashboardScreen(currentUser: userObj)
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
              'शुरुआत में सिर्फ़ वर्क पर 5% कमीशन • क्लियर हिसाब वालों की बिड सबसे ऊपर।',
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
                'तुमको काम करना है (बिड लगाएं)',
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
                'काम कराना है (काम डालें)',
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
  State createState() => _CreateIdScreenState();
}

class _CreateIdScreenState extends State<CreateIdScreen> {
  final _phoneCtrl = TextEditingController();
  final _passCtrl = TextEditingController();
  final _addressCtrl = TextEditingController();
  final _nameCtrl = TextEditingController();
  bool _saving = false;

  Future _saveId() async {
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
      Navigator.pushAndRemoveUntil(
        context,
        MaterialPageRoute(
          builder: (_) => EndoWorkDashboardScreen(currentUser: profile),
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
  State createState() => _LocalWorkHistoryScreenState();
}

class _LocalWorkHistoryScreenState extends State<LocalWorkHistoryScreen> {
  List _items = [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future _load() async {
    final list = (await LocalWorkHistoryStore.getAllWorks()) as List;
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
                    final Map m = _items[idx] is Map ? _items[idx] as Map : {};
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
                          'फाइनल: ₹${p.finalAmount.toStringAsFixed(0)} • 5% कमीशन: ₹${comm.toStringAsFixed(0)}',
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
  const EndoWorkDashboardScreen({super.key, required this.currentUser});
  @override
  State createState() => _EndoWorkDashboardScreenState();
}

class _EndoWorkDashboardScreenState extends State<EndoWorkDashboardScreen> {
  final _worksRef = FirebaseDatabase.instance.ref().child('work_bids_posts');
  final _searchCtrl = TextEditingController();
  String _searchQuery = '';
  bool _onlyMyWorks = false;

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future _logoutAndSwitchId() async {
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
              '${widget.currentUser.name} • वर्क 5% कमीशन',
              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
            ),
          ],
        ),
        actions: [
          IconButton(
            tooltip: 'पुराने काम',
            icon: const Icon(Icons.history_rounded, size: 26),
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const LocalWorkHistoryScreen()),
            ),
          ),
          IconButton(
            tooltip: 'दूसरा नंबर / ID बदलें',
            icon: const Icon(Icons.logout_rounded,
                size: 26, color: Color(0xFFDC2626)),
            onPressed: _logoutAndSwitchId,
          ),
        ],
      ),
      body: Column(
        children: [
          Container(
            color: Colors.white,
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
            child: Column(
              children: [
                TextField(
                  controller: _searchCtrl,
                  style: const TextStyle(fontSize: 17),
                  onChanged: (v) =>
                      setState(() => _searchQuery = v.trim().toLowerCase()),
                  decoration: InputDecoration(
                    hintText: 'काम या इलाका खोजें...',
                    prefixIcon: const Icon(Icons.search_rounded, size: 26),
                    suffixIcon: _searchQuery.isEmpty
                        ? null
                        : IconButton(
                            icon: const Icon(Icons.clear_rounded),
                            onPressed: () {
                              _searchCtrl.clear();
                              setState(() => _searchQuery = '');
                            },
                          ),
                    filled: true,
                    fillColor: const Color(0xFFF1F5F9),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: BorderSide.none,
                    ),
                  ),
                ),
                if (isOwner) ...[
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      FilterChip(
                        label: const Text('सिर्फ़ मेरे काम',
                            style: TextStyle(
                                fontSize: 14, fontWeight: FontWeight.w700)),
                        selected: _onlyMyWorks,
                        onSelected: (v) => setState(() => _onlyMyWorks = v),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
          Expanded(child: _buildFullWidthWorksList()),
        ],
      ),
      floatingActionButton: isOwner
          ? FloatingActionButton.extended(
              onPressed: () => showModalBottomSheet(
                context: context,
                isScrollControlled: true,
                builder: (_) => EndoPostWorkSheet(
                  worksRef: _worksRef,
                  currentUser: widget.currentUser,
                ),
              ),
              icon: const Icon(Icons.add_rounded, size: 26),
              label: const Text(
                'काम डालें',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
              ),
            )
          : null,
    );
  }

  Widget _buildFullWidthWorksList() {
    final myPhone = _normalizePhoneKey(widget.currentUser.phone);
    return StreamBuilder<DatabaseEvent>(
      stream: _worksRef.onValue,
      builder: (context, snap) {
        final posts = [];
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
        posts.sort((a, b) => (b as WorkPostModel)
            .createdAt
            .compareTo((a as WorkPostModel).createdAt));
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
            final p = posts[i] as WorkPostModel;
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
                        child: Stack(
                          children: [
                            _buildBase64Thumb(
                              base64Str: p.firstPhoto,
                              width: double.infinity,
                              height: 240,
                              fallback: const SizedBox(
                                height: 210,
                                child: Center(child: Icon(Icons.image, size: 48)),
                              ),
                            ),
                            Positioned(
                              right: 10,
                              bottom: 10,
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 12, vertical: 6),
                                decoration: BoxDecoration(
                                  color: Colors.black87,
                                  borderRadius: BorderRadius.circular(20),
                                ),
                                child: Text(
                                  '${p.photoList.length} फ़ोटो • ज़ूम करें',
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 13,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                            ),
                          ],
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
                              fontSize: 21,
                              fontWeight: FontWeight.w900,
                              color: Color(0xFF0F172A),
                            ),
                          ),
                          if (p.customerAddress.isNotEmpty) ...[
                            const SizedBox(height: 4),
                            Text(
                              p.customerAddress,
                              style: const TextStyle(
                                  fontSize: 15, color: Color(0xFF475569)),
                            ),
                          ],
                          const SizedBox(height: 8),
                          Text(
                            p.status == 'FINALIZED'
                                ? 'फाइनल: ₹${p.finalAmount.toStringAsFixed(0)} • 5% कमीशन: ₹${WorkCommissionService.commission(p.finalAmount).toStringAsFixed(0)}'
                                : 'बिड चालू • वर्क पर 5% कमीशन',
                            style: const TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w800,
                              color: Color(0xFF059669),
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
  State createState() => _EndoPostWorkSheetState();
}

class _EndoPostWorkSheetState extends State<EndoPostWorkSheet> {
  final _titleCtrl = TextEditingController();
  final _addressCtrl = TextEditingController();
  final _descCtrl = TextEditingController();
  final List _photos = [];
  bool _saving = false;

  Future _pickPhotos() async {
    final picked = (await _pickMultipleImagesAsBase64()) as List;
    if (picked.isNotEmpty && mounted) {
      setState(() => _photos.addAll(picked));
    }
  }

  Future _submit() async {
    if (widget.currentUser.canBid) return;
    if (_titleCtrl.text.trim().isEmpty) return;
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
        budgetHint: '5% वर्क कमीशन',
        photoList: List.from(_photos),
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
              'नया काम डालें (सिर्फ़ 5% वर्क कमीशन)',
              style: TextStyle(fontSize: 20, fontWeight: FontWeight.w900),
            ),
            const SizedBox(height: 12),
            ElevatedButton.icon(
              onPressed: _pickPhotos,
              icon: const Icon(Icons.add_photo_alternate_rounded, size: 24),
              label: Text(
                'फ़ोटो जोड़ें (${_photos.length} चुनी गई)',
                style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
              ),
            ),
            if (_photos.isNotEmpty) ...[
              const SizedBox(height: 10),
              SizedBox(
                height: 106,
                child: ListView.builder(
                  scrollDirection: Axis.horizontal,
                  itemCount: _photos.length,
                  itemBuilder: (ctx, i) => Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(12),
                      child: _buildBase64Thumb(
                        base64Str: _photos[i].toString(),
                        width: 106,
                        height: 106,
                        fallback: const Icon(Icons.image),
                      ),
                    ),
                  ),
                ),
              ),
            ],
            const SizedBox(height: 10),
            TextField(
              controller: _titleCtrl,
              style: const TextStyle(fontSize: 18),
              decoration: const InputDecoration(labelText: 'काम क्या है? *'),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _addressCtrl,
              style: const TextStyle(fontSize: 17),
              decoration: const InputDecoration(labelText: 'इलाका / पता'),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _descCtrl,
              maxLines: 2,
              style: const TextStyle(fontSize: 17),
              decoration: const InputDecoration(labelText: 'विवरण'),
            ),
            const SizedBox(height: 16),
            ElevatedButton(
              onPressed: _saving ? null : _submit,
              style: ElevatedButton.styleFrom(
                padding: const EdgeInsets.symmetric(vertical: 15),
              ),
              child: const Text(
                'काम पोस्ट करें',
                style: TextStyle(fontSize: 19, fontWeight: FontWeight.w800),
              ),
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
  State createState() => _EndoWorkBidScreenState();
}

class _EndoWorkBidScreenState extends State<EndoWorkBidScreen> {
  final _amtCtrl = TextEditingController(text: '5000');
  final _noteCtrl = TextEditingController();

  void _adjustBid(double delta) {
    final current = double.tryParse(_amtCtrl.text.trim()) ?? 0;
    final next = (current + delta).clamp(500, 10000000);
    setState(() => _amtCtrl.text = next.toStringAsFixed(0));
  }

  Future _placeBid() async {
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

  Future _confirmBid(BidOfferModel bid) async {
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final comm = WorkCommissionService.commission(bid.bidAmount);
    await widget.workRef.update({
      'status': 'FINALIZED',
      'finalBidderPhone': bid.bidderPhone,
      'finalBidderName': bid.bidderName,
      'finalAmount': bid.bidAmount,
      'finalCommission': comm,
      'finalizedAt': nowMs,
    });
    await LocalWorkHistoryStore.saveFinalizedWork(
      {
        ...widget.work.toMap(),
        'status': 'FINALIZED',
        'finalAmount': bid.bidAmount,
        'finalCommission': comm,
      },
      roleTag: 'मालिक',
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
      ),
      body: Column(
        children: [
          if (widget.work.photoList.isNotEmpty)
            SizedBox(
              height: 165,
              child: ListView.builder(
                scrollDirection: Axis.horizontal,
                itemCount: widget.work.photoList.length,
                itemBuilder: (ctx, idx) => GestureDetector(
                  onTap: () => _openZoomablePhotosViewer(
                    context: context,
                    photos: widget.work.photoList,
                    initialIndex: idx,
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(8),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(12),
                      child: _buildBase64Thumb(
                        base64Str: widget.work.photoList[idx].toString(),
                        width: 210,
                        height: 149,
                        fallback: const Icon(Icons.image),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          if (!isOwner && widget.work.status != 'FINALIZED')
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
                          icon: const Icon(Icons.remove_rounded, size: 28),
                        ),
                        Expanded(
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                            child: TextField(
                              controller: _amtCtrl,
                              textAlign: TextAlign.center,
                              keyboardType: TextInputType.number,
                              onChanged: (_) => setState(() {}),
                              style: const TextStyle(
                                  fontSize: 23, fontWeight: FontWeight.w900),
                              decoration:
                                  const InputDecoration(labelText: 'बिड (₹)'),
                            ),
                          ),
                        ),
                        IconButton.filledTonal(
                          onPressed: () => _adjustBid(500),
                          icon: const Icon(Icons.add_rounded, size: 28),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      children: [
                        ActionChip(
                            label: const Text('+500'),
                            onPressed: () => _adjustBid(500)),
                        ActionChip(
                            label: const Text('+1000'),
                            onPressed: () => _adjustBid(1000)),
                        ActionChip(
                            label: const Text('+2000'),
                            onPressed: () => _adjustBid(2000)),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(
                      '5% वर्क कमीशन: ₹${comm5.toStringAsFixed(0)} • नेट: ₹${WorkCommissionService.netAfterCommission(amt).toStringAsFixed(0)}',
                      style: const TextStyle(
                          fontSize: 14, fontWeight: FontWeight.w700),
                    ),
                    TextField(
                      controller: _noteCtrl,
                      style: const TextStyle(fontSize: 16),
                      decoration: const InputDecoration(
                          labelText: 'नोट (नंबर ऑटो-हाइड होगा)'),
                    ),
                    const SizedBox(height: 10),
                    SizedBox(
                      width: double.infinity,
                      child: ElevatedButton(
                        onPressed: _placeBid,
                        style: ElevatedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(vertical: 14),
                        ),
                        child: const Text('बिड लगाएं',
                            style: TextStyle(
                                fontSize: 18, fontWeight: FontWeight.w800)),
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
                final bids = [];
                final raw = snap.data?.snapshot.value;
                if (raw is Map) {
                  raw.forEach((k, v) {
                    if (v is Map) {
                      bids.add(BidOfferModel.fromMap(k.toString(), v));
                    }
                  });
                }
                bids.sort((a, b) => (b as BidOfferModel)
                    .priorityScore
                    .compareTo((a as BidOfferModel).priorityScore));
                return ListView.builder(
                  itemCount: bids.length,
                  itemBuilder: (context, i) {
                    final b = bids[i] as BidOfferModel;
                    final unlocked = widget.work.status == 'FINALIZED' &&
                        widget.work.finalBidderPhone == b.bidderPhone;
                    return Card(
                      margin: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 6),
                      child: ListTile(
                        leading: CircleAvatar(child: Text('#${i + 1}')),
                        title: Text(
                          '₹${b.bidAmount.toStringAsFixed(0)} — ${b.bidderName}',
                          style: const TextStyle(
                              fontSize: 18, fontWeight: FontWeight.w800),
                        ),
                        subtitle: Text(
                          'काम: ${b.completedWorks} • स्कोर: ${b.priorityScore.toStringAsFixed(0)}${b.note.isNotEmpty ? " • ${b.note}" : ""}',
                          style: const TextStyle(fontSize: 14),
                        ),
                        trailing: isOwner && widget.work.status != 'FINALIZED'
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

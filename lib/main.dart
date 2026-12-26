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

const String kAppBrandName = 'Tile and Sanitary Hub';

const String kTabDoWork = 'DO_WORK';
const String kTabGetWorkDone = 'GET_WORK_DONE';

const double kWorkCommissionRate = 0.05;
const double kMaterialMinCommissionRate = 0.03;
const double kMaterialMidCommissionRate = 0.04;
const double kMaterialMaxCommissionRate = 0.05;

const int kAutoDeleteAfterFinalizedMs = 24 * 60 * 60 * 1000;

const String kPrefPhoneKey = 'bid_hub_phone';
const String kPrefLocalHistoryList = 'local_finalized_works_history_v1';

const String kReturnLeftover = 'LEFTOVER_RETURN';
const String kReturnDamage = 'DAMAGE_RETURN';
const String kReturnLocal = 'LOCAL_RETURN';

class CommissionService {
  static double getMaterialRate(String materialType) {
    final String s = materialType.trim().toLowerCase();
    if (s.contains('cement') ||
        s.contains('सीमेंट') ||
        s.contains('sariya') ||
        s.contains('सरिया') ||
        s.contains('steel')) {
      return kMaterialMinCommissionRate;
    }
    if (s.contains('pipe') ||
        s.contains('पाइप') ||
        s.contains('fitting') ||
        s.contains('फ़िटिंग')) {
      return kMaterialMidCommissionRate;
    }
    return kMaterialMaxCommissionRate;
  }

  static String materialRateLabel(String materialType) =>
      '${(getMaterialRate(materialType) * 100).toStringAsFixed(0)}%';

  static String returnRuleLabel(String rule) {
    switch (rule) {
      case kReturnDamage:
        return 'डैमेज माल रिटर्न';
      case kReturnLocal:
        return 'लोकल माल रिटर्न';
      case kReturnLeftover:
      default:
        return 'बचा हुआ माल रिटर्न';
    }
  }

  static double calculateCommission({
    required double workAmount,
    double materialAmount = 0,
    String materialType = 'टाइल / सैनिटरी',
    double returnedMaterialAmount = 0,
    String returnRule = kReturnLeftover,
    bool sellerFaultOnDamage = false,
  }) {
    final double workComm = workAmount * kWorkCommissionRate;
    final double matRate = getMaterialRate(materialType);

    double effectiveMaterial = materialAmount;
    if (returnRule == kReturnDamage && sellerFaultOnDamage) {
      effectiveMaterial = materialAmount;
    } else if (returnRule == kReturnLeftover) {
      effectiveMaterial =
          (materialAmount - returnedMaterialAmount).clamp(0, double.infinity);
    }

    return workComm + (effectiveMaterial * matRate);
  }
}

class AntiBypassGuard {
  static bool containsPhoneNumber(String text) {
    final digitsOnly = text.replaceAll(RegExp(r'[^0-9]'), '');
    if (digitsOnly.length >= 10) return true;
    return RegExp(r'(\+91|0)?[6-9]\d{4,}|\d{3}[-.\s]?\d{3}[-.\s]?\d{4}')
        .hasMatch(text);
  }

  static String sanitizeBidNote(String text) {
    if (!containsPhoneNumber(text)) return text;
    return text.replaceAll(RegExp(r'\d'), '*');
  }
}

class TrustRankingService {
  static double bidPriorityScore({
    required int completedWorksInApp,
    required bool commissionCleared,
    required int bypassStrikes,
    required double bidAmount,
  }) {
    double score = 0;
    score += completedWorksInApp * 30;
    if (commissionCleared) score += 25;
    score -= bypassStrikes * 80;
    score -= (bidAmount / 10000).clamp(0, 15);
    return score;
  }

  static double shopRankingScore({
    required double commissionRate,
    required bool ledgerCleared,
    required bool supportsLeftoverReturn,
    required bool supportsDamageReturn,
    required bool supportsLocalReturn,
    required int bypassStrikes,
  }) {
    double score = commissionRate * 1000;
    if (ledgerCleared) score += 60;
    if (supportsLeftoverReturn) score += 10;
    if (supportsDamageReturn) score += 10;
    if (supportsLocalReturn) score += 10;
    score -= bypassStrikes * 120;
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
        if (decoded is Map) {
          result.add(Map.from(decoded));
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

Future _pickMultipleImagesAsBase64() async {
  final ImagePicker picker = ImagePicker();
  final List pickedList = await picker.pickMultiImage(
    maxWidth: 800,
    imageQuality: 55,
  );
  if (pickedList.isEmpty) return [];

  final List encoded = [];
  for (final xfile in pickedList) {
    try {
      final Uint8List bytes = await (xfile as XFile).readAsBytes();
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
          'फ़ोटो ${_currentIdx + 1} / ${widget.photos.length}',
          style: const TextStyle(fontSize: 15),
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
                  style: TextStyle(color: Colors.white)),
            );
          }
          return InteractiveViewer(
            minScale: 0.8,
            maxScale: 5.0,
            child: Center(child: Image.memory(bytes, fit: BoxFit.contain)),
          );
        },
      ),
    );
  }
}

String _cleanPhoneNumber(String rawPhone) {
  final String digits = rawPhone.replaceAll(RegExp(r'[^0-9]'), '');
  return digits.length == 10 ? '91$digits' : digits;
}

String _normalizePhoneKey(String rawPhone) {
  final String digits = rawPhone.replaceAll(RegExp(r'[^0-9]'), '');
  if (digits.length > 10 && digits.startsWith('91')) {
    return digits.substring(digits.length - 10);
  }
  return digits;
}

String _tabTitle(String tabType) =>
    tabType == kTabDoWork ? 'तुमको काम करना है' : 'काम कराना है';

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

class HubMaterialShop {
  final String id;
  final String name;
  final String area;
  final String phone;
  final String materialType;
  final double commissionRate;
  final bool ledgerCleared;
  final bool supportsLeftoverReturn;
  final bool supportsDamageReturn;
  final bool supportsLocalReturn;
  final int completedOrders;
  final int bypassStrikes;

  HubMaterialShop({
    required this.id,
    required this.name,
    required this.area,
    required this.phone,
    required this.materialType,
    required this.commissionRate,
    required this.ledgerCleared,
    required this.supportsLeftoverReturn,
    required this.supportsDamageReturn,
    required this.supportsLocalReturn,
    required this.completedOrders,
    required this.bypassStrikes,
  });

  double get rankScore => TrustRankingService.shopRankingScore(
        commissionRate: commissionRate,
        ledgerCleared: ledgerCleared,
        supportsLeftoverReturn: supportsLeftoverReturn,
        supportsDamageReturn: supportsDamageReturn,
        supportsLocalReturn: supportsLocalReturn,
        bypassStrikes: bypassStrikes,
      );

  bool get canShowContact =>
      ledgerCleared && commissionRate >= 0.03 && bypassStrikes == 0;

  factory HubMaterialShop.fromMap(String id, Map map) {
    final matType = (map['materialType'] ?? 'टाइल / सैनिटरी').toString();
    final rate = (map['commissionRate'] is num)
        ? (map['commissionRate'] as num).toDouble()
        : CommissionService.getMaterialRate(matType);
    return HubMaterialShop(
      id: id,
      name: (map['name'] ?? 'दुकान').toString(),
      area: (map['area'] ?? '').toString(),
      phone: _normalizePhoneKey((map['phone'] ?? '').toString()),
      materialType: matType,
      commissionRate: rate,
      ledgerCleared: map['ledgerCleared'] == true,
      supportsLeftoverReturn: map['supportsLeftoverReturn'] != false,
      supportsDamageReturn: map['supportsDamageReturn'] != false,
      supportsLocalReturn: map['supportsLocalReturn'] != false,
      completedOrders: (map['completedOrders'] as num?)?.toInt() ?? 0,
      bypassStrikes: (map['bypassStrikes'] as num?)?.toInt() ?? 0,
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
  final String materialType;
  final double materialAmount;
  final String returnRule;
  final List photoList;
  final String status;
  final String finalBidderPhone;
  final String finalBidderName;
  final double finalAmount;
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
    this.materialType = 'टाइल / सैनिटरी',
    this.materialAmount = 0,
    this.returnRule = kReturnLeftover,
    required this.photoList,
    required this.status,
    this.finalBidderPhone = '',
    this.finalBidderName = '',
    this.finalAmount = 0,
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
        'materialType': materialType,
        'materialAmount': materialAmount,
        'returnRule': returnRule,
        'photoList': photoList,
        'photoBase64': firstPhoto,
        'status': status,
        'finalBidderPhone': finalBidderPhone,
        'finalBidderName': finalBidderName,
        'finalAmount': finalAmount,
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
      materialType: (map['materialType'] ?? 'टाइल / सैनिटरी').toString(),
      materialAmount: (map['materialAmount'] as num?)?.toDouble() ?? 0,
      returnRule: (map['returnRule'] ?? kReturnLeftover).toString(),
      photoList: parsedPhotos,
      status: (map['status'] ?? 'OPEN').toString(),
      finalBidderPhone:
          _normalizePhoneKey((map['finalBidderPhone'] ?? '').toString()),
      finalBidderName: (map['finalBidderName'] ?? '').toString(),
      finalAmount: (map['finalAmount'] as num?)?.toDouble() ?? 0,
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

  double get priorityScore => TrustRankingService.bidPriorityScore(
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
    _loadHistory();
  }

  Future _loadHistory() async {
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
      appBar: AppBar(title: const Text('पुराने काम (लोकल स्टोरेज)')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _items.isEmpty
              ? const Center(child: Text('अभी कोई पुराना काम सेव नहीं है।'))
              : ListView.builder(
                  padding: const EdgeInsets.all(12),
                  itemCount: _items.length,
                  itemBuilder: (context, idx) {
                    final Map item =
                        _items[idx] is Map ? _items[idx] as Map : {};
                    final post = WorkPostModel.fromMap(
                      (item['id'] ?? 'local_$idx').toString(),
                      item,
                    );
                    final comm = CommissionService.calculateCommission(
                      workAmount: post.finalAmount,
                      materialAmount: post.materialAmount,
                      materialType: post.materialType,
                      returnRule: post.returnRule,
                    );
                    return Card(
                      margin: const EdgeInsets.only(bottom: 10),
                      child: ListTile(
                        title: Text(post.title),
                        subtitle: Text(
                          'राशि: ₹${post.finalAmount.toStringAsFixed(0)} • कमीशन: ₹${comm.toStringAsFixed(0)} • ${CommissionService.returnRuleLabel(post.returnRule)}',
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
            ? WorkBidsDashboardScreen(currentUser: userObj)
            : const InitialTwoTabsScreen(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return const Scaffold(
      backgroundColor: Color(0xFF1E3A8A),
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
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text('शुरुआत करने के लिए चुनें',
                style: TextStyle(fontSize: 23, fontWeight: FontWeight.w900)),
            const SizedBox(height: 6),
            const Text(
              'वर्क 5%, मटेरियल 3–5%, क्लियर हिसाब वाले सबसे ऊपर।',
              style: TextStyle(fontSize: 13, color: Color(0xFF475569)),
            ),
            const SizedBox(height: 24),
            ElevatedButton(
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => const CreateIdScreen(selectedTab: kTabDoWork),
                ),
              ),
              child: const Text('तुमको काम करना है'),
            ),
            const SizedBox(height: 12),
            ElevatedButton(
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) =>
                      const CreateIdScreen(selectedTab: kTabGetWorkDone),
                ),
              ),
              child: const Text('काम कराना है'),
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
            ? '${_tabTitle(widget.selectedTab)} ($phoneKey)'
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
          builder: (_) => WorkBidsDashboardScreen(currentUser: profile),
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
      appBar: AppBar(title: Text('${_tabTitle(widget.selectedTab)} — ID बनाएं')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          TextField(
              controller: _phoneCtrl,
              decoration: const InputDecoration(labelText: 'मोबाइल नंबर *')),
          TextField(
              controller: _passCtrl,
              obscureText: true,
              decoration: const InputDecoration(labelText: 'पासवर्ड *')),
          TextField(
              controller: _addressCtrl,
              decoration: const InputDecoration(labelText: 'एड्रेस *')),
          TextField(
              controller: _nameCtrl,
              decoration: const InputDecoration(labelText: 'नाम')),
          const SizedBox(height: 16),
          ElevatedButton(
            onPressed: _saving ? null : _saveId,
            child: const Text('ID बनाएं'),
          ),
        ],
      ),
    );
  }
}

class WorkBidsDashboardScreen extends StatefulWidget {
  final HubUserModel currentUser;
  const WorkBidsDashboardScreen({super.key, required this.currentUser});

  @override
  State createState() => _WorkBidsDashboardScreenState();
}

class _WorkBidsDashboardScreenState extends State<WorkBidsDashboardScreen> {
  final _worksRef = FirebaseDatabase.instance.ref().child('work_bids_posts');
  final _shopsRef = FirebaseDatabase.instance.ref().child('material_shops');
  int _tabIndex = 0;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text('${widget.currentUser.name} • वर्क 5% | मटेरियल 3–5%'),
        actions: [
          IconButton(
            icon: const Icon(Icons.history_rounded),
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const LocalWorkHistoryScreen()),
            ),
          ),
        ],
      ),
      body: _tabIndex == 0 ? _buildWorksList() : _buildRankedShopsList(),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _tabIndex,
        onDestinationSelected: (i) => setState(() => _tabIndex = i),
        destinations: const [
          NavigationDestination(icon: Icon(Icons.work), label: 'काम / बिड'),
          NavigationDestination(
              icon: Icon(Icons.storefront), label: 'दुकानें (रैंक)'),
        ],
      ),
      floatingActionButton: _tabIndex == 0
          ? FloatingActionButton.extended(
              onPressed: () => showModalBottomSheet(
                context: context,
                isScrollControlled: true,
                builder: (_) => PostWorkSheet(
                  worksRef: _worksRef,
                  currentUser: widget.currentUser,
                ),
              ),
              label: const Text('काम डालें'),
              icon: const Icon(Icons.add),
            )
          : FloatingActionButton.extended(
              onPressed: () => _addShopDialog(context),
              label: const Text('दुकान जोड़ें'),
              icon: const Icon(Icons.add_business_rounded),
            ),
    );
  }

  Widget _buildWorksList() {
    return StreamBuilder<DatabaseEvent>(
      stream: _worksRef.onValue,
      builder: (context, snap) {
        final posts = [];
        final raw = snap.data?.snapshot.value;
        if (raw is Map) {
          raw.forEach((k, v) {
            if (v is Map) posts.add(WorkPostModel.fromMap(k.toString(), v));
          });
        }
        posts.sort((a, b) =>
            (b as WorkPostModel).createdAt.compareTo((a as WorkPostModel).createdAt));
        if (posts.isEmpty) {
          return const Center(child: Text('अभी कोई काम नहीं है।'));
        }
        return ListView.builder(
          padding: const EdgeInsets.all(12),
          itemCount: posts.length,
          itemBuilder: (context, i) {
            final p = posts[i] as WorkPostModel;
            return Card(
              child: ListTile(
                leading: _buildBase64Thumb(
                  base64Str: p.firstPhoto,
                  width: 52,
                  height: 52,
                  fallback: const Icon(Icons.build_rounded),
                ),
                title: Text(p.title),
                subtitle: Text(
                  '${p.materialType} (${CommissionService.materialRateLabel(p.materialType)}) • ${CommissionService.returnRuleLabel(p.returnRule)}',
                ),
                onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => WorkBidsDetailScreen(
                      work: p,
                      workRef: _worksRef.child(p.id),
                      currentUser: widget.currentUser,
                    ),
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }

  Future _addShopDialog(BuildContext context) async {
    final nameCtrl = TextEditingController();
    final areaCtrl = TextEditingController();
    final phoneCtrl = TextEditingController();
    String matType = 'टाइल / सैनिटरी';
    bool ledgerCleared = false;

    await showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: const Text('नई दुकान जोड़ें'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                    controller: nameCtrl,
                    decoration: const InputDecoration(labelText: 'दुकान का नाम *')),
                TextField(
                    controller: areaCtrl,
                    decoration: const InputDecoration(labelText: 'इलाका *')),
                TextField(
                    controller: phoneCtrl,
                    keyboardType: TextInputType.phone,
                    decoration: const InputDecoration(labelText: 'मोबाइल नंबर *')),
                DropdownButtonFormField(
                  value: matType,
                  items: const [
                    DropdownMenuItem(
                        value: 'सीमेंट / सरिया', child: Text('सीमेंट / सरिया (3%)')),
                    DropdownMenuItem(
                        value: 'पाइप / फ़िटिंग', child: Text('पाइप / फ़िटिंग (4%)')),
                    DropdownMenuItem(
                        value: 'टाइल / सैनिटरी',
                        child: Text('टाइल / सैनिटरी (5%)')),
                  ],
                  onChanged: (v) {
                    if (v != null) setLocal(() => matType = v.toString());
                  },
                ),
                SwitchListTile(
                  title: const Text('हिसाब क्लियर (नंबर खोलें)'),
                  value: ledgerCleared,
                  onChanged: (v) => setLocal(() => ledgerCleared = v),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx), child: const Text('रद्द करें')),
            ElevatedButton(
              onPressed: () async {
                if (nameCtrl.text.trim().isEmpty) return;
                await _shopsRef.push().set({
                  'name': nameCtrl.text.trim(),
                  'area': areaCtrl.text.trim(),
                  'phone': _normalizePhoneKey(phoneCtrl.text.trim()),
                  'materialType': matType,
                  'commissionRate': CommissionService.getMaterialRate(matType),
                  'ledgerCleared': ledgerCleared,
                  'supportsLeftoverReturn': true,
                  'supportsDamageReturn': true,
                  'supportsLocalReturn': true,
                  'completedOrders': 0,
                  'bypassStrikes': 0,
                });
                if (ctx.mounted) Navigator.pop(ctx);
              },
              child: const Text('सेव करें'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildRankedShopsList() {
    return StreamBuilder<DatabaseEvent>(
      stream: _shopsRef.onValue,
      builder: (context, snap) {
        final shops = [];
        final raw = snap.data?.snapshot.value;
        if (raw is Map) {
          raw.forEach((k, v) {
            if (v is Map) {
              shops.add(HubMaterialShop.fromMap(k.toString(), v));
            }
          });
        }
        shops.sort((a, b) => (b as HubMaterialShop)
            .rankScore
            .compareTo((a as HubMaterialShop).rankScore));
        if (shops.isEmpty) {
          return const Center(child: Text('अभी कोई दुकान नहीं है।'));
        }
        return ListView.builder(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 84),
          itemCount: shops.length,
          itemBuilder: (context, i) {
            final s = shops[i] as HubMaterialShop;
            final unlocked = s.canShowContact;
            return Card(
              color: unlocked ? const Color(0xFFF0FDF4) : Colors.white,
              child: ListTile(
                leading: CircleAvatar(child: Text('#${i + 1}')),
                title: Text(s.name),
                subtitle: Text(
                  unlocked
                      ? 'हिसाब क्लियर • नंबर: ${s.phone} • ${(s.commissionRate * 100).toStringAsFixed(0)}%'
                      : 'नंबर लॉक — हिसाब/कमीशन बाकी • स्ट्राइक: ${s.bypassStrikes}',
                ),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (unlocked && s.phone.isNotEmpty)
                      IconButton(
                        icon: const Icon(Icons.chat, color: Color(0xFF059669)),
                        onPressed: () => _openWhatsAppContact(context, s.phone),
                      ),
                    IconButton(
                      icon: const Icon(Icons.delete_outline, color: Colors.red),
                      onPressed: () => _shopsRef.child(s.id).remove(),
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

class PostWorkSheet extends StatefulWidget {
  final DatabaseReference worksRef;
  final HubUserModel currentUser;
  const PostWorkSheet(
      {super.key, required this.worksRef, required this.currentUser});

  @override
  State createState() => _PostWorkSheetState();
}

class _PostWorkSheetState extends State<PostWorkSheet> {
  final _titleCtrl = TextEditingController();
  final _materialAmtCtrl = TextEditingController(text: '0');
  String _materialType = 'टाइल / सैनिटरी';
  String _returnRule = kReturnLeftover;
  final List _photos = [];

  Future _addPhotos() async {
    final picked = (await _pickMultipleImagesAsBase64()) as List;
    if (picked.isNotEmpty && mounted) {
      setState(() => _photos.addAll(picked));
    }
  }

  Future _save() async {
    if (_titleCtrl.text.trim().isEmpty) return;
    final ref = widget.worksRef.push();
    final post = WorkPostModel(
      id: ref.key ?? '',
      customerPhone: widget.currentUser.phone,
      customerName: widget.currentUser.name,
      customerAddress: widget.currentUser.address,
      title: _titleCtrl.text.trim(),
      description: '',
      budgetHint: '',
      materialType: _materialType,
      materialAmount: double.tryParse(_materialAmtCtrl.text.trim()) ?? 0,
      returnRule: _returnRule,
      photoList: List.from(_photos),
      status: 'OPEN',
      createdAt: DateTime.now().millisecondsSinceEpoch,
    );
    await ref.set(post.toMap());
    if (mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(
        bottom: MediaQuery.of(context).viewInsets.bottom + 16,
        left: 16,
        right: 16,
        top: 16,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              ElevatedButton.icon(
                onPressed: _addPhotos,
                icon: const Icon(Icons.add_photo_alternate_rounded),
                label: Text('फ़ोटो (${_photos.length})'),
              ),
            ],
          ),
          TextField(
              controller: _titleCtrl,
              decoration: const InputDecoration(labelText: 'काम क्या है? *')),
          DropdownButtonFormField(
            value: _materialType,
            items: const [
              DropdownMenuItem(
                  value: 'सीमेंट / सरिया', child: Text('सीमेंट / सरिया (3%)')),
              DropdownMenuItem(
                  value: 'पाइप / फ़िटिंग', child: Text('पाइप / फ़िटिंग (4%)')),
              DropdownMenuItem(
                  value: 'टाइल / सैनिटरी', child: Text('टाइल / सैनिटरी (5%)')),
            ],
            onChanged: (v) =>
                setState(() => _materialType = (v ?? _materialType).toString()),
          ),
          TextField(
              controller: _materialAmtCtrl,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(labelText: 'मटेरियल राशि (₹)')),
          DropdownButtonFormField(
            value: _returnRule,
            items: const [
              DropdownMenuItem(
                  value: kReturnLeftover, child: Text('बचा हुआ माल रिटर्न')),
              DropdownMenuItem(
                  value: kReturnDamage, child: Text('डैमेज माल रिटर्न')),
              DropdownMenuItem(
                  value: kReturnLocal, child: Text('लोकल माल रिटर्न')),
            ],
            onChanged: (v) =>
                setState(() => _returnRule = (v ?? _returnRule).toString()),
          ),
          const SizedBox(height: 12),
          ElevatedButton(onPressed: _save, child: const Text('काम पोस्ट करें')),
        ],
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
  State createState() => _WorkBidsDetailScreenState();
}

class _WorkBidsDetailScreenState extends State<WorkBidsDetailScreen> {
  final _bidAmtCtrl = TextEditingController();
  final _bidNoteCtrl = TextEditingController();

  Future _placeBid() async {
    final amt = double.tryParse(_bidAmtCtrl.text.trim()) ?? 0;
    if (amt <= 0) return;
    final cleanNote = AntiBypassGuard.sanitizeBidNote(_bidNoteCtrl.text.trim());
    final bidRef = widget.workRef.child('bids').push();
    final bid = BidOfferModel(
      id: bidRef.key ?? '',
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
    await bidRef.set(bid.toMap());
    _bidAmtCtrl.clear();
    _bidNoteCtrl.clear();
  }

  Future _confirmBid(WorkPostModel work, BidOfferModel bid) async {
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final comm = CommissionService.calculateCommission(
      workAmount: bid.bidAmount,
      materialAmount: work.materialAmount,
      materialType: work.materialType,
      returnRule: work.returnRule,
    );
    await widget.workRef.update({
      'status': 'FINALIZED',
      'finalBidderPhone': bid.bidderPhone,
      'finalBidderName': bid.bidderName,
      'finalAmount': bid.bidAmount,
      'finalCommission': comm,
      'finalizedAt': nowMs,
    });
    await LocalWorkHistoryStore.saveFinalizedWork(
      {...work.toMap(), 'status': 'FINALIZED', 'finalAmount': bid.bidAmount},
      roleTag: 'मालिक',
    );
  }

  @override
  Widget build(BuildContext context) {
    final bidsRef = widget.workRef.child('bids');
    final myPhone = _normalizePhoneKey(widget.currentUser.phone);
    final isOwner = _normalizePhoneKey(widget.work.customerPhone) == myPhone;

    return Scaffold(
      appBar: AppBar(title: Text(widget.work.title)),
      body: Column(
        children: [
          if (widget.work.photoList.isNotEmpty)
            SizedBox(
              height: 84,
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
                    padding: const EdgeInsets.all(6),
                    child: _buildBase64Thumb(
                      base64Str: widget.work.photoList[idx].toString(),
                      width: 72,
                      height: 72,
                      fallback: const Icon(Icons.image),
                    ),
                  ),
                ),
              ),
            ),
          if (!isOwner && widget.work.status != 'FINALIZED')
            Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                children: [
                  TextField(
                      controller: _bidAmtCtrl,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(labelText: 'बिड (₹)')),
                  TextField(
                      controller: _bidNoteCtrl,
                      decoration: const InputDecoration(
                          labelText: 'नोट (नंबर लिखने पर ऑटो-हाइड)')),
                  ElevatedButton(
                      onPressed: _placeBid, child: const Text('बिड लगाएं')),
                ],
              ),
            ),
          Expanded(
            child: StreamBuilder<DatabaseEvent>(
              stream: bidsRef.onValue,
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
                    return ListTile(
                      leading: CircleAvatar(child: Text('#${i + 1}')),
                      title: Text(
                          '₹${b.bidAmount.toStringAsFixed(0)} — ${b.bidderName}'),
                      subtitle: Text(
                        'काम: ${b.completedWorks} • कमीशन: ${b.commissionCleared ? "क्लियर" : "बाकी"} • स्कोर: ${b.priorityScore.toStringAsFixed(0)}',
                      ),
                      trailing: isOwner && widget.work.status != 'FINALIZED'
                          ? ElevatedButton(
                              onPressed: () => _confirmBid(widget.work, b),
                              child: const Text('कन्फ़र्म'),
                            )
                          : null,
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

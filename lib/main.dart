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

// कमीशन दरें (₹100 सब्सक्रिप्शन / ट्रायल लॉक हटा दिया गया है)
const double kWorkCommissionRate = 0.05; // प्रत्येक वर्क (काम) पर 5%
const double kMaterialMinCommissionRate = 0.03; // मटेरियल न्यूनतम 3%
const double kMaterialMidCommissionRate = 0.04; // मटेरियल मध्य 4%
const double kMaterialMaxCommissionRate = 0.05; // मटेरियल अधिकतम 5%

const int kAutoDeleteAfterFinalizedMs = 24 * 60 * 60 * 1000;

const String kPrefPhoneKey = 'bid_hub_phone';
const String kPrefLocalHistoryList = 'local_finalized_works_history_v1';

// 3 रिटर्न प्रकार
const String kReturnLeftover = 'LEFTOVER_RETURN'; // बचा हुआ माल रिटर्न
const String kReturnDamage = 'DAMAGE_RETURN'; // डैमेज माल रिटर्न
const String kReturnLocal = 'LOCAL_RETURN'; // लोकल माल रिटर्न

class CommissionService {
  /// मटेरियल के हिसाब से कमीशन दर (3% से 5%)
  static double getMaterialRate(String materialType) {
    final String s = materialType.trim().toLowerCase();
    if (s.contains('cement') ||
        s.contains('सीमेंट') ||
        s.contains('sariya') ||
        s.contains('सरिया') ||
        s.contains('steel')) {
      return kMaterialMinCommissionRate; // 3%
    }
    if (s.contains('pipe') ||
        s.contains('पाइप') ||
        s.contains('fitting') ||
        s.contains('फ़िटिंग')) {
      return kMaterialMidCommissionRate; // 4%
    }
    return kMaterialMaxCommissionRate; // 5% (टाइल, सैनिटरी, अन्य)
  }

  static String materialRateLabel(String materialType) {
    return '${(getMaterialRate(materialType) * 100).toStringAsFixed(0)}%';
  }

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

  /// वर्क पर 5% + मटेरियल पर 3-5% कमीशन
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
      effectiveMaterial = materialAmount; // गाड़ी/दुकान की गलती पर कमीशन नहीं कटेगा
    } else if (returnRule == kReturnLeftover) {
      effectiveMaterial =
          (materialAmount - returnedMaterialAmount).clamp(0, double.infinity);
    }

    final double matComm = effectiveMaterial * matRate;
    return workComm + matComm;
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

class LocalWorkHistoryStore {
  static Future<void> saveFinalizedWork(
    Map<String, dynamic> workMap, {
    required String roleTag,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    final List<String> rawList =
        prefs.getStringList(kPrefLocalHistoryList) ?? [];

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
        prefs.getStringList(kPrefLocalHistoryList) ?? [];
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
  for (final xfile in pickedList) {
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
  final String materialType;
  final double materialAmount;
  final String returnRule;
  final List<String> photoList;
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
      materialType: (map['materialType'] ?? 'टाइल / सैनिटरी').toString(),
      materialAmount: (map['materialAmount'] is num)
          ? (map['materialAmount'] as num).toDouble()
          : double.tryParse(map['materialAmount']?.toString() ?? '0') ?? 0,
      returnRule: (map['returnRule'] ?? kReturnLeftover).toString(),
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
                    final comm = CommissionService.calculateCommission(
                      workAmount: post.finalAmount,
                      materialAmount: post.materialAmount,
                      materialType: post.materialType,
                      returnRule: post.returnRule,
                    );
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
                                        'फाइनल राशि: ₹${post.finalAmount.toStringAsFixed(0)} • कमीशन: ₹${comm.toStringAsFixed(0)}',
                                        style: const TextStyle(
                                          fontSize: 13,
                                          fontWeight: FontWeight.w700,
                                          color: Color(0xFF059669),
                                        ),
                                      ),
                                      Text(
                                        'मटेरियल: ${post.materialType} (${CommissionService.materialRateLabel(post.materialType)}) • ${CommissionService.returnRuleLabel(post.returnRule)}',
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
}

class InitialTwoTabsScreen extends StatelessWidget {
  const InitialTwoTabsScreen({super.key});

  void _openCreateIdForm(BuildContext context, String tabType) {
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
    return Scaffold(
      appBar: AppBar(title: const Text(kAppBrandName)),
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
                'कोई सब्सक्रिप्शन नहीं — वर्क पर 5% और मटेरियल पर 3–5% कमीशन।',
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
      final String finalName = name.isNotEmpty
          ? name
          : '${_tabTitle(widget.selectedTab)} ($phoneKey)';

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
      appBar: AppBar(title: Text('${_tabTitle(widget.selectedTab)} — ID बनाएं')),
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
  State<WorkBidsDashboardScreen> createState() =>
      _WorkBidsDashboardScreenState();
}

class _WorkBidsDashboardScreenState extends State<WorkBidsDashboardScreen> {
  final DatabaseReference _worksRef =
      FirebaseDatabase.instance.ref().child('work_bids_posts');
  final DatabaseReference _usersRef =
      FirebaseDatabase.instance.ref().child('bid_hub_users');
  final TextEditingController _searchCtrl = TextEditingController();

  String _search = '';

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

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

  void _openPostWorkSheet(HubUserModel me) {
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
    return StreamBuilder<DatabaseEvent>(
      stream: _usersRef.child(widget.currentUser.phone).onValue,
      builder: (context, meSnap) {
        HubUserModel me = widget.currentUser;
        final rawMe = meSnap.data?.snapshot.value;
        if (rawMe is Map) {
          me = HubUserModel.fromMap(widget.currentUser.phone, rawMe);
        }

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
                  '${me.name} • वर्क 5% | मटेरियल 3–5%',
                  style: const TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: Color(0xFF059669),
                  ),
                ),
              ],
            ),
            actions: [
              IconButton(
                tooltip: 'पुराने काम (लोकल हिस्ट्री)',
                onPressed: _openLocalHistory,
                icon: const Icon(Icons.history_rounded,
                    color: Color(0xFF1E3A8A)),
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
                        final matRateStr =
                            CommissionService.materialRateLabel(post.materialType);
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
                                                        ? 'डील फाइनल'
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
                                              '${post.customerName} • ${post.materialType} ($matRateStr)',
                                              style: const TextStyle(
                                                  fontSize: 12,
                                                  color: Color(0xFF475569)),
                                            ),
                                            Text(
                                              'रिटर्न: ${CommissionService.returnRuleLabel(post.returnRule)} • ${post.customerAddress}',
                                              style: const TextStyle(
                                                  fontSize: 11.5,
                                                  color: Color(0xFF64748B)),
                                            ),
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
                                        'कन्फ़र्म डील: ₹${post.finalAmount.toStringAsFixed(0)} (${post.finalBidderName}) • कमीशन: ₹${CommissionService.calculateCommission(workAmount: post.finalAmount, materialAmount: post.materialAmount, materialType: post.materialType, returnRule: post.returnRule).toStringAsFixed(0)}',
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
                                          'वर्क 5% + मटेरियल $matRateStr',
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
  final TextEditingController _materialAmtCtrl = TextEditingController(text: '0');
  late final TextEditingController _addrCtrl;

  String _materialType = 'टाइल / सैनिटरी';
  String _returnRule = kReturnLeftover;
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
    _materialAmtCtrl.dispose();
    _addrCtrl.dispose();
    super.dispose();
  }

  Future<void> _addPhotos() async {
    final List<String> picked = await _pickMultipleImagesAsBase64();
    if (picked.isNotEmpty && mounted) {
      setState(() => _photos.addAll(picked));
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
      final matAmt = double.tryParse(_materialAmtCtrl.text.trim()) ?? 0;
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
        materialType: _materialType,
        materialAmount: matAmt,
        returnRule: _returnRule,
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
                  '${_photos.length} फ़ोटो चुनी',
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
                            Text('फ़ोटो जोड़ें',
                                style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w700,
                                    color: Color(0xFF1E3A8A))),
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
            DropdownButtonFormField<String>(
              value: _materialType,
              decoration: const InputDecoration(
                labelText: 'मटेरियल प्रकार (कमीशन दर के अनुसार)',
                border: OutlineInputBorder(),
              ),
              items: const [
                DropdownMenuItem(
                    value: 'सीमेंट / सरिया',
                    child: Text('सीमेंट / सरिया (3% कमीशन)')),
                DropdownMenuItem(
                    value: 'पाइप / फ़िटिंग',
                    child: Text('पाइप / फ़िटिंग (4% कमीशन)')),
                DropdownMenuItem(
                    value: 'टाइल / सैनिटरी',
                    child: Text('टाइल / सैनिटरी (5% कमीशन)')),
              ],
              onChanged: (v) {
                if (v != null) setState(() => _materialType = v);
              },
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _materialAmtCtrl,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(
                labelText: 'मटेरियल राशि (₹, वैकल्पिक)',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 10),
            DropdownButtonFormField<String>(
              value: _returnRule,
              decoration: const InputDecoration(
                labelText: 'रिटर्न नियम',
                border: OutlineInputBorder(),
              ),
              items: const [
                DropdownMenuItem(
                    value: kReturnLeftover, child: Text('बचा हुआ माल रिटर्न')),
                DropdownMenuItem(
                    value: kReturnDamage, child: Text('डैमेज माल रिटर्न')),
                DropdownMenuItem(
                    value: kReturnLocal, child: Text('लोकल माल रिटर्न')),
              ],
              onChanged: (v) {
                if (v != null) setState(() => _returnRule = v);
              },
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
    final commission = CommissionService.calculateCommission(
      workAmount: chosenBid.bidAmount,
      materialAmount: currentWork.materialAmount,
      materialType: currentWork.materialType,
      returnRule: currentWork.returnRule,
    );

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
            Text('अनुमानित कमीशन: ₹${commission.toStringAsFixed(0)}'),
            Text('काम करने वाला: ${chosenBid.bidderName}'),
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
        final bool isOwner = _normalizePhoneKey(work.customerPhone) == myPhone;
        final bool isFinalized = work.status == 'FINALIZED';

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
                      '${work.customerName} • ${work.materialType} (${CommissionService.materialRateLabel(work.materialType)})',
                      style: const TextStyle(
                          fontSize: 12, color: Color(0xFF475569)),
                    ),
                    Text(
                      'रिटर्न नियम: ${CommissionService.returnRuleLabel(work.returnRule)} • पता: ${work.customerAddress}',
                      style: const TextStyle(
                          fontSize: 12, color: Color(0xFF64748B)),
                    ),
                    if (work.photoList.isNotEmpty) ...[
                      const SizedBox(height: 10),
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
                    if (isFinalized &&
                        work.finalBidderPhone.isNotEmpty &&
                        _normalizePhoneKey(work.finalBidderPhone) != myPhone) ...[
                      const SizedBox(height: 8),
                      ElevatedButton.icon(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: const Color(0xFF059669),
                          foregroundColor: Colors.white,
                        ),
                        onPressed: () =>
                            _openWhatsAppContact(context, work.finalBidderPhone),
                        icon: const Icon(Icons.chat_rounded, size: 18),
                        label: const Text('काम करने वाले को WhatsApp करें'),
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
                        'अपनी बिड लगाएं (वर्क पर 5% कमीशन)',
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
                      padding: const EdgeInsets.fromLTRB(12, 8, 12, 24),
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

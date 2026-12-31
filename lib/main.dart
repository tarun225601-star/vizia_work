import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:image_picker/image_picker.dart';
import 'package:razorpay_flutter/razorpay_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

const String kAppBrandName = 'Endo Work';
const String kTabDoWork = 'DO_WORK';
const String kTabGetWorkDone = 'GET_WORK_DONE';

const double kWorkCommissionRate = 0.05;
const double kMinWorkBudget = 500.0;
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
    final digitsOnly = text.replaceAll(RegExp('[^0-9]'), '');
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
      apiKey: 'AIzaSyCwo-Z2lE28hFEYydDY3rlA4sNSJ51Vf7E',
      appId: '1:993911955955:android:3c4b88c9adde7653a0b286',
      messagingSenderId: '993911955955',
      projectId: 'viziawork',
      databaseURL: 'https://viziawork-default-rtdb.firebaseio.com/',
      storageBucket: 'viziawork.firebasestorage.app',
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
  final digits = rawPhone.replaceAll(RegExp('[^0-9]'), '');
  if (digits.length > 10 && digits.startsWith('91')) {
    return digits.substring(digits.length - 10);
  }
  return digits;
}

String _maskedWorkerId(String phone) {
  final digits = _normalizePhoneKey(phone);
  if (digits.length < 4) return 'ID';
  return 'W-${digits.substring(digits.length - 4)}';
}

String _tabTitle(String tabType) =>
    tabType == kTabDoWork ? 'काम करना है (मिस्त्री/टीम)' : 'काम कराना है (मालिक)';

Map _toStringKeyMap(Map raw) {
  final out = {};
  raw.forEach((k, v) {
    out[k.toString()] = v;
  });
  return out;
}

String _maskAddressForPrivacy(String rawAddress, {required bool unlocked}) {
  final clean = rawAddress.trim();
  if (clean.isEmpty) return '';
  if (unlocked) return clean;

  final masked = clean
      .replaceAll(
        RegExp(
          r'\b(kothi|house|plot|flat|h\.?\s*no\.?|no\.?|मकान|कोठी|प्लॉट|फ्लैट)\s*[-:#]?\s*[a-zA-Z0-9/-]+',
          caseSensitive: false,
        ),
        '•••',
      )
      .replaceAll(RegExp(r'\b\d+[A-Za-z/-]*\b'), '•••');

  final sectorMatch = RegExp(
    r'(sector|sec\.?|सेक्टर|phase|block|मंडी|chowk)\s*[-:#]?\s*[a-zA-Z0-9]+',
    caseSensitive: false,
  ).firstMatch(clean);

  if (sectorMatch != null) {
    return '${sectorMatch.group(0)} • पूरा पता लॉक';
  }
  return masked.trim().isEmpty ? 'इलाका • पूरा पता लॉक' : '$masked • पूरा पता लॉक';
}

class LocalWorkHistoryStore {
  static Future saveFinalizedWork(
    Map workMap, {
    required String roleTag,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    final rawList = prefs.getStringList(kPrefLocalHistoryList) ?? [];
    final workId = (workMap['id'] ?? '').toString();

    final entry = {};
    entry.addAll(_toStringKeyMap(workMap));
    entry['historyRole'] = roleTag;
    entry['savedLocallyAt'] = DateTime.now().millisecondsSinceEpoch;

    final updated = [];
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
    final typed = [];
    for (final x in updated) {
      typed.add(x.toString());
    }
    await prefs.setStringList(kPrefLocalHistoryList, List.castFrom(typed));
  }

  static Future getAllWorks() async {
    final prefs = await SharedPreferences.getInstance();
    final rawList = prefs.getStringList(kPrefLocalHistoryList) ?? [];
    final result = [];
    for (final itemStr in rawList) {
      try {
        final decoded = jsonDecode(itemStr);
        if (decoded is Map) {
          result.add(_toStringKeyMap(decoded));
        }
      } catch (_) {}
    }
    return result;
  }
}

Uint8List? _decodeBase64Image(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return null;
  try {
    final cleanBase64 =
        trimmed.contains(',') ? trimmed.split(',').last.trim() : trimmed;
    return base64Decode(cleanBase64);
  } catch (_) {
    return null;
  }
}

Future _pickSingleImageAsBase64() async {
  final picker = ImagePicker();
  final xfile = await picker.pickImage(
    source: ImageSource.gallery,
    maxWidth: 720,
    imageQuality: 60,
  );
  if (xfile == null) return '';
  try {
    final bytes = await xfile.readAsBytes();
    if (bytes.isEmpty) return '';
    return base64Encode(bytes);
  } catch (_) {
    return '';
  }
}

Future _pickMultipleImagesAsBase64() async {
  final picker = ImagePicker();
  final pickedList = await picker.pickMultiImage(
    maxWidth: 960,
    imageQuality: 60,
  );
  if (pickedList.isEmpty) return [];

  final encoded = [];
  for (final xfile in pickedList) {
    try {
      final bytes = await xfile.readAsBytes();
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
  final bytes = _decodeBase64Image(base64Str);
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
  final safeIndex = initialIndex.clamp(0, photos.length - 1);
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
          style: const TextStyle(fontSize: 16),
        ),
      ),
      body: PageView.builder(
        controller: _pageCtrl,
        itemCount: widget.photos.length,
        onPageChanged: (i) => setState(() => _currentIdx = i),
        itemBuilder: (context, index) {
          final bytes = _decodeBase64Image(widget.photos[index].toString());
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
  final String photoBase64;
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
    this.photoBase64 = '',
    required this.canBid,
    this.completedWorks = 0,
    this.commissionCleared = true,
    this.bypassStrikes = 0,
    this.walletBalance = 0,
    this.lockedTokenBalance = 0,
    required this.createdAt,
  });

  Map toMap() => {
        'phone': phone,
        'password': password,
        'address': address,
        'entryCategory': entryCategory,
        'roleTitle': roleTitle,
        'name': name,
        'photoBase64': photoBase64,
        'canBid': canBid,
        'completedWorks': completedWorks,
        'commissionCleared': commissionCleared,
        'bypassStrikes': bypassStrikes,
        'walletBalance': walletBalance,
        'lockedTokenBalance': lockedTokenBalance,
        'createdAt': createdAt,
      };

  factory HubUserModel.fromMap(String key, Map map) {
    final entryCat = (map['entryCategory'] ?? kTabGetWorkDone).toString();
    final bidder = map['canBid'] == true || entryCat == kTabDoWork;
    return HubUserModel(
      phone: _normalizePhoneKey(key),
      password: (map['password'] ?? '').toString(),
      address: (map['address'] ?? '').toString(),
      entryCategory: entryCat,
      roleTitle:
          (map['roleTitle'] ?? (bidder ? 'मिस्त्री / लेबर' : 'मालिक')).toString(),
      name: (map['name'] ?? '').toString(),
      photoBase64: (map['photoBase64'] ?? '').toString(),
      canBid: bidder,
      completedWorks: (map['completedWorks'] as num?)?.toInt() ?? 0,
      commissionCleared: map['commissionCleared'] != false,
      bypassStrikes: (map['bypassStrikes'] as num?)?.toInt() ?? 0,
      walletBalance: (map['walletBalance'] as num?)?.toDouble() ?? 0,
      lockedTokenBalance: (map['lockedTokenBalance'] as num?)?.toDouble() ?? 0,
      createdAt: (map['createdAt'] as num?)?.toInt() ?? 0,
    );
  }
}

class LabourProfileModel {
  final String phoneId;
  final String name;
  final String workType;
  final String phone;
  final String fullAddress;
  final String photoBase64;
  final bool isAvailable;
  final int createdAt;

  LabourProfileModel({
    required this.phoneId,
    required this.name,
    required this.workType,
    required this.phone,
    required this.fullAddress,
    this.photoBase64 = '',
    required this.isAvailable,
    required this.createdAt,
  });

  Map toMap() => {
        'phoneId': phoneId,
        'name': name,
        'workType': workType,
        'phone': phone,
        'fullAddress': fullAddress,
        'photoBase64': photoBase64,
        'isAvailable': isAvailable,
        'createdAt': createdAt,
      };

  factory LabourProfileModel.fromMap(String key, Map map) {
    final normPhone = _normalizePhoneKey((map['phone'] ?? key).toString());
    return LabourProfileModel(
      phoneId: normPhone,
      name: (map['name'] ?? 'मिस्त्री').toString(),
      workType: (map['workType'] ?? 'लेबर').toString(),
      phone: normPhone,
      fullAddress: (map['fullAddress'] ?? '').toString(),
      photoBase64: (map['photoBase64'] ?? '').toString(),
      isAvailable: map['isAvailable'] != false,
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
  final double estimatedBudget;
  final double lockedCommission;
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
    this.estimatedBudget = 0,
    this.lockedCommission = 0,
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
        'estimatedBudget': estimatedBudget,
        'lockedCommission': lockedCommission,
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
    final parsedPhotos = [];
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
      estimatedBudget: (map['estimatedBudget'] as num?)?.toDouble() ?? 0,
      lockedCommission: (map['lockedCommission'] as num?)?.toDouble() ?? 0,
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

Future _openDirectCall(BuildContext context, String phone) async {
  final digits = _normalizePhoneKey(phone);
  if (digits.isEmpty) return;
  final dialTarget = digits.length == 10 ? '+91$digits' : digits;
  final uri = Uri(scheme: 'tel', path: dialTarget);
  if (!await launchUrl(uri, mode: LaunchMode.externalApplication) &&
      context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('कॉल डायलर नहीं खुल सका।')),
    );
  }
}

class EntryGateScreen extends StatefulWidget {
  const EntryGateScreen({super.key});
  @override
  State createState() => _EntryGateScreenState();
}

class _EntryGateScreenState extends State<EntryGateScreen> {
  final _phoneCtrl = TextEditingController(text: '+91');
  final _otpCtrl = TextEditingController();

  bool _checkingAuth = true;
  bool _needsOtp = false;
  bool _codeSent = false;
  bool _submittingOtp = false;
  bool _lockConflict = false;
  String? _verificationId;
  String _verifiedPhone = '';

  @override
  void initState() {
    super.initState();
    _initGate();
  }

  @override
  void dispose() {
    _phoneCtrl.dispose();
    _otpCtrl.dispose();
    super.dispose();
  }

  String _formatIndianPhone(String raw) {
    final trimmed = raw.trim();
    if (trimmed.startsWith('+')) return trimmed;
    final digits = _normalizePhoneKey(trimmed);
    return '+91$digits';
  }

  Future<bool> _claimSingleIdForPhone(User user) async {
    final phoneKey = _normalizePhoneKey(user.phoneNumber ?? '');
    if (phoneKey.length < 10) return false;

    final ref = FirebaseDatabase.instance.ref('phone_id_locks/$phoneKey');
    final result = await ref.runTransaction((currentData) {
      if (currentData == null) {
        return Transaction.success({
          'uid': user.uid,
          'phone': phoneKey,
          'createdAt': ServerValue.timestamp,
        });
      }
      if (currentData is Map) {
        final existingUid = (currentData['uid'] ?? '').toString();
        if (existingUid == user.uid) {
          return Transaction.success(currentData);
        }
      }
      return Transaction.abort();
    });
    return result.committed;
  }

  Future<void> _initGate() async {
    await Future.delayed(const Duration(milliseconds: 150));
    final authUser = FirebaseAuth.instance.currentUser;
    if (authUser == null) {
      if (!mounted) return;
      setState(() {
        _checkingAuth = false;
        _needsOtp = true;
      });
      return;
    }
    await _proceedAfterAuth(authUser);
  }

  Future<void> _proceedAfterAuth(User authUser) async {
    final claimed = await _claimSingleIdForPhone(authUser);
    if (!mounted) return;
    if (!claimed) {
      setState(() {
        _checkingAuth = false;
        _needsOtp = false;
        _lockConflict = true;
        _verifiedPhone = _normalizePhoneKey(authUser.phoneNumber ?? '');
      });
      return;
    }

    final phone = _normalizePhoneKey(authUser.phoneNumber ?? '');
    final prefs = await SharedPreferences.getInstance();
    if (phone.isNotEmpty) {
      await prefs.setString(kPrefPhoneKey, phone);
    }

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

  Future<void> _sendOtp() async {
    final phone = _formatIndianPhone(_phoneCtrl.text);
    if (_normalizePhoneKey(phone).length < 10) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('सही 10-अंक का मोबाइल नंबर डालें।')),
      );
      return;
    }

    setState(() => _submittingOtp = true);
    await FirebaseAuth.instance.verifyPhoneNumber(
      phoneNumber: phone,
      timeout: const Duration(seconds: 60),
      verificationCompleted: (PhoneAuthCredential credential) async {
        try {
          final cred =
              await FirebaseAuth.instance.signInWithCredential(credential);
          if (cred.user != null) {
            await _proceedAfterAuth(cred.user!);
          }
        } catch (_) {}
      },
      verificationFailed: (FirebaseAuthException e) {
        if (!mounted) return;
        setState(() => _submittingOtp = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('OTP एरर: ${e.message ?? e.code}')),
        );
      },
      codeSent: (String verId, int? resendToken) {
        if (!mounted) return;
        setState(() {
          _verificationId = verId;
          _codeSent = true;
          _submittingOtp = false;
        });
      },
      codeAutoRetrievalTimeout: (String verId) {
        _verificationId = verId;
      },
    );
  }

  Future<void> _verifyOtp() async {
    final verId = _verificationId;
    final code = _otpCtrl.text.trim();
    if (verId == null || code.length < 6) return;

    setState(() => _submittingOtp = true);
    try {
      final credential = PhoneAuthProvider.credential(
        verificationId: verId,
        smsCode: code,
      );
      final userCred =
          await FirebaseAuth.instance.signInWithCredential(credential);
      if (userCred.user != null) {
        await _proceedAfterAuth(userCred.user!);
      }
    } on FirebaseAuthException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('गलत OTP: ${e.message ?? e.code}')),
      );
    } finally {
      if (mounted) setState(() => _submittingOtp = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_checkingAuth) {
      return const Scaffold(
        backgroundColor: Color(0xFF0F172A),
        body: Center(child: CircularProgressIndicator(color: Colors.white)),
      );
    }

    if (_lockConflict) {
      return Scaffold(
        appBar: AppBar(title: const Text('1 नंबर = 1 ID लॉक')),
        body: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Text(
                'नंबर $_verifiedPhone पहले से किसी और ID से लॉक है। एक नंबर पर सिर्फ़ एक ID बन सकती है।',
                textAlign: TextAlign.center,
                style:
                    const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 18),
              ElevatedButton(
                onPressed: () async {
                  await FirebaseAuth.instance.signOut();
                  if (!mounted) return;
                  setState(() {
                    _lockConflict = false;
                    _needsOtp = true;
                    _codeSent = false;
                    _otpCtrl.clear();
                  });
                },
                child: const Text('दूसरे नंबर से OTP लॉगिन करें'),
              ),
            ],
          ),
        ),
      );
    }

    if (_needsOtp) {
      return Scaffold(
        appBar: AppBar(title: const Text('$kAppBrandName — OTP लॉगिन')),
        body: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                '1 मोबाइल नंबर = 1 ID',
                style: TextStyle(fontSize: 22, fontWeight: FontWeight.w900),
              ),
              const SizedBox(height: 6),
              const Text(
                'ऐप खुलने से पहले अपने नंबर पर OTP वेरिफ़ाई करें।',
                style: TextStyle(color: Color(0xFF475569)),
              ),
              const SizedBox(height: 18),
              TextField(
                controller: _phoneCtrl,
                keyboardType: TextInputType.phone,
                enabled: !_codeSent,
                decoration:
                    const InputDecoration(labelText: 'मोबाइल नंबर (+91...)'),
              ),
              if (_codeSent) ...[
                const SizedBox(height: 12),
                TextField(
                  controller: _otpCtrl,
                  keyboardType: TextInputType.number,
                  maxLength: 6,
                  decoration: const InputDecoration(labelText: '6-डिजिट OTP'),
                ),
              ],
              const SizedBox(height: 18),
              ElevatedButton(
                onPressed: _submittingOtp
                    ? null
                    : (_codeSent ? _verifyOtp : _sendOtp),
                style: ElevatedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 15),
                ),
                child: Text(
                  _submittingOtp
                      ? 'कृपया रुकें...'
                      : (_codeSent ? 'OTP वेरिफ़ाई करें' : 'OTP भेजें'),
                ),
              ),
              if (_codeSent)
                TextButton(
                  onPressed: _submittingOtp
                      ? null
                      : () => setState(() {
                            _codeSent = false;
                            _otpCtrl.clear();
                          }),
                  child: const Text('नंबर बदलें'),
                ),
            ],
          ),
        ),
      );
    }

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
              'तुम क्या काम करते हो?',
              style: TextStyle(fontSize: 26, fontWeight: FontWeight.w900),
            ),
            const SizedBox(height: 6),
            const Text(
              'न्यूनतम ₹500 बजट • 5% टोकन लॉक के बाद ही पोस्ट • कन्फ़र्म पर दोनों नंबर खुलेंगे।',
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
                'मिस्त्री / लेबर (काम करना है)',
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
                'मालिक / ठेकेदार (काम कराना है)',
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
  final _workTypeCtrl = TextEditingController(text: 'मिस्त्री');
  final _addressCtrl = TextEditingController();
  final _nameCtrl = TextEditingController();
  String _photoBase64 = '';
  bool _saving = false;

  Future _pickPhoto() async {
    final p = await _pickSingleImageAsBase64();
    if (p is String && p.isNotEmpty && mounted) {
      setState(() => _photoBase64 = p);
    }
  }

  Future _saveId() async {
    final authPhone =
        _normalizePhoneKey(FirebaseAuth.instance.currentUser?.phoneNumber ?? '');
    final phoneKey =
        authPhone.isNotEmpty ? authPhone : _normalizePhoneKey(_phoneCtrl.text.trim());
    if (phoneKey.length < 10 || _passCtrl.text.length < 4) return;
    setState(() => _saving = true);
    try {
      final canBid = widget.selectedTab == kTabDoWork;
      final nameVal = _nameCtrl.text.trim().isEmpty
          ? '${canBid ? "मिस्त्री" : "मालिक"} (${_maskedWorkerId(phoneKey)})'
          : _nameCtrl.text.trim();
      final workVal = _workTypeCtrl.text.trim().isEmpty
          ? (canBid ? 'मिस्त्री' : 'मालिक')
          : _workTypeCtrl.text.trim();
      final addrVal = _addressCtrl.text.trim();

      final profile = HubUserModel(
        phone: phoneKey,
        password: _passCtrl.text,
        address: addrVal,
        entryCategory: widget.selectedTab,
        roleTitle: workVal,
        name: nameVal,
        photoBase64: _photoBase64,
        canBid: canBid,
        walletBalance: 0,
        lockedTokenBalance: 0,
        createdAt: DateTime.now().millisecondsSinceEpoch,
      );

      await FirebaseDatabase.instance
          .ref()
          .child('bid_hub_users')
          .child(phoneKey)
          .set(profile.toMap());

      if (canBid) {
        final labourProfile = LabourProfileModel(
          phoneId: phoneKey,
          name: nameVal,
          workType: workVal,
          phone: phoneKey,
          fullAddress: addrVal,
          photoBase64: _photoBase64,
          isAvailable: true,
          createdAt: DateTime.now().millisecondsSinceEpoch,
        );
        await FirebaseDatabase.instance
            .ref()
            .child('labour_profiles')
            .child(phoneKey)
            .set(labourProfile.toMap());
      }

      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(kPrefPhoneKey, phoneKey);
      if (!mounted) return;
      final startTab = canBid ? 0 : 1;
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
    final canBid = widget.selectedTab == kTabDoWork;
    return Scaffold(
      appBar: AppBar(title: Text('${_tabTitle(widget.selectedTab)} — ID')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Center(
            child: GestureDetector(
              onTap: _pickPhoto,
              child: CircleAvatar(
                radius: 46,
                backgroundColor: const Color(0xFFE2E8F0),
                child: _photoBase64.isEmpty
                    ? const Icon(Icons.camera_alt_rounded, size: 32)
                    : ClipOval(
                        child: _buildBase64Thumb(
                          base64Str: _photoBase64,
                          width: 92,
                          height: 92,
                          fallback: const Icon(Icons.person, size: 36),
                        ),
                      ),
              ),
            ),
          ),
          const SizedBox(height: 6),
          const Center(child: Text('फ़ोटो लगाने के लिए टैप करें')),
          const SizedBox(height: 12),
          TextField(
            controller: _nameCtrl,
            decoration: const InputDecoration(labelText: 'नाम *'),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _workTypeCtrl,
            decoration: InputDecoration(
              labelText: canBid ? 'तुम क्या काम करते हो? *' : 'काम / भूमिका',
            ),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _phoneCtrl,
            keyboardType: TextInputType.phone,
            decoration: const InputDecoration(labelText: 'मोबाइल नंबर (ID) *'),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _passCtrl,
            obscureText: true,
            decoration: const InputDecoration(labelText: 'पासवर्ड *'),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _addressCtrl,
            maxLines: 2,
            decoration:
                const InputDecoration(labelText: 'पूरा पता (Full Address) *'),
          ),
          const SizedBox(height: 20),
          ElevatedButton(
            onPressed: _saving ? null : _saveId,
            style: ElevatedButton.styleFrom(
              padding: const EdgeInsets.symmetric(vertical: 15),
            ),
            child: const Text(
              'ID व प्रोफ़ाइल बनाएं',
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
  var _items = [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future _load() async {
    final list = await LocalWorkHistoryStore.getAllWorks();
    if (!mounted) return;
    setState(() {
      _items = list;
      _loading = false;
    });
  }

  Future<void> _repostFromHistory(Map item) async {
    final worksRef = FirebaseDatabase.instance.ref().child('work_bids_posts');
    final newRef = worksRef.push();
    final base = WorkPostModel.fromMap((item['id'] ?? '').toString(), item);
    final budget = base.estimatedBudget >= kMinWorkBudget
        ? base.estimatedBudget
        : kMinWorkBudget;

    final repostMap = {
      'id': newRef.key ?? '',
      'customerPhone': base.customerPhone,
      'customerName': base.customerName,
      'customerAddress': base.customerAddress,
      'title': base.title,
      'description': base.description,
      'estimatedBudget': budget,
      'lockedCommission': 0,
      'budgetHint': 'रियल बजट ₹${budget.toStringAsFixed(0)} • 5% टोकन',
      'photoList': base.photoList,
      'photoBase64': base.firstPhoto,
      'status': 'OPEN',
      'finalBidderPhone': '',
      'finalBidderName': '',
      'finalAmount': 0,
      'finalCommission': 0,
      'finalizedAt': 0,
      'createdAt': DateTime.now().millisecondsSinceEpoch,
    };

    await newRef.set(repostMap);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('काम दोबारा डैशबोर्ड पर रीपोस्ट हो गया।')),
    );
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
                    final m = _items[idx] as Map;
                    final p = WorkPostModel.fromMap(
                        (m['id'] ?? 'local_$idx').toString(), m);
                    final comm = p.finalCommission > 0
                        ? p.finalCommission
                        : WorkCommissionService.commission(p.finalAmount);
                    final unlocked = m['contactUnlocked'] == true ||
                        p.status == 'FINALIZED';
                    final ownerPhone = _normalizePhoneKey(
                        (m['ownerPhone'] ?? p.customerPhone).toString());
                    final workerPhone = _normalizePhoneKey(p.finalBidderPhone);
                    final displayAddr = _maskAddressForPrivacy(
                      p.customerAddress,
                      unlocked: unlocked,
                    );
                    final isCancelled =
                        (m['status'] ?? '').toString() == 'CANCELLED';

                    return Card(
                      margin: const EdgeInsets.only(bottom: 12),
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              p.title,
                              style: const TextStyle(
                                  fontSize: 18, fontWeight: FontWeight.w800),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              'फाइनल: ₹${p.finalAmount.toStringAsFixed(0)} • 5% टोकन: ₹${comm.toStringAsFixed(0)}'
                              '${p.finalBidderName.isNotEmpty ? " • ${p.finalBidderName}" : ""}',
                              style: const TextStyle(fontSize: 14),
                            ),
                            if (displayAddr.isNotEmpty) ...[
                              const SizedBox(height: 4),
                              Text(
                                'पता: $displayAddr',
                                style: const TextStyle(fontSize: 14),
                              ),
                            ],
                            if (unlocked) ...[
                              const SizedBox(height: 6),
                              Text(
                                'मालिक: ${p.customerName} ($ownerPhone)',
                                style: const TextStyle(
                                    fontSize: 13, fontWeight: FontWeight.w700),
                              ),
                              if (workerPhone.isNotEmpty)
                                Text(
                                  'वर्कर: ${p.finalBidderName} ($workerPhone)',
                                  style: const TextStyle(
                                      fontSize: 13, fontWeight: FontWeight.w700),
                                ),
                            ],
                            const SizedBox(height: 8),
                            Wrap(
                              spacing: 8,
                              runSpacing: 6,
                              children: [
                                if (isCancelled)
                                  TextButton.icon(
                                    onPressed: () => _repostFromHistory(m),
                                    icon: const Icon(Icons.refresh_rounded),
                                    label: const Text('रीपोस्ट'),
                                  ),
                                if (unlocked && ownerPhone.isNotEmpty)
                                  ElevatedButton.icon(
                                    onPressed: () =>
                                        _openDirectCall(context, ownerPhone),
                                    icon: const Icon(Icons.call_rounded,
                                        size: 18),
                                    label: const Text('मालिक को कॉल'),
                                  ),
                                if (unlocked && workerPhone.isNotEmpty)
                                  ElevatedButton.icon(
                                    onPressed: () =>
                                        _openDirectCall(context, workerPhone),
                                    icon: const Icon(Icons.call_rounded,
                                        size: 18),
                                    label: const Text('वर्कर को कॉल'),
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

class EndoWorkDashboardScreen extends StatefulWidget {
  final HubUserModel currentUser;
  final int initialTabIndex;
  const EndoWorkDashboardScreen({
    super.key,
    required this.currentUser,
    this.initialTabIndex = 0,
  });
  @override
  State createState() => _EndoWorkDashboardScreenState();
}

class _EndoWorkDashboardScreenState extends State<EndoWorkDashboardScreen> {
  final _worksRef = FirebaseDatabase.instance.ref().child('work_bids_posts');
  final _labourRef = FirebaseDatabase.instance.ref().child('labour_profiles');
  final _searchCtrl = TextEditingController();

  late final Razorpay _razorpay;
  double _pendingPaymentAmount = 0;

  late int _selectedTab;
  String _searchQuery = '';
  bool _onlyMyWorks = false;
  bool _razorpayLocked = false;
  String _razorpayKey = '';
  late HubUserModel _activeUser;
  double _walletBalance = 0;
  double _lockedTokenBalance = 0;

  @override
  void initState() {
    super.initState();
    _activeUser = widget.currentUser;
    _selectedTab = widget.initialTabIndex.clamp(0, 1);
    _walletBalance = widget.currentUser.walletBalance;
    _lockedTokenBalance = widget.currentUser.lockedTokenBalance;

    _razorpay = Razorpay();
    _razorpay.on(Razorpay.EVENT_PAYMENT_SUCCESS, _handleRazorpaySuccess);
    _razorpay.on(Razorpay.EVENT_PAYMENT_ERROR, _handleRazorpayError);
    _razorpay.on(Razorpay.EVENT_EXTERNAL_WALLET, _handleExternalWallet);

    _loadRazorpayConfig();
    _syncWalletFromFirebase();
  }

  bool _isWorkOwner(WorkPostModel p) {
    final myPhone = _normalizePhoneKey(_activeUser.phone);
    final ownerPhone = _normalizePhoneKey(p.customerPhone);
    return myPhone.isNotEmpty && ownerPhone.isNotEmpty && myPhone == ownerPhone;
  }

  Future _deleteWorkPost(WorkPostModel p) async {
    if (!_isWorkOwner(p)) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
            content: Text('सिर्फ़ काम डालने वाला ही इसे डिलीट कर सकता है।')),
      );
      return;
    }

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('काम डिलीट करें?'),
        content: Text('"${p.title}" को हमेशा के लिए हटाना है?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('रद्द करें'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFFDC2626),
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('डिलीट करें'),
          ),
        ],
      ),
    );
    if (ok != true) return;

    await _worksRef.child(p.id).remove();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('काम डिलीट हो गया।')),
    );
  }

  void _handleRazorpaySuccess(PaymentSuccessResponse response) async {
    final added = _pendingPaymentAmount;
    _pendingPaymentAmount = 0;
    if (added <= 0) return;
    setState(() => _walletBalance += added);
    await _saveWalletState();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          'पेमेंट सफल (${response.paymentId ?? ''}) • ₹${added.toStringAsFixed(0)} क्रेडिट जुड़ा।',
        ),
      ),
    );
  }

  void _handleRazorpayError(PaymentFailureResponse response) {
    _pendingPaymentAmount = 0;
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          'पेमेंट रद्द/असफल: ${response.message ?? 'दोबारा कोशिश करें'}',
        ),
      ),
    );
  }

  void _handleExternalWallet(ExternalWalletResponse response) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('External Wallet: ${response.walletName ?? ''}'),
      ),
    );
  }

  Future _loadRazorpayConfig() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    setState(() {
      _razorpayKey = prefs.getString(kPrefRazorpayKey) ?? '';
      _razorpayLocked = prefs.getBool(kPrefRazorpayLocked) ?? false;
    });
  }

  Future _syncWalletFromFirebase() async {
    try {
      final snap = await FirebaseDatabase.instance
          .ref()
          .child('bid_hub_users')
          .child(_activeUser.phone)
          .get();
      if (snap.exists && snap.value is Map && mounted) {
        final u = HubUserModel.fromMap(_activeUser.phone, snap.value as Map);
        setState(() {
          _activeUser = u;
          _walletBalance = u.walletBalance;
          _lockedTokenBalance = u.lockedTokenBalance;
        });
      }
    } catch (_) {}
  }

  Future _saveWalletState() async {
    await FirebaseDatabase.instance
        .ref()
        .child('bid_hub_users')
        .child(_activeUser.phone)
        .update({
      'walletBalance': _walletBalance,
      'lockedTokenBalance': _lockedTokenBalance,
    });
  }

  Future _openRazorpayGearDialog() async {
    if (_razorpayLocked) return;
    final ctrl = TextEditingController(text: _razorpayKey);
    final saved = await showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Razorpay Key Setup (One-Time)'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text(
              'एक बार Key सेव होते ही Gear Icon हट जाएगा।',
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

  Future _openBuyCreditSheet({double? suggestedAmount}) async {
    if (_razorpayKey.trim().isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('पहले गियर आइकन से Razorpay Key ID सेट करें।'),
        ),
      );
      await _openRazorpayGearDialog();
      return;
    }

    var selectedAmount = 100.0;
    if (suggestedAmount != null && suggestedAmount > 0) {
      if (suggestedAmount <= 100) {
        selectedAmount = 100.0;
      } else if (suggestedAmount <= 200) {
        selectedAmount = 200.0;
      } else {
        selectedAmount = 500.0;
      }
    }

    await showModalBottomSheet(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModalState) => Padding(
          padding: const EdgeInsets.all(18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                'क्रेडिट खरीदें (Razorpay)',
                style: TextStyle(fontSize: 20, fontWeight: FontWeight.w900),
              ),
              if (suggestedAmount != null && suggestedAmount > 0) ...[
                const SizedBox(height: 4),
                Text(
                  'काम पोस्ट करने के लिए कम से कम ₹${suggestedAmount.ceil()} और चाहिए।',
                  style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      color: Color(0xFFDC2626)),
                ),
              ],
              const SizedBox(height: 14),
              Wrap(
                spacing: 10,
                children: [
                  for (final amt in [100.0, 200.0, 500.0])
                    ChoiceChip(
                      label: Text('₹${amt.toStringAsFixed(0)}'),
                      selected: selectedAmount == amt,
                      onSelected: (_) =>
                          setModalState(() => selectedAmount = amt),
                    ),
                ],
              ),
              const SizedBox(height: 18),
              ElevatedButton.icon(
                onPressed: () {
                  Navigator.pop(ctx);
                  _launchRazorpaySdk(selectedAmount);
                },
                icon: const Icon(Icons.lock_rounded),
                label: Text(
                  'Razorpay से ₹${selectedAmount.toStringAsFixed(0)} पे करें',
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _launchRazorpaySdk(double amountRupees) {
    final keyId = _razorpayKey.trim();
    if (keyId.isEmpty) return;
    _pendingPaymentAmount = amountRupees;
    final options = {
      'key': keyId,
      'amount': (amountRupees * 100).round(),
      'currency': 'INR',
      'name': kAppBrandName,
      'description': 'Wallet Credit Top-up',
      'prefill': {
        'contact': _activeUser.phone,
      },
      'theme': {'color': '#0F172A'},
    };
    try {
      _razorpay.open(Map.castFrom(options));
    } catch (e) {
      _pendingPaymentAmount = 0;
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Razorpay नहीं खुल सका: $e')),
        );
      }
    }
  }

  Future _openMyProfileSheet() async {
    final myPhone = _normalizePhoneKey(_activeUser.phone);
    final snap = await _labourRef.child(myPhone).get();
    LabourProfileModel? existing;
    if (snap.exists && snap.value is Map) {
      existing = LabourProfileModel.fromMap(myPhone, snap.value as Map);
    }

    final nameCtrl = TextEditingController(
      text: existing != null ? existing.name : _activeUser.name,
    );
    final workTypeCtrl = TextEditingController(
      text: existing != null ? existing.workType : _activeUser.roleTitle,
    );
    final addressCtrl = TextEditingController(
      text: existing != null ? existing.fullAddress : _activeUser.address,
    );
    var photoBase64 =
        existing != null ? existing.photoBase64 : _activeUser.photoBase64;
    var availableOn = existing != null ? existing.isAvailable : true;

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
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'मेरी प्रोफ़ाइल (${_maskedWorkerId(myPhone)})',
                  style: const TextStyle(
                      fontSize: 19, fontWeight: FontWeight.w900),
                ),
                const SizedBox(height: 10),
                Center(
                  child: GestureDetector(
                    onTap: () async {
                      final picked = await _pickSingleImageAsBase64();
                      if (picked is String && picked.isNotEmpty) {
                        setModalState(() => photoBase64 = picked);
                      }
                    },
                    child: CircleAvatar(
                      radius: 42,
                      backgroundColor: const Color(0xFFE2E8F0),
                      child: photoBase64.isEmpty
                          ? const Icon(Icons.camera_alt_rounded, size: 28)
                          : ClipOval(
                              child: _buildBase64Thumb(
                                base64Str: photoBase64,
                                width: 84,
                                height: 84,
                                fallback: const Icon(Icons.person),
                              ),
                            ),
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                SwitchListTile(
                  title:
                      Text(availableOn ? 'काम के लिए ON (खाली)' : 'OFF (काम पर)'),
                  value: availableOn,
                  onChanged: (v) => setModalState(() => availableOn = v),
                ),
                TextField(
                  controller: nameCtrl,
                  decoration: const InputDecoration(labelText: 'नाम *'),
                ),
                TextField(
                  controller: workTypeCtrl,
                  decoration:
                      const InputDecoration(labelText: 'तुम क्या काम करते हो? *'),
                ),
                TextField(
                  controller: addressCtrl,
                  maxLines: 2,
                  decoration: const InputDecoration(
                      labelText: 'पूरा पता (Full Address) *'),
                ),
                const SizedBox(height: 14),
                ElevatedButton(
                  onPressed: () async {
                    if (nameCtrl.text.trim().isEmpty) return;
                    final model = LabourProfileModel(
                      phoneId: myPhone,
                      name: nameCtrl.text.trim(),
                      workType: workTypeCtrl.text.trim().isEmpty
                          ? 'लेबर'
                          : workTypeCtrl.text.trim(),
                      phone: myPhone,
                      fullAddress: addressCtrl.text.trim(),
                      photoBase64: photoBase64,
                      isAvailable: availableOn,
                      createdAt: existing?.createdAt ??
                          DateTime.now().millisecondsSinceEpoch,
                    );
                    await _labourRef.child(myPhone).set(model.toMap());
                    await FirebaseDatabase.instance
                        .ref()
                        .child('bid_hub_users')
                        .child(myPhone)
                        .update({
                      'name': model.name,
                      'roleTitle': model.workType,
                      'address': model.fullAddress,
                      'photoBase64': model.photoBase64,
                    });
                    if (mounted) {
                      setState(() {
                        _activeUser = HubUserModel(
                          phone: _activeUser.phone,
                          password: _activeUser.password,
                          address: model.fullAddress,
                          entryCategory: _activeUser.entryCategory,
                          roleTitle: model.workType,
                          name: model.name,
                          photoBase64: model.photoBase64,
                          canBid: _activeUser.canBid,
                          completedWorks: _activeUser.completedWorks,
                          commissionCleared: _activeUser.commissionCleared,
                          bypassStrikes: _activeUser.bypassStrikes,
                          walletBalance: _walletBalance,
                          lockedTokenBalance: _lockedTokenBalance,
                          createdAt: _activeUser.createdAt,
                        );
                      });
                    }
                    if (ctx.mounted) Navigator.pop(ctx);
                  },
                  child: const Text('प्रोफ़ाइल सेव करें'),
                ),
                const SizedBox(height: 8),
                OutlinedButton(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: const Color(0xFFDC2626),
                  ),
                  onPressed: () async {
                    await _labourRef.child(myPhone).remove();
                    if (ctx.mounted) Navigator.pop(ctx);
                    if (mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(content: Text('प्रोफ़ाइल हट गई।')),
                      );
                    }
                  },
                  child: const Text('प्रोफ़ाइल हटाएं'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildCornerProfileAvatar() {
    final photo = _activeUser.photoBase64;
    final initial = _activeUser.name.trim().isNotEmpty
        ? _activeUser.name.trim().substring(0, 1).toUpperCase()
        : 'U';
    return GestureDetector(
      onTap: _openMyProfileSheet,
      child: Padding(
        padding: const EdgeInsets.only(right: 6),
        child: Tooltip(
          message: '${_activeUser.name} (${_maskedWorkerId(_activeUser.phone)})',
          child: CircleAvatar(
            radius: 19,
            backgroundColor: const Color(0xFF0F172A),
            child: photo.isEmpty
                ? Text(
                    initial,
                    style: const TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.w800,
                    ),
                  )
                : ClipOval(
                    child: _buildBase64Thumb(
                      base64Str: photo,
                      width: 38,
                      height: 38,
                      fallback: Text(
                        initial,
                        style: const TextStyle(color: Colors.white),
                      ),
                    ),
                  ),
          ),
        ),
      ),
    );
  }

  Future _bookLabourOneClick(LabourProfileModel labour) async {
    if (_walletBalance < kInstantLabourCredit) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('वॉलेट में ₹20 क्रेडिट कम है। Razorpay से खरीदें।'),
        ),
      );
      return;
    }
    setState(() => _walletBalance -= kInstantLabourCredit);
    await _saveWalletState();
    await _labourRef.child(labour.phoneId).update({'isAvailable': false});
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('${labour.name} बुक हो गया! ₹20 क्रेडिट कटा।')),
    );
    if (labour.phone.isNotEmpty) {
      await _openDirectCall(context, labour.phone);
    }
  }

  @override
  void dispose() {
    _razorpay.clear();
    _searchCtrl.dispose();
    super.dispose();
  }

  Future _logoutAndSwitchId() async {
    await FirebaseAuth.instance.signOut();
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(kPrefPhoneKey);
    if (!mounted) return;
    Navigator.pushAndRemoveUntil(
      context,
      MaterialPageRoute(builder: (_) => const EntryGateScreen()),
      (_) => false,
    );
  }

  @override
  Widget build(BuildContext context) {
    final isOwner = !_activeUser.canBid;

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
              icon: const Icon(Icons.settings_rounded, size: 24),
              onPressed: _openRazorpayGearDialog,
            ),
          IconButton(
            tooltip: 'क्रेडिट खरीदें (₹100 / ₹200 / ₹500)',
            icon: const Icon(Icons.account_balance_wallet_rounded, size: 24),
            onPressed: () => _openBuyCreditSheet(),
          ),
          IconButton(
            tooltip: 'पुराने काम',
            icon: const Icon(Icons.history_rounded, size: 24),
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const LocalWorkHistoryScreen()),
            ),
          ),
          IconButton(
            tooltip: 'ID बदलें',
            icon: const Icon(Icons.logout_rounded,
                size: 24, color: Color(0xFFDC2626)),
            onPressed: _logoutAndSwitchId,
          ),
          _buildCornerProfileAvatar(),
        ],
      ),
      body: Column(
        children: [
          Container(
            color: Colors.white,
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
            child: Column(
              children: [
                Row(
                  children: [
                    Expanded(
                      child: SizedBox(
                        height: 52,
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
                          child: const Text('Work',
                              style: TextStyle(
                                  fontSize: 17, fontWeight: FontWeight.w900)),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: SizedBox(
                        height: 52,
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
                          child: const Text('Available',
                              style: TextStyle(
                                  fontSize: 17, fontWeight: FontWeight.w900)),
                        ),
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
                        : 'नाम, काम या पता खोजें...',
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
      floatingActionButton: (_selectedTab == 0 && isOwner)
          ? FloatingActionButton.extended(
              onPressed: () => showModalBottomSheet(
                context: context,
                isScrollControlled: true,
                builder: (_) => EndoPostWorkSheet(
                  worksRef: _worksRef,
                  currentUser: _activeUser,
                  onNeedCredit: (shortfall) =>
                      _openBuyCreditSheet(suggestedAmount: shortfall),
                  onTokenLocked: (newWallet, newLocked) {
                    if (!mounted) return;
                    setState(() {
                      _walletBalance = newWallet;
                      _lockedTokenBalance = newLocked;
                    });
                  },
                ),
              ),
              icon: const Icon(Icons.add_rounded),
              label: const Text('काम डालें'),
            )
          : null,
    );
  }

  Widget _buildAvailableLabourTab() {
    return StreamBuilder(
      stream: _labourRef.onValue,
      builder: (context, snap) {
        final list = [];
        final raw = (snap.data as DatabaseEvent?)?.snapshot.value;
        if (raw is Map) {
          raw.forEach((k, v) {
            if (v is Map) {
              final item = LabourProfileModel.fromMap(k.toString(), v);
              if (_searchQuery.isNotEmpty) {
                final hay =
                    '${item.name} ${item.workType} ${item.fullAddress}'
                        .toLowerCase();
                if (!hay.contains(_searchQuery)) return;
              }
              list.add(item);
            }
          });
        }
        final freeCount =
            list.where((e) => (e as LabourProfileModel).isAvailable).length;

        return Column(
          children: [
            Container(
              width: double.infinity,
              color: const Color(0xFFECFDF5),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              child: Text(
                'खाली: $freeCount • काम पर: ${list.length - freeCount} • क्रेडिट: ₹20/लेबर',
                style: const TextStyle(
                  fontWeight: FontWeight.w800,
                  color: Color(0xFF065F46),
                ),
              ),
            ),
            Expanded(
              child: list.isEmpty
                  ? const Center(
                      child: Text('अभी कोई मिस्त्री/लेबर उपलब्ध नहीं है।'))
                  : ListView.builder(
                      padding: const EdgeInsets.fromLTRB(12, 8, 12, 24),
                      itemCount: list.length,
                      itemBuilder: (context, i) {
                        final l = list[i] as LabourProfileModel;
                        return Card(
                          margin: const EdgeInsets.only(bottom: 10),
                          child: Padding(
                            padding: const EdgeInsets.all(12),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.center,
                              children: [
                                CircleAvatar(
                                  radius: 26,
                                  backgroundColor: const Color(0xFFE2E8F0),
                                  child: l.photoBase64.isEmpty
                                      ? const Icon(Icons.person)
                                      : ClipOval(
                                          child: _buildBase64Thumb(
                                            base64Str: l.photoBase64,
                                            width: 52,
                                            height: 52,
                                            fallback: const Icon(Icons.person),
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
                                        '${l.name} • ${l.workType}',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          fontSize: 17,
                                          fontWeight: FontWeight.w800,
                                        ),
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        '${_maskedWorkerId(l.phoneId)} • ${l.isAvailable ? "खाली" : "काम पर"}',
                                        style: TextStyle(
                                          fontSize: 13,
                                          color: l.isAvailable
                                              ? const Color(0xFF059669)
                                              : const Color(0xFF64748B),
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                      if (l.fullAddress.isNotEmpty) ...[
                                        const SizedBox(height: 2),
                                        Text(
                                          _maskAddressForPrivacy(l.fullAddress,
                                              unlocked: false),
                                          maxLines: 2,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                            fontSize: 13,
                                            color: Color(0xFF475569),
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                                if (l.isAvailable)
                                  ElevatedButton.icon(
                                    onPressed: () => _bookLabourOneClick(l),
                                    icon: const Icon(Icons.bolt_rounded,
                                        size: 18),
                                    label: const Text('1-Click'),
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
    final myPhone = _normalizePhoneKey(_activeUser.phone);
    return StreamBuilder(
      stream: _worksRef.onValue,
      builder: (context, snap) {
        final posts = [];
        final raw = (snap.data as DatabaseEvent?)?.snapshot.value;
        if (raw is Map) {
          raw.forEach((k, v) {
            if (v is Map) {
              final p = WorkPostModel.fromMap(k.toString(), v);
              if (p.status == 'FINALIZED' || p.isExpired24Hours) return;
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
            final isOwner = _isWorkOwner(p);
            final addrShown = _maskAddressForPrivacy(
              p.customerAddress,
              unlocked: false,
            );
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
                      currentUser: _activeUser,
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
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Expanded(
                                child: Text(
                                  p.title,
                                  style: const TextStyle(
                                    fontSize: 20,
                                    fontWeight: FontWeight.w900,
                                    color: Color(0xFF0F172A),
                                  ),
                                ),
                              ),
                              if (isOwner &&
                                  p.status != 'FINALIZED' &&
                                  p.status != 'CONFIRMED')
                                IconButton(
                                  tooltip: 'अपना काम डिलीट करें',
                                  icon: const Icon(
                                    Icons.delete_outline,
                                    color: Color(0xFFDC2626),
                                  ),
                                  onPressed: () => _deleteWorkPost(p),
                                ),
                            ],
                          ),
                          if (addrShown.isNotEmpty) ...[
                            const SizedBox(height: 4),
                            Text(
                              addrShown,
                              style: const TextStyle(
                                  fontSize: 14, color: Color(0xFF475569)),
                            ),
                          ],
                          if (p.estimatedBudget > 0) ...[
                            const SizedBox(height: 6),
                            Text(
                              'रियल बजट: ₹${p.estimatedBudget.toStringAsFixed(0)} • 5% टोकन लॉक: ₹${(p.lockedCommission > 0 ? p.lockedCommission : WorkCommissionService.commission(p.estimatedBudget)).toStringAsFixed(0)}',
                              style: const TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w800,
                                color: Color(0xFF0F172A),
                              ),
                            ),
                          ],
                          const SizedBox(height: 8),
                          Text(
                            p.status == 'FINALIZED'
                                ? 'फाइनल: ₹${p.finalAmount.toStringAsFixed(0)}'
                                : p.status == 'CANCELLED'
                                    ? 'कैंसल • हिस्ट्री से रीपोस्ट करें'
                                    : 'बिड चालू • 5% टोकन सुरक्षित',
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
  final void Function(double shortfallAmount)? onNeedCredit;
  final void Function(double newWallet, double newLocked)? onTokenLocked;

  const EndoPostWorkSheet({
    super.key,
    required this.worksRef,
    required this.currentUser,
    this.onNeedCredit,
    this.onTokenLocked,
  });
  @override
  State createState() => _EndoPostWorkSheetState();
}

class _EndoPostWorkSheetState extends State<EndoPostWorkSheet> {
  final _titleCtrl = TextEditingController();
  final _addressCtrl = TextEditingController();
  final _budgetCtrl = TextEditingController();
  final _descCtrl = TextEditingController();
  final _photos = [];
  bool _saving = false;

  @override
  void dispose() {
    _titleCtrl.dispose();
    _addressCtrl.dispose();
    _budgetCtrl.dispose();
    _descCtrl.dispose();
    super.dispose();
  }

  Future _pickPhotos() async {
    final picked = await _pickMultipleImagesAsBase64();
    if (picked is List && picked.isNotEmpty && mounted) {
      setState(() => _photos.addAll(picked));
    }
  }

  Future _submit() async {
    if (widget.currentUser.canBid || _titleCtrl.text.trim().isEmpty) return;

    final budget = double.tryParse(_budgetCtrl.text.trim()) ?? 0;
    if (budget < kMinWorkBudget) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
              'कम से कम ₹500 का रियल बजट डालो। ₹500 से नीचे काम पोस्ट नहीं होगा।'),
        ),
      );
      return;
    }

    final requiredToken = WorkCommissionService.commission(budget);
    final ownerPhone = _normalizePhoneKey(widget.currentUser.phone);
    final ownerRef =
        FirebaseDatabase.instance.ref().child('bid_hub_users').child(ownerPhone);

    double currentWallet = widget.currentUser.walletBalance;
    double currentLocked = widget.currentUser.lockedTokenBalance;
    try {
      final snap = await ownerRef.get();
      if (snap.exists && snap.value is Map) {
        final u = HubUserModel.fromMap(ownerPhone, snap.value as Map);
        currentWallet = u.walletBalance;
        currentLocked = u.lockedTokenBalance;
      }
    } catch (_) {}

    if (currentWallet < requiredToken) {
      final shortfall = (requiredToken - currentWallet).ceilToDouble();
      if (!mounted) return;
      await showDialog(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('वॉलेट बैलेंस कम है'),
          content: Text(
            'रियल बजट ₹${budget.toStringAsFixed(0)} का 5% टोकन ₹${requiredToken.toStringAsFixed(0)} बनता है।\n'
            'आपके वॉलेट में ₹${currentWallet.toStringAsFixed(0)} हैं — ₹${shortfall.toStringAsFixed(0)} और डालो, तब आपका काम पोस्ट होगा।',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('ठीक है'),
            ),
            ElevatedButton.icon(
              icon: const Icon(Icons.account_balance_wallet_rounded),
              label: const Text('क्रेडिट डालें'),
              onPressed: () {
                Navigator.pop(ctx);
                Navigator.pop(context);
                widget.onNeedCredit?.call(shortfall);
              },
            ),
          ],
        ),
      );
      return;
    }

    setState(() => _saving = true);
    try {
      final nextWallet = currentWallet - requiredToken;
      final nextLocked = currentLocked + requiredToken;
      await ownerRef.update({
        'walletBalance': nextWallet,
        'lockedTokenBalance': nextLocked,
      });
      widget.onTokenLocked?.call(nextWallet, nextLocked);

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
        estimatedBudget: budget,
        lockedCommission: requiredToken,
        budgetHint: 'रियल बजट ₹${budget.toStringAsFixed(0)} • 5% टोकन लॉक',
        photoList: List.from(_photos),
        status: 'OPEN',
        createdAt: DateTime.now().millisecondsSinceEpoch,
      );
      await ref.set(post.toMap());
      if (mounted) {
        Navigator.pop(context);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
                'काम पोस्ट हो गया! ₹${requiredToken.toStringAsFixed(0)} (5%) टोकन लॉक।'),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final est = double.tryParse(_budgetCtrl.text.trim()) ?? 0;
    final token = WorkCommissionService.commission(est);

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
              'नया काम डालें (5% टोकन लॉक ज़रूरी)',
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
              decoration: const InputDecoration(
                labelText: 'इलाका / पता (कोठी नंबर लॉक रहेगा)',
              ),
            ),
            TextField(
              controller: _budgetCtrl,
              keyboardType:
                  const TextInputType.numberWithOptions(decimal: true),
              onChanged: (_) => setState(() {}),
              decoration: const InputDecoration(
                labelText: 'रियल बजट (₹) *',
                hintText: 'कम से कम ₹500 डालो',
                prefixText: '₹ ',
              ),
            ),
            if (est > 0)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  est < kMinWorkBudget
                      ? 'मिनिमम ₹500 ज़रूरी है'
                      : '5% टोकन कटौती: ₹${token.toStringAsFixed(0)}',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w800,
                    color: est < kMinWorkBudget
                        ? const Color(0xFFDC2626)
                        : const Color(0xFF059669),
                  ),
                ),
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
  State createState() => _EndoWorkBidScreenState();
}

class _EndoWorkBidScreenState extends State<EndoWorkBidScreen> {
  final _amtCtrl = TextEditingController(text: '5000');
  final _noteCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    if (widget.work.estimatedBudget >= kMinWorkBudget) {
      _amtCtrl.text = widget.work.estimatedBudget.toStringAsFixed(0);
    }
  }

  void _adjustBid(double delta) {
    final current = double.tryParse(_amtCtrl.text.trim()) ?? 0;
    final next = (current + delta).clamp(kMinWorkBudget, 10000000);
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
    final baseAmount = widget.work.estimatedBudget > bid.bidAmount
        ? widget.work.estimatedBudget
        : bid.bidAmount;
    final tokenAmt = widget.work.lockedCommission > 0
        ? widget.work.lockedCommission
        : WorkCommissionService.commission(baseAmount);

    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final historyMap = _toStringKeyMap(widget.work.toMap());
    historyMap['status'] = 'FINALIZED';
    historyMap['ownerPhone'] = widget.work.customerPhone;
    historyMap['finalBidderPhone'] = bid.bidderPhone;
    historyMap['finalBidderName'] = bid.bidderName;
    historyMap['finalAmount'] = baseAmount;
    historyMap['finalCommission'] = tokenAmt;
    historyMap['contactUnlocked'] = true;
    historyMap['finalizedAt'] = nowMs;

    await LocalWorkHistoryStore.saveFinalizedWork(
      historyMap,
      roleTag: 'मालिक',
    );

    await widget.workRef.remove();

    if (!mounted) return;
    Navigator.pop(context);
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text(
            'बिड कन्फ़र्म — पुराने काम में दोनों के नंबर और पूरा पता खुल गया।'),
      ),
    );
  }

  Future _cancelWorkAndRefundToken() async {
    final tokenAmt = widget.work.lockedCommission > 0
        ? widget.work.lockedCommission
        : (widget.work.finalCommission > 0
            ? widget.work.finalCommission
            : WorkCommissionService.commission(widget.work.estimatedBudget));
    final ownerPhone = _normalizePhoneKey(widget.work.customerPhone);
    if (ownerPhone.isNotEmpty && tokenAmt > 0) {
      final userRef = FirebaseDatabase.instance
          .ref()
          .child('bid_hub_users')
          .child(ownerPhone);
      final snap = await userRef.get();
      if (snap.exists && snap.value is Map) {
        final u = HubUserModel.fromMap(ownerPhone, snap.value as Map);
        final nextLocked =
            (u.lockedTokenBalance - tokenAmt).clamp(0.0, double.infinity);
        await userRef.update({
          'walletBalance': u.walletBalance + tokenAmt,
          'lockedTokenBalance': nextLocked,
        });
      }
    }
    await widget.workRef.update({'status': 'CANCELLED'});
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          'काम कैंसल हुआ — ₹${tokenAmt.toStringAsFixed(0)} क्रेडिट वॉलेट में वापस।',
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
          if (widget.work.status == 'FINALIZED')
            Card(
              margin: const EdgeInsets.all(12),
              color: const Color(0xFFECFDF5),
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'कन्फ़र्म हो गया — दोनों के नंबर और पूरा पता खुल गया',
                      style: TextStyle(
                          fontWeight: FontWeight.w900, color: Color(0xFF065F46)),
                    ),
                    const SizedBox(height: 6),
                    Text(
                        'मालिक: ${widget.work.customerName} (${widget.work.customerPhone})'),
                    Text(
                        'वर्कर: ${widget.work.finalBidderName} (${widget.work.finalBidderPhone})'),
                    if (widget.work.customerAddress.isNotEmpty)
                      Text('पूरा पता: ${widget.work.customerAddress}'),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      children: [
                        if (widget.work.customerPhone.isNotEmpty)
                          ElevatedButton.icon(
                            onPressed: () => _openDirectCall(
                                context, widget.work.customerPhone),
                            icon: const Icon(Icons.call_rounded, size: 18),
                            label: const Text('मालिक को कॉल'),
                          ),
                        if (widget.work.finalBidderPhone.isNotEmpty)
                          ElevatedButton.icon(
                            onPressed: () => _openDirectCall(
                                context, widget.work.finalBidderPhone),
                            icon: const Icon(Icons.call_rounded, size: 18),
                            label: const Text('वर्कर को कॉल'),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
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
            child: StreamBuilder(
              stream: widget.workRef.child('bids').onValue,
              builder: (context, snap) {
                final bids = [];
                final raw = (snap.data as DatabaseEvent?)?.snapshot.value;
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
                                    icon: const Icon(Icons.call_rounded,
                                        color: Color(0xFF059669)),
                                    onPressed: () => _openDirectCall(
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

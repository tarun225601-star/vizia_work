import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

const List<String> kShopCategories = [
  'सभी',
  'टाइल्स',
  'सैनिटरी',
  'केमिकल्स',
  'गेट-ग्रिल',
  'नक्शा',
  'कारीगर',
];

const List<String> kSelectableShopCategories = [
  'टाइल्स',
  'सैनिटरी',
  'केमिकल्स',
  'गेट-ग्रिल',
  'नक्शा',
];

const List<String> kWorkerSkills = [
  'टाइल मिस्त्री',
  'सैनिटरी / प्लंबर',
  'वेल्डर / गेट-ग्रिल',
  'पेंटर / पुट्टी',
  'इलेक्ट्रीशियन',
  'नक्शा / आर्किटेक्ट',
];

const String kUserTypeShop = 'SHOP_OWNER';
const String kUserTypeWorker = 'WORKER';
const String kUserTypeBuyer = 'BUYER';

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

  runApp(const TileAndSanitaryHubApp());
}

class TileAndSanitaryHubApp extends StatelessWidget {
  const TileAndSanitaryHubApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Tile and Sanitary Hub',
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

Future<String> _pickImageAsBase64({
  ImageSource source = ImageSource.gallery,
}) async {
  final ImagePicker picker = ImagePicker();
  final XFile? picked = await picker.pickImage(
    source: source,
    maxWidth: 640,
    imageQuality: 50,
  );
  if (picked == null) return '';
  final Uint8List bytes = await picked.readAsBytes();
  return base64Encode(bytes);
}

Widget _buildBase64Thumb({
  required String base64Str,
  required double width,
  required double height,
  required Widget fallback,
  int? cacheWidth,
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
    cacheWidth: cacheWidth,
    gaplessPlayback: true,
    errorBuilder: (_, __, ___) => fallback,
  );
}

String _cleanPhoneNumber(String rawPhone) {
  String digits = rawPhone.replaceAll(RegExp(r'[^0-9]'), '');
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

String _generateUniqueShopId() {
  final int ms = DateTime.now().millisecondsSinceEpoch;
  final int randPart = (ms % 900000) + 100000;
  return 'SHOP-$randPart';
}

String _userTypeLabel(String type) {
  switch (type) {
    case kUserTypeShop:
      return 'शॉप वाला';
    case kUserTypeWorker:
      return 'कारीगर';
    case kUserTypeBuyer:
    default:
      return 'सामान खरीदना है';
  }
}

class UserProfileModel {
  final String phone;
  final String address;
  final String userType;
  final String name;
  final String password;
  final String skill;
  final String rateInfo;
  final int createdAt;

  UserProfileModel({
    required this.phone,
    required this.address,
    required this.userType,
    required this.name,
    required this.password,
    this.skill = 'टाइल मिस्त्री',
    this.rateInfo = '',
    required this.createdAt,
  });

  Map<String, dynamic> toMap() {
    return {
      'phone': phone,
      'address': address,
      'userType': userType,
      'name': name,
      'password': password,
      'skill': skill,
      'rateInfo': rateInfo,
      'createdAt': createdAt,
    };
  }

  factory UserProfileModel.fromMap(String key, Map<dynamic, dynamic> map) {
    return UserProfileModel(
      phone: _normalizePhoneKey(key),
      address: (map['address'] ?? '').toString(),
      userType: (map['userType'] ?? kUserTypeBuyer).toString(),
      name: (map['name'] ?? '').toString(),
      password: (map['password'] ?? '').toString(),
      skill: (map['skill'] ?? 'टाइल मिस्त्री').toString(),
      rateInfo: (map['rateInfo'] ?? '').toString(),
      createdAt: (map['createdAt'] is int)
          ? map['createdAt'] as int
          : int.tryParse(map['createdAt']?.toString() ?? '0') ?? 0,
    );
  }
}

class ShopModel {
  final String id;
  final String uniqueShopId;
  final String ownerPhone;
  final String ownerPassword;
  final String name;
  final String address;
  final String phone;
  final String imageBase64;
  final List<String> categories;
  final int createdAt;

  ShopModel({
    required this.id,
    required this.uniqueShopId,
    required this.ownerPhone,
    required this.ownerPassword,
    required this.name,
    required this.address,
    required this.phone,
    required this.imageBase64,
    required this.categories,
    required this.createdAt,
  });

  Map<String, dynamic> toMap() {
    return {
      'uniqueShopId': uniqueShopId,
      'ownerPhone': _normalizePhoneKey(ownerPhone),
      'ownerPassword': ownerPassword,
      'name': name,
      'address': address,
      'phone': phone,
      'imageBase64': imageBase64,
      'categories': categories,
      'createdAt': createdAt,
    };
  }

  factory ShopModel.fromMap(String id, Map<dynamic, dynamic> map) {
    List<String> cats = [];
    if (map['categories'] is List) {
      cats = (map['categories'] as List)
          .map((e) => e.toString())
          .where((e) => e.trim().isNotEmpty && e != 'कारीगर' && e != 'सभी')
          .toList();
    } else if (map['category'] != null) {
      final single = map['category'].toString();
      if (single != 'कारीगर' && single != 'सभी') {
        cats = [single];
      }
    }
    if (cats.isEmpty) cats = ['टाइल्स'];

    final String img =
        (map['imageBase64'] ?? map['imageUrl'] ?? '').toString();

    return ShopModel(
      id: id,
      uniqueShopId: (map['uniqueShopId'] ?? id).toString(),
      ownerPhone: _normalizePhoneKey(
        (map['ownerPhone'] ?? map['phone'] ?? '').toString(),
      ),
      ownerPassword: (map['ownerPassword'] ?? '').toString(),
      name: (map['name'] ?? 'दुकान').toString(),
      address: (map['address'] ?? '').toString(),
      phone: (map['phone'] ?? '').toString(),
      imageBase64: img,
      categories: cats,
      createdAt: (map['createdAt'] is int)
          ? map['createdAt'] as int
          : int.tryParse(map['createdAt']?.toString() ?? '0') ?? 0,
    );
  }
}

class ShopItemModel {
  final String id;
  final String title;
  final String price;
  final String details;
  final String imageBase64;

  ShopItemModel({
    required this.id,
    required this.title,
    required this.price,
    required this.details,
    required this.imageBase64,
  });

  Map<String, dynamic> toMap() {
    return {
      'title': title,
      'price': price,
      'details': details,
      'imageBase64': imageBase64,
    };
  }

  factory ShopItemModel.fromMap(String id, Map<dynamic, dynamic> map) {
    final String img =
        (map['imageBase64'] ?? map['imageUrl'] ?? '').toString();

    return ShopItemModel(
      id: id,
      title: (map['title'] ?? 'आइटम').toString(),
      price: (map['price'] ?? '').toString(),
      details: (map['details'] ?? '').toString(),
      imageBase64: img,
    );
  }
}

Future<void> _sendWhatsAppOrder({
  required BuildContext context,
  required ShopModel shop,
  required UserProfileModel currentUser,
  ShopItemModel? item,
  String customNote = '',
  String customPhotoBase64 = '',
}) async {
  final String waPhone = _cleanPhoneNumber(shop.phone);
  if (waPhone.isEmpty) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('इस दुकान का मोबाइल/WhatsApp नंबर उपलब्ध नहीं है।'),
        backgroundColor: Colors.red,
      ),
    );
    return;
  }

  final String orderId =
      'TSH-${DateTime.now().millisecondsSinceEpoch.toString().substring(7)}';
  final String itemLine = item != null
      ? 'चुना गया आइटम/मॉडल: *${item.title}*${item.price.isNotEmpty ? ' (रेट: ${item.price})' : ''}'
      : 'सामान्य ऑर्डर / रेट पूछताछ';
  final String detailLine = item != null && item.details.isNotEmpty
      ? '\nमॉडल/साइज विवरण: ${item.details}'
      : '';
  final String noteLine = customNote.trim().isNotEmpty
      ? '\nग्राहक नोट/मात्रा: ${customNote.trim()}'
      : '';

  final String message = '''
नमस्ते *${shop.name}* (${shop.address}),
मुझे *Tile and Sanitary Hub* के माध्यम से यह आइटम ऑर्डर करना है:
• दुकान ID: *${shop.uniqueShopId}*
• ऑर्डर ID: *$orderId*
• ग्राहक: *${currentUser.name}* (${currentUser.phone})
• पता: ${currentUser.address}
• $itemLine$detailLine$noteLine
'''.trim();

  final String activeBase64 = customPhotoBase64.trim().isNotEmpty
      ? customPhotoBase64.trim()
      : (item != null ? item.imageBase64.trim() : '');

  final Uint8List? photoBytes = _decodeBase64Image(activeBase64);

  if (photoBytes != null && photoBytes.isNotEmpty) {
    try {
      final Directory tempDir = await getTemporaryDirectory();
      final String filePath =
          '${tempDir.path}/order_${DateTime.now().millisecondsSinceEpoch}.jpg';
      final File imgFile = File(filePath);
      await imgFile.writeAsBytes(photoBytes, flush: true);

      await Share.shareXFiles(
        [XFile(imgFile.path, mimeType: 'image/jpeg')],
        text: message,
        subject: 'ऑर्डर $orderId - ${shop.name}',
      );
      return;
    } catch (_) {
      // फ़ाइल शेयर में कोई रुकावट आए तो नीचे टेक्स्ट WhatsApp लिंक चलेगा
    }
  }

  final Uri waUri = Uri.parse(
    'https://wa.me/$waPhone?text=${Uri.encodeComponent(message)}',
  );

  if (!await launchUrl(waUri, mode: LaunchMode.externalApplication)) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('WhatsApp नहीं खुल सका। कृपया नंबर जांचें।'),
          backgroundColor: Colors.red,
        ),
      );
    }
  }
}

Future<void> _contactWorkerWhatsApp(
  BuildContext context,
  UserProfileModel worker,
  UserProfileModel currentUser,
) async {
  final String waPhone = _cleanPhoneNumber(worker.phone);
  if (waPhone.isEmpty) return;
  final String msg = Uri.encodeComponent(
    'नमस्ते *${worker.name}* (${worker.skill}, ${worker.address}), मैं *${currentUser.name}* (${currentUser.phone}, ${currentUser.address}) *Tile and Sanitary Hub* से काम/संपर्क के लिए बात कर रहा हूँ।',
  );
  final Uri uri = Uri.parse('https://wa.me/$waPhone?text=$msg');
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
    _checkSession();
  }

  Future<void> _checkSession() async {
    await Future.delayed(const Duration(milliseconds: 500));
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    final String? savedPhone = prefs.getString('active_user_phone');
    final String phone = savedPhone != null ? _normalizePhoneKey(savedPhone) : '';

    if (!mounted) return;

    if (phone.isNotEmpty) {
      final snap = await FirebaseDatabase.instance
          .ref()
          .child('hub_users')
          .child(phone)
          .get();
      if (!mounted) return;
      if (snap.exists && snap.value is Map) {
        final profile =
            UserProfileModel.fromMap(phone, snap.value as Map<dynamic, dynamic>);
        Navigator.pushReplacement(
          context,
          MaterialPageRoute(
            builder: (_) => HubDashboardScreen(currentUser: profile),
          ),
        );
        return;
      }
    }

    Navigator.pushReplacement(
      context,
      MaterialPageRoute(builder: (_) => const OnboardingSetupScreen()),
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
            Icon(Icons.storefront_rounded, size: 64, color: Colors.white),
            SizedBox(height: 14),
            Text(
              'Tile and Sanitary Hub',
              style: TextStyle(
                color: Colors.white,
                fontSize: 24,
                fontWeight: FontWeight.w900,
              ),
            ),
            SizedBox(height: 20),
            CircularProgressIndicator(color: Colors.white),
          ],
        ),
      ),
    );
  }
}

class OnboardingSetupScreen extends StatefulWidget {
  const OnboardingSetupScreen({super.key});

  @override
  State<OnboardingSetupScreen> createState() => _OnboardingSetupScreenState();
}

class _OnboardingSetupScreenState extends State<OnboardingSetupScreen> {
  final TextEditingController _phoneController = TextEditingController();
  final TextEditingController _addressController = TextEditingController();
  final TextEditingController _nameController = TextEditingController();
  final TextEditingController _rateController = TextEditingController();
  final TextEditingController _passwordController = TextEditingController();
  final TextEditingController _confirmPasswordController = TextEditingController();

  String _selectedType = kUserTypeBuyer;
  String _selectedSkill = kWorkerSkills.first;
  bool _obscurePass = true;
  bool _isSaving = false;

  @override
  void dispose() {
    _phoneController.dispose();
    _addressController.dispose();
    _nameController.dispose();
    _rateController.dispose();
    _passwordController.dispose();
    _confirmPasswordController.dispose();
    super.dispose();
  }

  Future<void> _saveProfileAndEnterDashboard() async {
    final String cleanKey = _normalizePhoneKey(_phoneController.text.trim());
    final String address = _addressController.text.trim();
    final String name = _nameController.text.trim();
    final String pass = _passwordController.text;
    final String confirmPass = _confirmPasswordController.text;

    if (cleanKey.length < 10) {
      _showError('कृपया सही 10-अंकों का मोबाइल नंबर डालें।');
      return;
    }
    if (address.isEmpty) {
      _showError('कृपया अपना पूरा एड्रेस डालें।');
      return;
    }
    if (name.isEmpty) {
      _showError('कृपया अपना नाम डालें।');
      return;
    }
    if (pass.length < 4) {
      _showError('पासवर्ड कम से कम 4 अक्षरों का रखें।');
      return;
    }
    if (pass != confirmPass) {
      _showError('दोनों पासवर्ड एक जैसे होने चाहिए (डबल पासवर्ड मैच नहीं हुआ)।');
      return;
    }

    setState(() => _isSaving = true);
    try {
      final DatabaseReference userRef =
          FirebaseDatabase.instance.ref().child('hub_users').child(cleanKey);

      final existingSnap = await userRef.get();
      if (existingSnap.exists && existingSnap.value is Map) {
        final existing = UserProfileModel.fromMap(
          cleanKey,
          existingSnap.value as Map<dynamic, dynamic>,
        );
        if (existing.password.isNotEmpty && existing.password != pass) {
          _showError(
            'इस मोबाइल नंबर की प्रोफाइल पहले से बनी है — सही पासवर्ड डालें।',
          );
          return;
        }
      }

      final UserProfileModel profile = UserProfileModel(
        phone: cleanKey,
        address: address,
        userType: _selectedType,
        name: name,
        password: pass,
        skill: _selectedType == kUserTypeWorker ? _selectedSkill : '',
        rateInfo:
            _selectedType == kUserTypeWorker ? _rateController.text.trim() : '',
        createdAt: DateTime.now().millisecondsSinceEpoch,
      );

      await userRef.set(profile.toMap());

      final SharedPreferences prefs = await SharedPreferences.getInstance();
      await prefs.setString('active_user_phone', cleanKey);

      if (!mounted) return;
      Navigator.pushReplacement(
        context,
        MaterialPageRoute(
          builder: (_) => HubDashboardScreen(currentUser: profile),
        ),
      );
    } catch (e) {
      _showError('प्रोफाइल सेव नहीं हो सकी: $e');
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  void _showError(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(msg), backgroundColor: Colors.red),
    );
  }

  Widget _buildTypeCard({
    required String typeValue,
    required String title,
    required String subtitle,
    required IconData icon,
  }) {
    final bool selected = _selectedType == typeValue;
    return Expanded(
      child: GestureDetector(
        onTap: () => setState(() => _selectedType = typeValue),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 8),
          decoration: BoxDecoration(
            color: selected ? const Color(0xFFEFF6FF) : Colors.white,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: selected ? const Color(0xFF1E3A8A) : const Color(0xFFCBD5E1),
              width: selected ? 2 : 1,
            ),
          ),
          child: Column(
            children: [
              Icon(
                icon,
                color: selected ? const Color(0xFF1E3A8A) : const Color(0xFF64748B),
                size: 26,
              ),
              const SizedBox(height: 6),
              Text(
                title,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w800,
                  color: selected ? const Color(0xFF1E3A8A) : const Color(0xFF0F172A),
                ),
              ),
              const SizedBox(height: 2),
              Text(
                subtitle,
                textAlign: TextAlign.center,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 10, color: Color(0xFF64748B)),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final bool isWorker = _selectedType == kUserTypeWorker;

    return Scaffold(
      appBar: AppBar(
        title: const Text('प्रोफाइल व टाइप चुनें'),
      ),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                'Tile and Sanitary Hub में आपका स्वागत है',
                style: TextStyle(fontSize: 20, fontWeight: FontWeight.w900),
              ),
              const SizedBox(height: 4),
              const Text(
                'पहले मोबाइल नंबर व एड्रेस डालें, फिर अपना टाइप चुनकर डबल पासवर्ड से प्रोफाइल सेव करें।',
                style: TextStyle(fontSize: 13, color: Color(0xFF475569)),
              ),
              const SizedBox(height: 16),
              TextField(
                controller: _phoneController,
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
                controller: _addressController,
                maxLines: 2,
                decoration: const InputDecoration(
                  labelText: 'पूरा एड्रेस / इलाका *',
                  filled: true,
                  fillColor: Colors.white,
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 14),
              const Text(
                'आपको क्या करना है? (कैटेगरी चुनें)',
                style: TextStyle(fontSize: 14, fontWeight: FontWeight.w800),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  _buildTypeCard(
                    typeValue: kUserTypeShop,
                    title: 'शॉप वाला',
                    subtitle: 'दुकान/आइटम जोड़ें',
                    icon: Icons.storefront_rounded,
                  ),
                  const SizedBox(width: 8),
                  _buildTypeCard(
                    typeValue: kUserTypeWorker,
                    title: 'कारीगर',
                    subtitle: 'मिस्त्री/काम/सेवा',
                    icon: Icons.engineering_rounded,
                  ),
                  const SizedBox(width: 8),
                  _buildTypeCard(
                    typeValue: kUserTypeBuyer,
                    title: 'सामान खरीदना है',
                    subtitle: 'ऑर्डर/रेट देखें',
                    icon: Icons.shopping_bag_rounded,
                  ),
                ],
              ),
              if (isWorker) ...[
                const SizedBox(height: 14),
                DropdownButtonFormField<String>(
                  value: _selectedSkill,
                  decoration: const InputDecoration(
                    labelText: 'कारीगर का काम / हुनर',
                    filled: true,
                    fillColor: Colors.white,
                    border: OutlineInputBorder(),
                  ),
                  items: kWorkerSkills
                      .map((s) => DropdownMenuItem(value: s, child: Text(s)))
                      .toList(),
                  onChanged: (val) {
                    if (val != null) setState(() => _selectedSkill = val);
                  },
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: _rateController,
                  decoration: const InputDecoration(
                    labelText: 'काम का रेट / अनुभव (वैकल्पिक, जैसे: ₹25/sq.ft)',
                    filled: true,
                    fillColor: Colors.white,
                    border: OutlineInputBorder(),
                  ),
                ),
              ],
              const SizedBox(height: 14),
              TextField(
                controller: _nameController,
                decoration: const InputDecoration(
                  labelText: 'आपका नाम / फर्म का नाम *',
                  filled: true,
                  fillColor: Colors.white,
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _passwordController,
                obscureText: _obscurePass,
                decoration: InputDecoration(
                  labelText: 'पासवर्ड बनाएं *',
                  filled: true,
                  fillColor: Colors.white,
                  border: const OutlineInputBorder(),
                  suffixIcon: IconButton(
                    icon: Icon(
                      _obscurePass ? Icons.visibility_off : Icons.visibility,
                    ),
                    onPressed: () => setState(() => _obscurePass = !_obscurePass),
                  ),
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _confirmPasswordController,
                obscureText: _obscurePass,
                decoration: const InputDecoration(
                  labelText: 'पासवर्ड दोबारा डालें (Confirm Password) *',
                  filled: true,
                  fillColor: Colors.white,
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 18),
              ElevatedButton(
                onPressed: _isSaving ? null : _saveProfileAndEnterDashboard,
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFF1E3A8A),
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(vertical: 15),
                ),
                child: _isSaving
                    ? const SizedBox(
                        width: 22,
                        height: 22,
                        child: CircularProgressIndicator(
                          color: Colors.white,
                          strokeWidth: 2.5,
                        ),
                      )
                    : const Text(
                        'प्रोफाइल सेव करें और मेन डैशबोर्ड पर जाएं',
                        style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold),
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class HubDashboardScreen extends StatefulWidget {
  final UserProfileModel currentUser;
  const HubDashboardScreen({super.key, required this.currentUser});

  @override
  State<HubDashboardScreen> createState() => _HubDashboardScreenState();
}

class _HubDashboardScreenState extends State<HubDashboardScreen> {
  final DatabaseReference _shopsRef =
      FirebaseDatabase.instance.ref().child('hub_shops');
  final DatabaseReference _usersRef =
      FirebaseDatabase.instance.ref().child('hub_users');
  final TextEditingController _searchController = TextEditingController();

  String _selectedCategory = 'सभी';
  String _searchQuery = '';

  bool get _isShopOwner => widget.currentUser.userType == kUserTypeShop;

  bool _canManageShop(ShopModel shop) {
    final String myPhone = _normalizePhoneKey(widget.currentUser.phone);
    final String owner = _normalizePhoneKey(shop.ownerPhone);
    return _isShopOwner && myPhone.isNotEmpty && myPhone == owner;
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  List<ShopModel> _filterShops(List<ShopModel> allShops) {
    return allShops.where((shop) {
      final bool matchesCategory =
          _selectedCategory == 'सभी' || shop.categories.contains(_selectedCategory);
      final String q = _searchQuery.trim().toLowerCase();
      final bool matchesSearch = q.isEmpty ||
          shop.name.toLowerCase().contains(q) ||
          shop.address.toLowerCase().contains(q) ||
          shop.phone.toLowerCase().contains(q) ||
          shop.uniqueShopId.toLowerCase().contains(q) ||
          shop.categories.any((c) => c.toLowerCase().contains(q));
      return matchesCategory && matchesSearch;
    }).toList();
  }

  Future<bool> _verifyShopPasswordDialog(
    ShopModel shop, {
    required String actionTitle,
  }) async {
    if (!_canManageShop(shop)) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('केवल इस दुकान का मालिक ही इसे एडिट या डिलीट कर सकता है।'),
          backgroundColor: Colors.red,
        ),
      );
      return false;
    }

    if (shop.ownerPassword.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('इस दुकान का पासवर्ड सेट नहीं है।'),
          backgroundColor: Colors.red,
        ),
      );
      return false;
    }

    final TextEditingController passCtrl = TextEditingController();
    bool verified = false;

    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('$actionTitle (${shop.uniqueShopId})'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('पुष्टि के लिए "${shop.name}" का पासवर्ड डालें।'),
            const SizedBox(height: 12),
            TextField(
              controller: passCtrl,
              obscureText: true,
              decoration: const InputDecoration(
                labelText: 'दुकान का पासवर्ड डालें',
                border: OutlineInputBorder(),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('रद्द करें'),
          ),
          ElevatedButton(
            onPressed: () {
              if (passCtrl.text == shop.ownerPassword) {
                verified = true;
                Navigator.pop(ctx);
              } else {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(
                    content: Text('गलत पासवर्ड!'),
                    backgroundColor: Colors.red,
                  ),
                );
              }
            },
            child: const Text('कन्फ़र्म करें'),
          ),
        ],
      ),
    );

    passCtrl.dispose();
    return verified;
  }

  Future<void> _editShopWithPassword(ShopModel shop) async {
    final bool ok = await _verifyShopPasswordDialog(shop, actionTitle: 'एडिट');
    if (!ok || !mounted) return;

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => ShopFormSheet(
        shopsRef: _shopsRef,
        currentUser: widget.currentUser,
        existingShop: shop,
      ),
    );
  }

  Future<void> _deleteShopWithPassword(ShopModel shop) async {
    final bool ok = await _verifyShopPasswordDialog(shop, actionTitle: 'डिलीट');
    if (!ok || !mounted) return;

    try {
      await _shopsRef.child(shop.id).remove();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('${shop.name} (${shop.uniqueShopId}) हटा दी गई।')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('हटाने में एरर: $e'), backgroundColor: Colors.red),
        );
      }
    }
  }

  void _openAddShopSheet() {
    if (!_isShopOwner) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('नई दुकान केवल "शॉप वाला" टाइप वाला यूज़र ही जोड़ सकता है।'),
          backgroundColor: Colors.red,
        ),
      );
      return;
    }

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => ShopFormSheet(
        shopsRef: _shopsRef,
        currentUser: widget.currentUser,
      ),
    );
  }

  Future<void> _switchOrResetProfile() async {
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    await prefs.remove('active_user_phone');
    if (!mounted) return;
    Navigator.pushReplacement(
      context,
      MaterialPageRoute(builder: (_) => const OnboardingSetupScreen()),
    );
  }

  Widget _buildWorkersTabBody() {
    return StreamBuilder<DatabaseEvent>(
      stream: _usersRef.onValue,
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const Center(child: CircularProgressIndicator());
        }

        final List<UserProfileModel> workers = [];
        final raw = snapshot.data?.snapshot.value;
        if (raw is Map) {
          raw.forEach((key, value) {
            if (value is Map) {
              final profile =
                  UserProfileModel.fromMap(key.toString(), value);
              if (profile.userType == kUserTypeWorker) {
                final String q = _searchQuery.trim().toLowerCase();
                final bool matches = q.isEmpty ||
                    profile.name.toLowerCase().contains(q) ||
                    profile.skill.toLowerCase().contains(q) ||
                    profile.address.toLowerCase().contains(q) ||
                    profile.phone.toLowerCase().contains(q);
                if (matches) workers.add(profile);
              }
            }
          });
        }

        if (workers.isEmpty) {
          return Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.engineering_rounded,
                      size: 56, color: Color(0xFF94A3B8)),
                  const SizedBox(height: 12),
                  const Text(
                    'अभी कोई कारीगर सूची में नहीं मिला',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(height: 6),
                  const Text(
                    'कारीगर के रूप में जुड़ने के लिए ऊपर प्रोफाइल/टाइप बदलकर "कारीगर" चुनें।',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: Color(0xFF64748B)),
                  ),
                  const SizedBox(height: 14),
                  OutlinedButton.icon(
                    onPressed: _switchOrResetProfile,
                    icon: const Icon(Icons.switch_account_rounded),
                    label: const Text('कारीगर प्रोफाइल बनाएं'),
                  ),
                ],
              ),
            ),
          );
        }

        return ListView.builder(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 24),
          itemCount: workers.length,
          itemBuilder: (context, index) {
            final worker = workers[index];
            return Card(
              margin: const EdgeInsets.only(bottom: 10),
              color: Colors.white,
              child: ListTile(
                leading: const CircleAvatar(
                  backgroundColor: Color(0xFFEFF6FF),
                  child: Icon(Icons.engineering_rounded, color: Color(0xFF1E3A8A)),
                ),
                title: Text(
                  worker.name.isNotEmpty ? worker.name : 'कारीगर',
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
                subtitle: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (worker.skill.isNotEmpty)
                      Text('हुनर: ${worker.skill}',
                          style: const TextStyle(
                              fontWeight: FontWeight.w700,
                              color: Color(0xFF1E3A8A))),
                    if (worker.rateInfo.isNotEmpty)
                      Text('रेट/अनुभव: ${worker.rateInfo}',
                          style: const TextStyle(color: Color(0xFF059669))),
                    if (worker.address.isNotEmpty) Text('पता: ${worker.address}'),
                    if (worker.phone.isNotEmpty)
                      Text('मोबाइल: ${worker.phone}',
                          style: const TextStyle(fontWeight: FontWeight.w600)),
                  ],
                ),
                trailing: IconButton(
                  tooltip: 'WhatsApp पर संपर्क करें',
                  onPressed: () =>
                      _contactWorkerWhatsApp(context, worker, widget.currentUser),
                  icon: const Icon(Icons.chat_rounded, color: Color(0xFF059669)),
                ),
              ),
            );
          },
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final bool isWorkersTab = _selectedCategory == 'कारीगर';

    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Tile and Sanitary Hub',
              style: TextStyle(fontSize: 19, fontWeight: FontWeight.w800),
            ),
            Text(
              '${widget.currentUser.name} • ${_userTypeLabel(widget.currentUser.userType)}',
              style: const TextStyle(fontSize: 11, color: Color(0xFF64748B)),
            ),
          ],
        ),
        actions: [
          IconButton(
            tooltip: 'प्रोफाइल / टाइप बदलें',
            onPressed: _switchOrResetProfile,
            icon: const Icon(Icons.switch_account_rounded, color: Color(0xFF1E3A8A)),
          ),
        ],
      ),
      body: Column(
        children: [
          Container(
            color: Colors.white,
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
            child: TextField(
              controller: _searchController,
              onChanged: (val) => setState(() => _searchQuery = val),
              decoration: InputDecoration(
                hintText: isWorkersTab
                    ? 'कारीगर का नाम, हुनर या इलाका खोजें...'
                    : 'दुकान, ID, टाइल, सैनिटरी या इलाका खोजें...',
                hintStyle: const TextStyle(fontSize: 14, color: Color(0xFF94A3B8)),
                prefixIcon: const Icon(Icons.search_rounded, color: Color(0xFF1E3A8A)),
                suffixIcon: _searchQuery.isNotEmpty
                    ? IconButton(
                        icon: const Icon(Icons.clear_rounded),
                        onPressed: () {
                          _searchController.clear();
                          setState(() => _searchQuery = '');
                        },
                      )
                    : null,
                filled: true,
                fillColor: const Color(0xFFF1F5F9),
                contentPadding: const EdgeInsets.symmetric(vertical: 12),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                  borderSide: BorderSide.none,
                ),
              ),
            ),
          ),
          Container(
            height: 48,
            color: Colors.white,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              itemCount: kShopCategories.length,
              separatorBuilder: (_, __) => const SizedBox(width: 8),
              itemBuilder: (context, index) {
                final String cat = kShopCategories[index];
                final bool isSelected = _selectedCategory == cat;
                return ChoiceChip(
                  label: Text(
                    cat,
                    style: TextStyle(
                      fontWeight: FontWeight.w700,
                      color: isSelected ? Colors.white : const Color(0xFF1E293B),
                    ),
                  ),
                  selected: isSelected,
                  selectedColor: const Color(0xFF1E3A8A),
                  backgroundColor: const Color(0xFFF1F5F9),
                  onSelected: (_) => setState(() => _selectedCategory = cat),
                );
              },
            ),
          ),
          const Divider(height: 1, color: Color(0xFFE2E8F0)),
          Expanded(
            child: isWorkersTab
                ? _buildWorkersTabBody()
                : StreamBuilder<DatabaseEvent>(
                    stream: _shopsRef.onValue,
                    builder: (context, snapshot) {
                      if (snapshot.hasError) {
                        return Center(
                          child: Text(
                            'डेटाबेस एरर: ${snapshot.error}',
                            textAlign: TextAlign.center,
                            style: const TextStyle(color: Colors.red),
                          ),
                        );
                      }

                      if (snapshot.connectionState == ConnectionState.waiting) {
                        return const Center(child: CircularProgressIndicator());
                      }

                      List<ShopModel> shops = [];
                      final raw = snapshot.data?.snapshot.value;
                      if (raw is Map) {
                        raw.forEach((key, value) {
                          if (value is Map) {
                            shops.add(ShopModel.fromMap(key.toString(), value));
                          }
                        });
                      }

                      shops.sort((a, b) => b.createdAt.compareTo(a.createdAt));
                      final filtered = _filterShops(shops);

                      if (filtered.isEmpty) {
                        return Center(
                          child: Padding(
                            padding: const EdgeInsets.all(24),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(Icons.storefront_outlined,
                                    size: 56, color: Color(0xFF94A3B8)),
                                const SizedBox(height: 12),
                                const Text(
                                  'कोई दुकान नहीं मिली',
                                  style: TextStyle(
                                      fontSize: 16, fontWeight: FontWeight.bold),
                                ),
                                if (_isShopOwner) ...[
                                  const SizedBox(height: 6),
                                  const Text(
                                    'नई दुकान जोड़ने के लिए नीचे "+ दुकान जोड़ें" दबाएं।',
                                    textAlign: TextAlign.center,
                                    style: TextStyle(color: Color(0xFF64748B)),
                                  ),
                                  const SizedBox(height: 16),
                                  ElevatedButton.icon(
                                    onPressed: _openAddShopSheet,
                                    icon: const Icon(Icons.add),
                                    label: const Text('दुकान जोड़ें'),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        );
                      }

                      return ListView.builder(
                        padding: const EdgeInsets.fromLTRB(12, 12, 12, 88),
                        itemCount: filtered.length,
                        itemBuilder: (context, index) {
                          final ShopModel shop = filtered[index];
                          final bool canManage = _canManageShop(shop);
                          return ShopCard(
                            shop: shop,
                            canManage: canManage,
                            onOpenShop: () {
                              Navigator.push(
                                context,
                                MaterialPageRoute(
                                  builder: (_) => ShopDetailScreen(
                                    shop: shop,
                                    shopRef: _shopsRef.child(shop.id),
                                    currentUser: widget.currentUser,
                                    canManage: canManage,
                                  ),
                                ),
                              );
                            },
                            onEditShop: () => _editShopWithPassword(shop),
                            onDeleteShop: () => _deleteShopWithPassword(shop),
                            onWhatsAppOrder: () => _sendWhatsAppOrder(
                              context: context,
                              shop: shop,
                              currentUser: widget.currentUser,
                            ),
                          );
                        },
                      );
                    },
                  ),
          ),
        ],
      ),
      floatingActionButton: (_isShopOwner && !isWorkersTab)
          ? FloatingActionButton.extended(
              onPressed: _openAddShopSheet,
              backgroundColor: const Color(0xFF1E3A8A),
              foregroundColor: Colors.white,
              icon: const Icon(Icons.add_rounded),
              label: const Text('दुकान जोड़ें',
                  style: TextStyle(fontWeight: FontWeight.bold)),
            )
          : null,
    );
  }
}

class ShopCard extends StatelessWidget {
  final ShopModel shop;
  final bool canManage;
  final VoidCallback onOpenShop;
  final VoidCallback onEditShop;
  final VoidCallback onDeleteShop;
  final VoidCallback onWhatsAppOrder;

  const ShopCard({
    super.key,
    required this.shop,
    required this.canManage,
    required this.onOpenShop,
    required this.onEditShop,
    required this.onDeleteShop,
    required this.onWhatsAppOrder,
  });

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      elevation: 1.5,
      color: Colors.white,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onOpenShop,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(12),
                    child: _buildBase64Thumb(
                      base64Str: shop.imageBase64,
                      width: 84,
                      height: 84,
                      cacheWidth: 200,
                      fallback: _placeholderThumb(),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                shop.name,
                                style: const TextStyle(
                                  fontSize: 17,
                                  fontWeight: FontWeight.w800,
                                  color: Color(0xFF0F172A),
                                ),
                              ),
                            ),
                            if (canManage) ...[
                              IconButton(
                                visualDensity: VisualDensity.compact,
                                tooltip: 'पासवर्ड डालकर एडिट करें',
                                onPressed: onEditShop,
                                icon: const Icon(Icons.edit_outlined,
                                    color: Color(0xFF1E3A8A), size: 20),
                              ),
                              IconButton(
                                visualDensity: VisualDensity.compact,
                                tooltip: 'पासवर्ड डालकर डिलीट करें',
                                onPressed: onDeleteShop,
                                icon: const Icon(Icons.delete_outline,
                                    color: Colors.redAccent, size: 20),
                              ),
                            ],
                          ],
                        ),
                        Text(
                          'ID: ${shop.uniqueShopId}',
                          style: const TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                            color: Color(0xFF1E3A8A),
                          ),
                        ),
                        if (shop.address.isNotEmpty) ...[
                          const SizedBox(height: 2),
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Icon(Icons.location_on_outlined,
                                  size: 16, color: Color(0xFF475569)),
                              const SizedBox(width: 4),
                              Expanded(
                                child: Text(
                                  shop.address,
                                  style: const TextStyle(
                                    fontSize: 13,
                                    color: Color(0xFF334155),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ],
                        if (shop.phone.isNotEmpty) ...[
                          const SizedBox(height: 4),
                          Row(
                            children: [
                              const Icon(Icons.phone_outlined,
                                  size: 16, color: Color(0xFF475569)),
                              const SizedBox(width: 4),
                              Text(
                                shop.phone,
                                style: const TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600,
                                  color: Color(0xFF0F172A),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: shop.categories
                    .map(
                      (cat) => Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 10, vertical: 4),
                        decoration: BoxDecoration(
                          color: const Color(0xFFEFF6FF),
                          borderRadius: BorderRadius.circular(20),
                        ),
                        child: Text(
                          cat,
                          style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: Color(0xFF1E3A8A),
                          ),
                        ),
                      ),
                    )
                    .toList(),
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: onOpenShop,
                      icon: const Icon(Icons.inventory_2_outlined, size: 18),
                      label: Text(
                          canManage ? 'आइटम देखें / जोड़ें' : 'आइटम देखें'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFF059669),
                        foregroundColor: Colors.white,
                      ),
                      onPressed: onWhatsAppOrder,
                      icon: const Icon(Icons.chat_rounded, size: 18),
                      label: const Text('WhatsApp ऑर्डर'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _placeholderThumb() {
    return Container(
      width: 84,
      height: 84,
      color: const Color(0xFFE2E8F0),
      child: const Icon(Icons.storefront_rounded,
          size: 34, color: Color(0xFF64748B)),
    );
  }
}

class ShopFormSheet extends StatefulWidget {
  final DatabaseReference shopsRef;
  final UserProfileModel currentUser;
  final ShopModel? existingShop;

  const ShopFormSheet({
    super.key,
    required this.shopsRef,
    required this.currentUser,
    this.existingShop,
  });

  @override
  State<ShopFormSheet> createState() => _ShopFormSheetState();
}

class _ShopFormSheetState extends State<ShopFormSheet> {
  late final TextEditingController _nameController;
  late final TextEditingController _addressController;
  late final TextEditingController _phoneController;
  late final TextEditingController _passwordController;
  late final List<String> _selectedCategories;

  String _imageBase64 = '';
  bool _isSaving = false;

  @override
  void initState() {
    super.initState();
    final existing = widget.existingShop;
    _nameController = TextEditingController(text: existing?.name ?? '');
    _addressController = TextEditingController(
      text: existing?.address ?? widget.currentUser.address,
    );
    _phoneController = TextEditingController(
      text: existing?.phone ?? widget.currentUser.phone,
    );
    _passwordController = TextEditingController(
      text: existing?.ownerPassword ?? widget.currentUser.password,
    );
    _selectedCategories = existing != null
        ? List<String>.from(existing.categories)
        : ['टाइल्स'];
    _imageBase64 = existing?.imageBase64 ?? '';
  }

  @override
  void dispose() {
    _nameController.dispose();
    _addressController.dispose();
    _phoneController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  Future<void> _pickPhoto() async {
    try {
      final String b64 = await _pickImageAsBase64(source: ImageSource.gallery);
      if (b64.isNotEmpty && mounted) {
        setState(() => _imageBase64 = b64);
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('फोटो चुनने में एरर: $e'), backgroundColor: Colors.red),
        );
      }
    }
  }

  Future<void> _saveOrUpdateShop() async {
    final String name = _nameController.text.trim();
    final String address = _addressController.text.trim();
    final String phone = _phoneController.text.trim();
    final String pass = _passwordController.text;

    if (name.isEmpty || phone.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('कृपया दुकान का नाम और मोबाइल नंबर भरें।'),
          backgroundColor: Colors.red,
        ),
      );
      return;
    }
    if (pass.length < 4) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('दुकान सुरक्षा के लिए कम से कम 4 अक्षरों का पासवर्ड रखें।'),
          backgroundColor: Colors.red,
        ),
      );
      return;
    }

    if (_selectedCategories.isEmpty) {
      _selectedCategories.add('टाइल्स');
    }

    setState(() => _isSaving = true);
    try {
      if (widget.existingShop == null) {
        final DatabaseReference newRef = widget.shopsRef.push();
        final String uniqueId = _generateUniqueShopId();
        final ShopModel newShop = ShopModel(
          id: newRef.key ?? '',
          uniqueShopId: uniqueId,
          ownerPhone: _normalizePhoneKey(widget.currentUser.phone),
          ownerPassword: pass,
          name: name,
          address: address,
          phone: phone,
          imageBase64: _imageBase64,
          categories: List<String>.from(_selectedCategories),
          createdAt: DateTime.now().millisecondsSinceEpoch,
        );
        await newRef.set(newShop.toMap());
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('$name सेव हो गई! ID: $uniqueId')),
          );
          Navigator.pop(context);
        }
      } else {
        final old = widget.existingShop!;
        final ShopModel updated = ShopModel(
          id: old.id,
          uniqueShopId: old.uniqueShopId,
          ownerPhone: old.ownerPhone,
          ownerPassword: pass,
          name: name,
          address: address,
          phone: phone,
          imageBase64: _imageBase64,
          categories: List<String>.from(_selectedCategories),
          createdAt: old.createdAt,
        );
        await widget.shopsRef.child(old.id).update(updated.toMap());
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('$name अपडेट हो गई।')),
          );
          Navigator.pop(context);
        }
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('सेव नहीं हो सका: $e'),
            backgroundColor: Colors.red,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final bool isEdit = widget.existingShop != null;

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
            Text(
              isEdit
                  ? 'दुकान एडिट करें (${widget.existingShop!.uniqueShopId})'
                  : 'नई दुकान जोड़ें',
              style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w800),
            ),
            const SizedBox(height: 12),
            GestureDetector(
              onTap: _pickPhoto,
              child: Container(
                height: 120,
                decoration: BoxDecoration(
                  color: const Color(0xFFF1F5F9),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: const Color(0xFFCBD5E1)),
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(14),
                  child: _buildBase64Thumb(
                    base64Str: _imageBase64,
                    width: double.infinity,
                    height: 120,
                    fallback: const Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(Icons.add_a_photo_outlined,
                            size: 30, color: Color(0xFF1E3A8A)),
                        SizedBox(height: 4),
                        Text('दुकान की फोटो चुनें (Base64 सेव होगी)'),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _nameController,
              decoration: const InputDecoration(
                labelText: 'दुकान का नाम *',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _addressController,
              maxLines: 2,
              decoration: const InputDecoration(
                labelText: 'पूरा पता / इलाका',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _phoneController,
              keyboardType: TextInputType.phone,
              decoration: const InputDecoration(
                labelText: 'मोबाइल / WhatsApp नंबर *',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _passwordController,
              obscureText: true,
              decoration: const InputDecoration(
                labelText: 'दुकान एडिट/डिलीट पासवर्ड *',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            const Text('दुकान की कैटेगरी चुनें:',
                style: TextStyle(fontWeight: FontWeight.w700)),
            const SizedBox(height: 6),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: kSelectableShopCategories.map((cat) {
                final bool selected = _selectedCategories.contains(cat);
                return FilterChip(
                  label: Text(cat),
                  selected: selected,
                  onSelected: (val) {
                    setState(() {
                      if (val) {
                        _selectedCategories.add(cat);
                      } else {
                        _selectedCategories.remove(cat);
                      }
                    });
                  },
                );
              }).toList(),
            ),
            const SizedBox(height: 16),
            ElevatedButton(
              onPressed: _isSaving ? null : _saveOrUpdateShop,
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFF1E3A8A),
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(vertical: 14),
              ),
              child: _isSaving
                  ? const SizedBox(
                      width: 22,
                      height: 22,
                      child: CircularProgressIndicator(
                        color: Colors.white,
                        strokeWidth: 2.5,
                      ),
                    )
                  : Text(
                      isEdit ? 'बदलाव सेव करें' : 'दुकान सेव करें',
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

class ShopDetailScreen extends StatefulWidget {
  final ShopModel shop;
  final DatabaseReference shopRef;
  final UserProfileModel currentUser;
  final bool canManage;

  const ShopDetailScreen({
    super.key,
    required this.shop,
    required this.shopRef,
    required this.currentUser,
    required this.canManage,
  });

  @override
  State<ShopDetailScreen> createState() => _ShopDetailScreenState();
}

class _ShopDetailScreenState extends State<ShopDetailScreen> {
  late final DatabaseReference _itemsRef;
  final TextEditingController _customNoteController = TextEditingController();
  String _customPhotoBase64 = '';

  @override
  void initState() {
    super.initState();
    _itemsRef = widget.shopRef.child('items');
  }

  @override
  void dispose() {
    _customNoteController.dispose();
    super.dispose();
  }

  Future<void> _pickCustomOrderPhoto() async {
    final String b64 = await _pickImageAsBase64(source: ImageSource.gallery);
    if (b64.isNotEmpty && mounted) {
      setState(() => _customPhotoBase64 = b64);
    }
  }

  Future<void> _deleteItem(ShopItemModel item) async {
    if (!widget.canManage) return;
    try {
      await _itemsRef.child(item.id).remove();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('${item.title} हटा दिया गया।')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('हटाने में एरर: $e'), backgroundColor: Colors.red),
        );
      }
    }
  }

  void _openAddItemSheet() {
    if (!widget.canManage) return;
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => AddItemSheet(itemsRef: _itemsRef),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.shop.name),
        actions: [
          if (widget.canManage)
            IconButton(
              tooltip: 'आइटम जोड़ें',
              onPressed: _openAddItemSheet,
              icon: const Icon(Icons.add_circle_outline_rounded),
            ),
        ],
      ),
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
                  'दुकान ID: ${widget.shop.uniqueShopId}',
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: Color(0xFF1E3A8A),
                  ),
                ),
                if (widget.shop.address.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text('पता: ${widget.shop.address}',
                      style: const TextStyle(fontSize: 13)),
                ],
                if (widget.shop.phone.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text('मोबाइल: ${widget.shop.phone}',
                      style: const TextStyle(
                          fontSize: 13, fontWeight: FontWeight.w600)),
                ],
                const SizedBox(height: 10),
                TextField(
                  controller: _customNoteController,
                  decoration: const InputDecoration(
                    labelText: 'मॉडल / मात्रा / नोट (वैकल्पिक)',
                    isDense: true,
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    OutlinedButton.icon(
                      onPressed: _pickCustomOrderPhoto,
                      icon: const Icon(Icons.add_photo_alternate_outlined,
                          size: 18),
                      label: Text(_customPhotoBase64.isNotEmpty
                          ? 'कस्टम फोटो जुड़ी'
                          : 'कस्टम फोटो चुनें'),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: ElevatedButton.icon(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: const Color(0xFF059669),
                          foregroundColor: Colors.white,
                        ),
                        onPressed: () => _sendWhatsAppOrder(
                          context: context,
                          shop: widget.shop,
                          currentUser: widget.currentUser,
                          customNote: _customNoteController.text,
                          customPhotoBase64: _customPhotoBase64,
                        ),
                        icon: const Icon(Icons.chat_rounded, size: 18),
                        label: const Text('WhatsApp ऑर्डर'),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: StreamBuilder<DatabaseEvent>(
              stream: _itemsRef.onValue,
              builder: (context, snapshot) {
                if (snapshot.hasError) {
                  return Center(
                    child: Text('आइटम लोड करने में एरर: ${snapshot.error}'),
                  );
                }

                if (snapshot.connectionState == ConnectionState.waiting) {
                  return const Center(child: CircularProgressIndicator());
                }

                List<ShopItemModel> items = [];
                final raw = snapshot.data?.snapshot.value;
                if (raw is Map) {
                  raw.forEach((key, value) {
                    if (value is Map) {
                      items.add(ShopItemModel.fromMap(key.toString(), value));
                    }
                  });
                }

                if (items.isEmpty) {
                  return Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Text('इस दुकान में अभी कोई आइटम नहीं डाला गया है।'),
                        if (widget.canManage) ...[
                          const SizedBox(height: 12),
                          ElevatedButton.icon(
                            onPressed: _openAddItemSheet,
                            icon: const Icon(Icons.add),
                            label: const Text('पहला आइटम डालें'),
                          ),
                        ],
                      ],
                    ),
                  );
                }

                return ListView.builder(
                  padding: const EdgeInsets.fromLTRB(12, 12, 12, 84),
                  itemCount: items.length,
                  itemBuilder: (context, index) {
                    final ShopItemModel item = items[index];
                    return Card(
                      margin: const EdgeInsets.only(bottom: 10),
                      color: Colors.white,
                      child: ListTile(
                        leading: ClipRRect(
                          borderRadius: BorderRadius.circular(8),
                          child: _buildBase64Thumb(
                            base64Str: item.imageBase64,
                            width: 56,
                            height: 56,
                            cacheWidth: 150,
                            fallback: Container(
                              width: 56,
                              height: 56,
                              color: const Color(0xFFE2E8F0),
                              child: const Icon(Icons.category_outlined),
                            ),
                          ),
                        ),
                        title: Text(item.title,
                            style:
                                const TextStyle(fontWeight: FontWeight.bold)),
                        subtitle: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            if (item.price.isNotEmpty)
                              Text('रेट: ${item.price}',
                                  style: const TextStyle(
                                      color: Color(0xFF059669),
                                      fontWeight: FontWeight.w700)),
                            if (item.details.isNotEmpty)
                              Text(item.details,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis),
                          ],
                        ),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            IconButton(
                              tooltip: 'फोटो के साथ WhatsApp ऑर्डर',
                              onPressed: () => _sendWhatsAppOrder(
                                context: context,
                                shop: widget.shop,
                                currentUser: widget.currentUser,
                                item: item,
                                customNote: _customNoteController.text,
                                customPhotoBase64: _customPhotoBase64,
                              ),
                              icon: const Icon(Icons.chat_rounded,
                                  color: Color(0xFF059669)),
                            ),
                            if (widget.canManage)
                              IconButton(
                                tooltip: 'आइटम डिलीट करें',
                                onPressed: () => _deleteItem(item),
                                icon: const Icon(Icons.delete_outline,
                                    color: Colors.redAccent),
                              ),
                          ],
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
      floatingActionButton: widget.canManage
          ? FloatingActionButton.extended(
              onPressed: _openAddItemSheet,
              backgroundColor: const Color(0xFF1E3A8A),
              foregroundColor: Colors.white,
              icon: const Icon(Icons.add),
              label: const Text('आइटम डालें'),
            )
          : null,
    );
  }
}

class AddItemSheet extends StatefulWidget {
  final DatabaseReference itemsRef;
  const AddItemSheet({super.key, required this.itemsRef});

  @override
  State<AddItemSheet> createState() => _AddItemSheetState();
}

class _AddItemSheetState extends State<AddItemSheet> {
  final TextEditingController _titleController = TextEditingController();
  final TextEditingController _priceController = TextEditingController();
  final TextEditingController _detailsController = TextEditingController();
  String _imageBase64 = '';
  bool _isSaving = false;

  @override
  void dispose() {
    _titleController.dispose();
    _priceController.dispose();
    _detailsController.dispose();
    super.dispose();
  }

  Future<void> _pickPhoto() async {
    try {
      final String b64 = await _pickImageAsBase64(source: ImageSource.gallery);
      if (b64.isNotEmpty && mounted) {
        setState(() => _imageBase64 = b64);
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('फोटो चुनने में एरर: $e'), backgroundColor: Colors.red),
        );
      }
    }
  }

  Future<void> _saveItem() async {
    final String title = _titleController.text.trim();
    if (title.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('कृपया आइटम का नाम लिखें।'),
          backgroundColor: Colors.red,
        ),
      );
      return;
    }

    setState(() => _isSaving = true);
    try {
      final DatabaseReference newItemRef = widget.itemsRef.push();
      final ShopItemModel newItem = ShopItemModel(
        id: newItemRef.key ?? '',
        title: title,
        price: _priceController.text.trim(),
        details: _detailsController.text.trim(),
        imageBase64: _imageBase64,
      );

      await newItemRef.set(newItem.toMap());
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('$title सेव हो गया!')),
        );
        Navigator.pop(context);
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('आइटम सेव नहीं हो सका: $e'),
            backgroundColor: Colors.red,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isSaving = false);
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
            const Text('दुकान में नया आइटम डालें',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
            const SizedBox(height: 12),
            GestureDetector(
              onTap: _pickPhoto,
              child: Container(
                height: 115,
                decoration: BoxDecoration(
                  color: const Color(0xFFF1F5F9),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: const Color(0xFFCBD5E1)),
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(14),
                  child: _buildBase64Thumb(
                    base64Str: _imageBase64,
                    width: double.infinity,
                    height: 115,
                    fallback: const Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(Icons.image_outlined,
                            size: 30, color: Color(0xFF1E3A8A)),
                        SizedBox(height: 4),
                        Text('आइटम की फोटो चुनें (Base64 सेव होगी)'),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _titleController,
              decoration: const InputDecoration(
                labelText: 'आइटम / डिज़ाइन का नाम *',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _priceController,
              decoration: const InputDecoration(
                labelText: 'रेट (जैसे: ₹45/sq.ft या ₹350)',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _detailsController,
              maxLines: 2,
              decoration: const InputDecoration(
                labelText: 'साइज / विवरण / नोट',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 14),
            ElevatedButton(
              onPressed: _isSaving ? null : _saveItem,
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFF1E3A8A),
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(vertical: 14),
              ),
              child: _isSaving
                  ? const SizedBox(
                      width: 22,
                      height: 22,
                      child: CircularProgressIndicator(
                        color: Colors.white,
                        strokeWidth: 2.5,
                      ),
                    )
                  : const Text('आइटम सेव करें',
                      style: TextStyle(fontWeight: FontWeight.bold)),
            ),
          ],
        ),
      ),
    );
  }
}

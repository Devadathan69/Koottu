import 'dart:math' as math;
import 'package:flutter/material.dart';

/// Presentation only. Uses only local matching. The result
/// must never be used as a specification, ingredient list or dietary claim.
enum ProductKind {
  mandhi,
  rice,
  cake,
  pickle,
  snack,
  meal,
  clothing,
  textile,
  bag,
  craft,
  parcel,
}

// Keep Devanagari, Tamil, Telugu, Kannada and Malayalam product names intact.
final _separators = RegExp(r'[^a-z\u0900-\u097f\u0b80-\u0d7f]+');
final _joiners = RegExp(r'[\u200b-\u200d\ufeff]');
final _bag = RegExp(
  r'\b(bags?|handbags?|backpacks?|totes?|totebags?|pouches|pouch|satchels?|lunchbags?|carrybags?|shoppingbags?|schoolbags?|sacks?)\b|ബാഗ|സഞ്ചി|പൗച്ച്|बैग|थैल|झोला|बस्ता|पाउच'
  r'|பை(?:கள|யை|யில்| |$)|பேக்(?: |$)|சாக்கு|பவுச்'
  r'|ಬ್ಯಾಗ್|ಚೀಲ|ಪೌಚ್|బ్యాగ్|బ్యాగు|సంచి|సంచు|పౌచ్',
);
final _mandhi = RegExp(
  r'\b((kuzh?[iy]?|kuli|kudhi|chicken|alfaham)?man[dt]h?([iy]|ee))\b|മന്തി|മൻതി|മൻഥി|മന്ദി|മണ്ടി|മാന്ദി|മാൻദി|മാൻഡി|मंदी|मन्दी|मंडी|मांडी|मंधी|मंडि|मन्दि'
  r'|மந்தி|மண்டி|மாந்தி|ಮಂಡಿ|ಮಾಂಡಿ|ಚಿಕನ್ ಮಂದಿ|మండి|మాండి|చికెన్ మంది',
);
final _veg = RegExp(
  r'\b(veg|vegetarian|vegan|paneer|vegetable|mushroom)\b|വെജ്|വെജിറ്റ|പനീർ|वेज|शाकाहारी|पनीर'
  r'|வெஜ்|சைவ|பனீர்|காய்கறி|ವೆಜ್|ಸಸ್ಯಾಹಾರ|ಪನೀರ್|ವೆಜಿಟೇಬಲ್|వెజ్|శాకాహార|పనీర్|కూరగాయ',
);
final _nonVeg = RegExp(r'non ?veg|அசைவ|நான் ?வெஜ்|ನಾನ್ ?ವೆಜ್|నాన్ ?వెజ్');
final _rice = RegExp(
  r'\b(bir(i?y|i)an[iy]|pulao|pulav|pilaf|kabsa|majboos|rice|neychoru|neychore)\b|ബിരിയ|ബിര്യ|നെയ്ച്ചോ|റൈസ്|बिरयानी|बिरियानी|पुलाव|चावल'
  r'|பிரியாணி|பிரியானி|புலாவ்|சாதம்|ரைஸ்|ಅನ್ನ|ಬಿರಿಯಾನಿ|ಬಿರ್ಯಾನಿ|ಪಲಾವ್|ರೈಸ್'
  r'|బిర్యానీ|బిర్యాని|బిరియానీ|బిరియాని|పులావ్|అన్నం|రైస్',
);
final _cake = RegExp(
  r'\b(cakes?|cupcakes?|pastry|pastries|brownies?|cheesecakes?|muffins?|black forest|red velvet)\b|കേക്ക്|കെയ്ക്ക|केक|पेस्ट्री'
  r'|கேக்|பேஸ்ட்ரி|ಕೇಕ್|ಪೇಸ್ಟ್ರಿ|కేక్|కేకు|పేస్ట్రీ',
);
final _pickle = RegExp(
  r'\b(pickles?|achch?aa?ru?|achaa?ru?|uppilittathu|preserves?|jams?)\b|അച്ചാ|അച്ഛാ|ഉപ്പിലിട്ട|अचार|आचार|मुरब्बा'
  r'|ஊறுகா|உப்பிலிட்ட|ಉಪ್ಪಿನಕಾಯ|పచ్చడి|ఊరగాయ|ఆవకాయ',
);
final _clothing = RegExp(
  r'\b(shirts?|tshirts?|uniforms?|kurt[ai]s?|blouses?|gowns?|dress(es)?|frocks?|garments?|skirts?|jackets?|apparel|clothing|aprons?|trousers|pants|churidar|salwar|tailor(ing)?|stitching|sewing|boutique)\b|ഷർട്ട്|ഷര്ട്ട്|വസ്ത്ര|യൂണിഫോ|കുർത|കുർട്ട|ബ്ലൗസ്|തയ്യൽ|തുന്നൽ|ശർട്ട്|कमीज़|कमीज|शर्ट|कुर्त|वर्दी|यूनिफॉर्म|ब्लाउज|पोशाक|सिलाई'
  r'|சட்டை|சீருடை|தையல்|தையற்|ஆடை|ரவிக்கை|சுடிதார்|ஏப்ரன்'
  r'|ಶರ್ಟ್|ಅಂಗಿ|ಸಮವಸ್ತ್ರ|ಹೊಲಿಗೆ|ಟೈಲರಿಂಗ್|ಉಡುಪು|ಬ್ಲೌಸ್|ಕುರ್ತಾ|ಏಪ್ರನ್'
  r'|చొక్కా|షర్ట్|యూనిఫాం|యూనిఫార్మ్|దుస్తు|కుట్టు|టైలరింగ్|జాకెట్|బ్లౌజ్|కుర్తా|ఏప్రన్',
);
final _textile = RegExp(
  r'\b(textiles?|fabric|cloths?|sarees?|saris?|kasavu|mundu|towels?|shawls?|scarves|scarf|linens?|bedsheets?|quilts?|curtains?|napkins?|handloom|blankets?|dupatta|cushions?|pillowcases?)\b|തുണി|കൈത്തറി|തോർത്ത്|മുണ്ട്|സാരി|കസവ്|ഷാൾ|വിരി|साड़ी|साडी|सारी|कपड़|कपड|कपड़|तौलिय|चादर|शॉल|बुनाई'
  r'|புடவை|சேலை|துணி|வேட்டி|கைத்தறி|போர்வை|துவாலை'
  r'|ಸೀರೆ|ಬಟ್ಟೆ|ಕೈಮಗ್ಗ|ಹೊದಿಕೆ|ಟವೆಲ್|ಚಾದರ|చీర|బట్ట|చేనేత|తువ్వాలు|దుప్పటి',
);
final _snack = RegExp(
  r'\b(snacks?|samosas?|chips|crisps|murukku|mixture|biscuits?|cutlets?|vada[i]?|pakoras?|puffs?|ladd?oo|ladd?u|sweets?|unniyappam|pazham pori|achappam|namkeen|cookies?|fries)\b|സമോസ|ചിപ്സ്|വട|മുറുക്ക്|പലഹാരം|പലഹാര|ഉണ്ണിയപ്പം|പഴംപൊരി|ലഡു|ലഡ്ഡു|സ്നാക്ക്|സ്നാക്സ്|समोस|नमकीन|चिप्स|मिठाई|लड्डू|पकौड़|स्नैक'
  r'|சமோசா|சிப்ஸ்|முறுக்கு|வடை|பலகார|சிற்றுண்டி|இனிப்பு|லட்டு'
  r'|ಸಮೋಸ|ಚಿಪ್ಸ್|ಚಕ್ಕುಲಿ|ಮುರುಕು|ಪಕೋಡ|ತಿಂಡಿ|ಸಿಹಿ|ಲಡ್ಡು'
  r'|సమోసా|చిప్స్|మురుకు|జంతిక|పకోడీ|చిరుతిం|స్వీట్లు|లడ్డు|లడ్డూ',
);
final _food = RegExp(
  r'\b(food|cater(ing)?|canteen|kitchen|meals?|lunch(es)?|dinner|breakfast|tiffin|thali|sadh?ya|curr(y|ies)|chicken|parott?a|porott?a|chapatis?|rotis?|idli|dosa|puttu|payasam|breads?|bakery|restaurant|sandwich(es)?|soups?)\b|ഊണ്|ഉച്ചഭക്ഷ|ചോറ്|പൊതിച്ചോ|സദ്യ|ലഞ്ച്|കറി|ദോശ|പുട്ട്|അപ്പം|ചിക്കൻ|കാന്റീൻ|കാറ്ററ|ഭക്ഷണ|ഭക്ഷ്യ|പൊറോട്ട|പായസം|खाना|खाने|खाद्य|भोजन|थाली|नाश्ता|इडली|डोसा|रोटी|चिकन|लंच|टिफिन|कैंटीन'
  r'|உணவ|சாப்பாடு|சோறு|சமையல்|கேட்டரிங்|கேன்டீன்|சிக்கன்|இட்லி|தோசை|பரோட்டா|பேக்கரி'
  r'|ಊಟ|ಆಹಾರ|ಅಡುಗೆ|ಉಪಾಹಾರ|ಕೇಟರಿಂಗ್|ಕ್ಯಾಂಟೀನ್|ಚಿಕನ್|ಇಡ್ಲಿ|ದೋಸೆ|ಬೇಕರಿ'
  r'|భోజన|ఆహార|వంట|క్యాటరింగ్|కేటరింగ్|క్యాంటీన్|చికెన్|ఇడ్లీ|దోసె|బేకరీ',
);
final _craft = RegExp(
  r'\b(crafts?|handicrafts?|baskets?|bamboo|wicker|coir|mats?|cane|palm leaf|handmade)\b|കുട്ട|കൊട്ട|കരകൗശല|പായ|കയർ|മുള|हस्तशिल्प|टोकरी|बाँस|बांस|चटाई'
  r'|கைவினை|கூடை|மூங்கில்|கயிறு|பாய்|ಕರಕುಶಲ|ಹಸ್ತಶಿಲ್ಪ|ಕೈಕೆಲಸ|ಬುಟ್ಟಿ|ಬಿದಿರು|ಚಾಪೆ'
  r'|హస్తకళ|చేతి ?పన|బుట్ట|వెదురు|చాప',
);

String _plain(String? input) => (input ?? '')
    .toLowerCase()
    .replaceAll(_joiners, '')
    .replaceAll(_separators, ' ')
    .trim();

ProductKind? _identify(String text) {
  if (text.isEmpty) return null;
  // Match the item being made before its intended use (lunch bag, rice
  // sack, kitchen apron) and use whole Latin words (cabbage ≠ bag).
  if (_bag.hasMatch(text)) return ProductKind.bag;
  if (_clothing.hasMatch(text)) return ProductKind.clothing;
  if (_textile.hasMatch(text)) return ProductKind.textile;
  if (_pickle.hasMatch(text)) return ProductKind.pickle;
  if (_cake.hasMatch(text)) return ProductKind.cake;
  if (_snack.hasMatch(text)) return ProductKind.snack;
  if (_mandhi.hasMatch(text)) {
    return _veg.hasMatch(text) && !_nonVeg.hasMatch(text)
        ? ProductKind.rice
        : ProductKind.mandhi;
  }
  if (_rice.hasMatch(text)) return ProductKind.rice;
  if (_food.hasMatch(text)) return ProductKind.meal;
  if (_craft.hasMatch(text)) return ProductKind.craft;
  return null;
}

ProductKind productArtKind({
  required String? product,
  String? title,
  String? unit,
  String? business,
}) {
  final item = _identify(_plain(product));
  if (item != null) return item;
  final measure = _plain(unit);
  if (_bag.hasMatch(measure)) return ProductKind.bag;
  final heading = _identify(_plain(title));
  if (heading != null) return heading;
  if (measure == 'portion' || measure == 'portions') return ProductKind.meal;
  return _identify(_plain(business)) ?? ProductKind.parcel;
}

class ProductArt extends StatelessWidget {
  final String? product, title, unit, business;
  final double size;
  const ProductArt({
    required this.product,
    this.title,
    this.unit,
    this.business,
    this.size = 64,
    super.key,
  }) : assert(size > 0);
  @override
  Widget build(BuildContext context) {
    final kind = productArtKind(
      product: product,
      title: title,
      unit: unit,
      business: business,
    );
    final background = switch (kind) {
      ProductKind.cake || ProductKind.pickle => const Color(0xffffe7db),
      ProductKind.clothing || ProductKind.meal => const Color(0xffd9eee9),
      ProductKind.textile => const Color(0xffeee4f2),
      ProductKind.craft || ProductKind.parcel => const Color(0xffe4edda),
      _ => const Color(0xffffedce),
    };
    final drawing = CustomPaint(
      painter: _ProductPainter(kind),
      isComplex: true,
    );
    return ExcludeSemantics(
      child: SizedBox.square(
        dimension: size,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(size * .24),
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [const Color(0xfffffaf1), background],
              ),
            ),
            child: kind == ProductKind.bag
                ? Image.asset(
                    'assets/bag_v2.png',
                    fit: BoxFit.cover,
                    excludeFromSemantics: true,
                    errorBuilder: (_, _, _) => drawing,
                  )
                : drawing,
          ),
        ),
      ),
    );
  }
}

class _ProductPainter extends CustomPainter {
  final ProductKind kind;
  const _ProductPainter(this.kind);
  @override
  bool shouldRepaint(_ProductPainter oldDelegate) => oldDelegate.kind != kind;
  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(size.width / 100, size.height / 100);
    final art = _Illustration(canvas);
    switch (kind) {
      case ProductKind.mandhi:
        art.rice(chicken: true);
      case ProductKind.rice:
        art.rice(chicken: false);
      case ProductKind.cake:
        art.cake();
      case ProductKind.pickle:
        art.pickle();
      case ProductKind.snack:
        art.snacks();
      case ProductKind.meal:
        art.meal();
      case ProductKind.clothing:
        art.kurta();
      case ProductKind.textile:
        art.cloth();
      case ProductKind.craft:
        art.basket();
      case ProductKind.bag:
        art.tote();
      case ProductKind.parcel:
        art.parcel();
    }
    canvas.restore();
  }
}

class _Illustration {
  final Canvas c;
  _Illustration(this.c);
  static const ink = Color(0xff254d43),
      jade = Color(0xff18725a),
      mint = Color(0xff89c69d),
      leaf = Color(0xff618f34),
      cream = Color(0xfffffaf0),
      pale = Color(0xffffdf92),
      gold = Color(0xfff4ad33),
      toast = Color(0xffb9601b),
      red = Color(0xffcf4328),
      berry = Color(0xff902e26),
      cocoa = Color(0xff683725),
      orange = Color(0xffec7b31),
      shadow = Color(0x29623826);
  final _fill = Paint();
  final _stroke = Paint()
    ..style = PaintingStyle.stroke
    ..strokeCap = StrokeCap.round
    ..strokeJoin = StrokeJoin.round;
  void draw(Path p, Color color, [Color? border, double width = 2]) {
    c.drawPath(p, _fill..color = color);
    if (border != null) line(p, border, width);
  }

  void line(Path p, Color color, [double width = 2]) {
    c.drawPath(
      p,
      _stroke
        ..color = color
        ..strokeWidth = width,
    );
  }

  void slash(
    double x,
    double y,
    double a,
    double b,
    Color color, [
    double width = 2,
  ]) => c.drawLine(
    Offset(x, y),
    Offset(a, b),
    _stroke
      ..color = color
      ..strokeWidth = width,
  );
  void disk(double x, double y, double radius, Color color) =>
      c.drawCircle(Offset(x, y), radius, _fill..color = color);
  void oval(double x, double y, double rx, double ry, Color color) =>
      c.drawOval(
        Rect.fromCenter(center: Offset(x, y), width: rx * 2, height: ry * 2),
        _fill..color = color,
      );
  void rect(
    double x,
    double y,
    double w,
    double h,
    double radius,
    Color color, [
    Color? border,
  ]) {
    final box = RRect.fromRectAndRadius(
      Rect.fromLTWH(x, y, w, h),
      Radius.circular(radius),
    );
    c.drawRRect(box, _fill..color = color);
    if (border != null) {
      c.drawRRect(
        box,
        _stroke
          ..color = border
          ..strokeWidth = 2,
      );
    }
  }

  void sprig(double x, double y, double angle) {
    c.save();
    c.translate(x, y);
    c.rotate(angle);
    draw(
      Path()
        ..moveTo(0, 1)
        ..quadraticBezierTo(-12, -10, -12, -1)
        ..quadraticBezierTo(-9, 5, 0, 1),
      jade,
    );
    draw(
      Path()
        ..moveTo(0, 0)
        ..quadraticBezierTo(-6, -9, 1, -12)
        ..quadraticBezierTo(6, -5, 0, 0),
      leaf,
    );
    draw(
      Path()
        ..moveTo(0, 0)
        ..quadraticBezierTo(6, -7, 11, -5)
        ..quadraticBezierTo(9, 2, 0, 0),
      jade,
    );
    slash(-1, 4, 0, -3, ink, 1.5);
    c.restore();
  }

  void plate() {
    oval(51, 79, 38, 8, shadow);
    oval(50, 57, 45, 26, ink);
    oval(50, 53, 45, 26, jade);
    oval(50, 52, 42, 24, cream);
    oval(50, 52, 38, 21, mint);
    oval(50, 52, 36, 19, const Color(0xffe6efcb));
  }

  void rice({required bool chicken}) {
    plate();
    oval(49, 51, 35, 19, toast);
    oval(48, 48, 34, 19, gold);
    oval(44, 45, 29, 16, pale);
    // Staggered rice grains with occasional saffron and roasted spices.
    for (int i = 0; i < 73; i++) {
      final radius = math.sqrt(i / 73), angle = i * 2.39996;
      final x = 49 + 31 * math.cos(angle) * radius,
          y = 48 + 17 * math.sin(angle) * radius;
      slash(
        x - 1.4,
        y,
        x + 1.4,
        y + math.cos(i * 4) * 2,
        [cream, orange, cream, toast, pale, cream][i % 6],
        2.2,
      );
    }
    if (chicken) {
      c.save();
      c.translate(50, 40);
      c.rotate(-.52);
      // Exposed bone and the caramelised edge of the leg.
      slash(14, 0, 34, 0, cocoa, 10);
      slash(14, 0, 34, 0, cream, 6);
      for (final y in [-3.6, 3.6]) {
        disk(34, y, 5, cocoa);
        disk(34, y, 3.4, cream);
      }
      final drumstick = Path()
        ..moveTo(21, -5)
        ..cubicTo(8, -7, 4, -20, -14, -16)
        ..cubicTo(-36, -10, -26, 17, -9, 17)
        ..cubicTo(6, 17, 9, 7, 21, 6)
        ..quadraticBezierTo(24, 0, 21, -5)
        ..close();
      draw(drumstick, berry, cocoa, 2.4);
      draw(
        Path()
          ..moveTo(19, -3)
          ..cubicTo(5, -5, 4, -18, -13, -14)
          ..cubicTo(-27, -11, -29, 10, -9, 11)
          ..quadraticBezierTo(8, 11, 19, -3),
        orange,
      );
      line(
        Path()
          ..moveTo(-21, -5)
          ..quadraticBezierTo(-17, -12, -10, -11),
        pale,
        3,
      );
      for (double x in [-14, -5, 4]) {
        line(
          Path()
            ..moveTo(x, -6)
            ..quadraticBezierTo(x - 1, -1, x + 5, 6),
          cocoa,
          2.8,
        );
      }
      c.restore();
    }
    sprig(30, 37, -.56);
    sprig(59, 55, .37);
    disk(24, 59, 6.5, berry);
    disk(23, 57, 5, red);
    disk(22, 55, 1.4, pale);
    c.save();
    c.translate(74, 53);
    c.rotate(-.6);
    draw(
      Path()
        ..moveTo(-11, 0)
        ..arcToPoint(
          const Offset(11, 0),
          radius: const Radius.circular(11),
          clockwise: false,
        )
        ..close(),
      pale,
      leaf,
      3,
    );
    for (final x in [-5.0, 0.0, 5.0]) {
      slash(0, 0, x, 7, cream, 1.5);
    }
    c.restore();
  }

  void cake() {
    oval(50, 83, 38, 6, shadow);
    oval(50, 75, 40, 10, jade);
    oval(50, 73, 39, 9, cream);
    for (final (y, filling) in [
      (66.0, cocoa),
      (58.0, pale),
      (51.0, cocoa),
      (44.0, const Color(0xfff2a68f)),
      (37.0, cocoa),
    ]) {
      draw(
        Path()
          ..moveTo(18, y - 6)
          ..lineTo(18, y + 5)
          ..cubicTo(24, y + 14, 76, y + 14, 82, y + 5)
          ..lineTo(82, y - 6)
          ..close(),
        filling,
      );
    }
    final frosting = Path()
      ..moveTo(18, 33)
      ..lineTo(18, 48)
      ..cubicTo(22, 55, 25, 51, 25, 47)
      ..cubicTo(29, 41, 29, 60, 35, 57)
      ..cubicTo(40, 56, 36, 48, 43, 47)
      ..cubicTo(51, 45, 45, 56, 53, 55)
      ..cubicTo(60, 54, 55, 46, 61, 46)
      ..cubicTo(67, 46, 62, 59, 69, 57)
      ..cubicTo(75, 55, 69, 44, 76, 43)
      ..quadraticBezierTo(82, 49, 82, 41)
      ..lineTo(82, 33)
      ..close();
    draw(frosting, cream);
    oval(50, 33, 32, 11, cream);
    oval(50, 32, 26, 7, const Color(0xffffdcc1));
    for (final x in [33.0, 64.0, 48.0]) {
      final y = x == 48 ? 33.0 : 28.0;
      line(
        Path()
          ..moveTo(x, y)
          ..quadraticBezierTo(x + 1, y - 12, x + 7, y - 14),
        ink,
        1.8,
      );
      disk(x, y, 7, berry);
      disk(x - 1, y - 1, 5.8, red);
      disk(x - 2, y - 3, 1.6, cream);
    }
    sprig(49, 22, .2);
  }

  void pickle() {
    oval(51, 85, 30, 5, shadow);
    rect(24, 25, 52, 59, 10, const Color(0xffffd898), cocoa);
    rect(27, 32, 46, 49, 8, berry);
    for (int i = 0; i < 12; i++) {
      c.save();
      c.translate(35 + (i % 3) * 14.0, 39 + (i ~/ 3) * 12.0);
      c.rotate(.6 * math.cos(i * 3.0));
      rect(-6, -4, 12, 9, 3, i.isEven ? orange : red);
      disk(-2, -1, 1.5, i % 3 == 1 ? ink : pale);
      c.restore();
    }
    rect(22, 17, 56, 13, 4, red, cocoa);
    rect(24, 18, 51, 4, 2, orange);
    for (double x = 27; x < 77; x += 6) {
      slash(x, 24, x, 28, berry, 1.6);
    }
    rect(24, 43, 52, 26, 2, cream, cocoa);
    // Hand-printed chilli mark and a streak of reflected light.
    draw(
      Path()
        ..moveTo(34, 61)
        ..quadraticBezierTo(47, 60, 54, 50)
        ..cubicTo(61, 46, 62, 56, 55, 59)
        ..quadraticBezierTo(48, 65, 34, 61),
      red,
    );
    line(
      Path()
        ..moveTo(56, 51)
        ..quadraticBezierTo(58, 46, 64, 49),
      jade,
      3,
    );
    slash(31, 36, 31, 39, cream, 3);
    slash(31, 72, 32, 76, pale, 2.8);
    sprig(72, 75, .78);
  }

  void snacks() {
    plate();
    draw(
      Path()
        ..moveTo(13, 55)
        ..quadraticBezierTo(40, 24, 85, 47)
        ..quadraticBezierTo(68, 81, 13, 55),
      leaf,
    );
    slash(14, 55, 80, 49, mint);
    for (final (x, y, angle) in [
      (56.0, 44.0, .24),
      (35.0, 48.0, -.25),
      (55.0, 60.0, -.1),
    ]) {
      c.save();
      c.translate(x, y);
      c.rotate(angle);
      draw(
        Path()
          ..moveTo(-18, 5)
          ..lineTo(-1, -23)
          ..quadraticBezierTo(1, -26, 4, -23)
          ..lineTo(20, 4)
          ..quadraticBezierTo(15, 10, -14, 9)
          ..close(),
        gold,
        toast,
        2.5,
      );
      draw(
        Path()
          ..moveTo(2, -22)
          ..lineTo(18, 4)
          ..lineTo(8, 7)
          ..close(),
        orange,
      );
      line(
        Path()
          ..moveTo(-14, 2)
          ..lineTo(-2, -17),
        pale,
        3,
      );
      disk(-2, 1, 1.6, toast);
      disk(3, -6, 1.1, toast);
      disk(-6, -4, 1.2, toast);
      c.restore();
    }
    oval(75, 52, 11, 9, cream);
    oval(75, 52, 9, 7, berry);
    oval(75, 50, 8, 5, red);
    sprig(34, 65, -.65);
  }

  void meal() {
    plate();
    oval(48, 53, 19, 12, shadow);
    oval(47, 49, 19, 13, cream);
    oval(46, 43, 13, 7, pale);
    for (final (x, y, food) in [
      (28.0, 37.0, jade),
      (49.0, 30.0, orange),
      (70.0, 37.0, red),
      (25.0, 55.0, gold),
    ]) {
      oval(x, y + 4, 12, 9, ink);
      oval(x, y, 12, 9, cream);
      oval(x, y, 10, 7, food);
      disk(x - 3, y, 2, pale);
      disk(x + 2, y - 2, 1.6, mint);
    }
    oval(68, 54, 11, 10, toast);
    oval(67, 53, 11, 10, pale);
    disk(65, 49, 2, gold);
    disk(70, 55, 2, gold);
    disk(64, 57, 1.5, gold);
    sprig(46, 54, .2);
  }

  void kurta() {
    oval(50, 84, 31, 5, shadow);
    final shirt = Path()
      ..moveTo(39, 15)
      ..lineTo(22, 21)
      ..lineTo(9, 50)
      ..lineTo(23, 57)
      ..lineTo(30, 43)
      ..lineTo(25, 81)
      ..quadraticBezierTo(50, 87, 75, 81)
      ..lineTo(70, 43)
      ..lineTo(77, 57)
      ..lineTo(91, 50)
      ..lineTo(78, 21)
      ..lineTo(61, 15)
      ..quadraticBezierTo(50, 26, 39, 15)
      ..close();
    draw(shirt, jade, ink, 2.4);
    draw(
      Path()
        ..moveTo(40, 19)
        ..lineTo(23, 24)
        ..lineTo(13, 49)
        ..lineTo(21, 53)
        ..lineTo(31, 35)
        ..lineTo(32, 60)
        ..lineTo(29, 79)
        ..lineTo(44, 81)
        ..close(),
      const Color(0xff359575),
    );
    line(
      Path()
        ..moveTo(38, 17)
        ..quadraticBezierTo(41, 33, 50, 33)
        ..quadraticBezierTo(59, 33, 62, 17),
      pale,
      3,
    );
    slash(50, 33, 50, 49, gold, 3);
    slash(14, 45, 24, 50, pale, 2.6);
    slash(76, 50, 86, 45, pale, 2.6);
    line(
      Path()
        ..moveTo(28, 74)
        ..quadraticBezierTo(50, 79, 72, 74),
      gold,
      3,
    );
    for (double x in [38, 50, 62]) {
      final y = x == 50 ? 65.0 : 57.0;
      for (double d in [-2.5, 2.5]) {
        disk(x + d, y, 2, cream);
        disk(x, y + d, 2, cream);
      }
      disk(x, y, 2, gold);
    }
  }

  void cloth() {
    oval(50, 81, 36, 5, shadow);
    for (final (x, y, fill, fold, band) in [
      (14.0, 61.0, jade, ink, mint),
      (21.0, 44.0, const Color(0xff945782), const Color(0xff653753), pale),
      (16.0, 27.0, cream, toast, gold),
    ]) {
      rect(x, y, 66, 18, 8, fill, fold);
      slash(x + 40, y + 1, x + 40, y + 16, band, 6);
      slash(x + 47, y + 1, x + 47, y + 16, band, 2);
      line(
        Path()
          ..moveTo(x + 5, y + 6)
          ..quadraticBezierTo(x + 1, y + 12, x + 9, y + 12)
          ..lineTo(x + 29, y + 12),
        fold,
        2,
      );
      for (double i in [55, 60]) {
        disk(x + i, y + 8, 1.8, band);
      }
    }
    draw(
      Path()
        ..moveTo(24, 27)
        ..lineTo(35, 19)
        ..lineTo(78, 19)
        ..quadraticBezierTo(88, 20, 80, 30)
        ..lineTo(66, 28)
        ..close(),
      pale,
    );
    slash(59, 25, 66, 20, gold, 4);
  }

  void basket() {
    oval(50, 83, 38, 6, shadow);
    final handle = Path()
      ..moveTo(24, 45)
      ..cubicTo(25, 5, 75, 5, 76, 45);
    line(handle, cocoa, 7);
    line(handle, gold, 3);
    oval(50, 43, 36, 10, cocoa);
    sprig(39, 43, -.28);
    sprig(60, 39, .26);
    final bowl = Path()
      ..moveTo(14, 43)
      ..quadraticBezierTo(50, 52, 86, 43)
      ..quadraticBezierTo(79, 80, 68, 81)
      ..quadraticBezierTo(50, 87, 32, 81)
      ..quadraticBezierTo(20, 76, 14, 43)
      ..close();
    draw(bowl, gold, cocoa, 2.4);
    c.save();
    c.clipPath(bowl);
    for (double x = 16; x < 88; x += 9) {
      slash(x, 47, 50 + (x - 50) * .5, 83, toast, 3);
    }
    for (double y = 52; y < 83; y += 10) {
      final row = Path()
        ..moveTo(15, y)
        ..quadraticBezierTo(48, y + 11, 85, y);
      line(row, toast, 7);
      line(row, pale, 3);
    }
    c.restore();
    line(
      Path()
        ..moveTo(14, 43)
        ..quadraticBezierTo(50, 53, 86, 43),
      orange,
      5,
    );
  }

  void tote() {
    line(
      Path()
        ..moveTo(34, 44)
        ..cubicTo(33, 3, 67, 3, 66, 44),
      ink,
      6,
    );
    draw(
      Path()
        ..moveTo(19, 37)
        ..lineTo(81, 37)
        ..lineTo(77, 81)
        ..lineTo(23, 81)
        ..close(),
      cream,
      ink,
      2.5,
    );
    rect(22, 69, 56, 13, 4, jade);
    rect(37, 45, 26, 19, 4, mint, ink);
  }

  void parcel() {
    oval(51, 82, 36, 6, shadow);
    final box = Path()
      ..moveTo(15, 32)
      ..lineTo(47, 17)
      ..lineTo(85, 31)
      ..lineTo(85, 69)
      ..lineTo(54, 85)
      ..lineTo(15, 71)
      ..close();
    draw(box, pale, cocoa);
    draw(
      Path()
        ..moveTo(15, 32)
        ..lineTo(54, 46)
        ..lineTo(54, 85)
        ..lineTo(15, 71)
        ..close(),
      gold,
      cocoa,
    );
    draw(
      Path()
        ..moveTo(54, 46)
        ..lineTo(85, 31)
        ..lineTo(85, 69)
        ..lineTo(54, 85)
        ..close(),
      toast,
      cocoa,
    );
    line(
      Path()
        ..moveTo(31, 27)
        ..lineTo(68, 39)
        ..lineTo(68, 76),
      jade,
      7,
    );
    line(
      Path()
        ..moveTo(69, 25)
        ..lineTo(34, 39)
        ..lineTo(34, 76),
      jade,
      7,
    );
    rect(42, 55, 9, 12, 1, cream);
    slash(44, 58, 48, 60, ink, 1.6);
    slash(44, 62, 48, 64, ink, 1.6);
    sprig(51, 30, .22);
  }
}

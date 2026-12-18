import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:koottu/shared/product_art.dart';

const products = {
  ProductKind.mandhi: [
    'Chicken MANDHI (100)',
    'Kuzhimandhi',
    'Alfaham Mandi',
    'Non-veg mandi',
    'ചിക്കൻ മന്തി',
    'കുഴിമന്തി',
    'चिकन मंडी',
    'சிக்கன் மந்தி',
    'ಅಲ್ಫಹಮ್ ಮಂಡಿ',
    'చికెన్ మండి',
    'அசைவ மந்தி',
    'ನಾನ್-ವೆಜ್ ಮಂಡಿ',
    'నాన్ వెజ్ మండి',
  ],
  ProductKind.rice: [
    'Veg mandhi',
    'Paneer Mandi',
    'Biriyani',
    'ബിരിയാണി',
    'बिरयानी',
    'சிக்கன் பிரியாணி',
    'ಚಿಕನ್ ಬಿರಿಯಾನಿ',
    'చికెన్ బిర్యానీ',
    'சைவ மந்தி',
    'ಪನೀರ್ ಮಂಡಿ',
    'వెజ్ మండి',
  ],
  ProductKind.cake: [
    'Black forest cake',
    'കേക്ക്',
    'केक',
    'கேக்',
    'ಕೇಕ್',
    'కేక్',
  ],
  ProductKind.pickle: [
    'Mango pickle',
    'അച്ചാർ',
    'अचार',
    'மாங்காய் ஊறுகாய்',
    'ಮಾವಿನ ಉಪ್ಪಿನಕಾಯಿ',
    'మామిడి పచ్చడి',
  ],
  ProductKind.snack: [
    'Banana chips',
    'ഉണ്ണിയപ്പം',
    'സമോസ',
    'चिप्स',
    'முறுக்கு',
    'ಚಕ್ಕುಲಿ',
    'సమోసా',
  ],
  ProductKind.meal: [
    'Lunch',
    'പൊതിച്ചോറ്',
    'भोजन',
    'மதிய உணவு',
    'ಮಧ್ಯಾಹ್ನದ ಊಟ',
    'మధ్యాహ్న భోజనం',
  ],
  ProductKind.clothing: [
    'School uniforms',
    'Kitchen apron',
    'ഷർട്ട്',
    'कुर्ता',
    'பள்ளி சீருடை',
    'ಶಾಲಾ ಸಮವಸ್ತ್ರ',
    'పాఠశాల యూనిఫాం',
  ],
  ProductKind.textile: ['Kasavu saree', 'സാരി', 'साड़ी', 'சேலை', 'ಸೀರೆ', 'చీర'],
  ProductKind.bag: [
    'LUNCH BAGS',
    'cloth tote',
    'rice sack',
    'ലഞ്ച് ബാഗ്',
    'लंच बैग',
    'துணிப்பைகள்',
    'ಬಟ್ಟೆ ಚೀಲ',
    'బట్ట సంచులు',
  ],
  ProductKind.craft: [
    'Cane basket',
    'കൊട്ട',
    'टोकरी',
    'மூங்கில் கூடை',
    'ಬಿದಿರಿನ ಬುಟ್ಟಿ',
    'వెదురు బుట్ట',
  ],
  ProductKind.parcel: ['Cabbage', 'baggage', 'other', ''],
};

void main() {
  test('selects art for each item across languages and common spellings', () {
    expect(products.keys.toSet(), ProductKind.values.toSet());
    for (final entry in products.entries) {
      for (final name in entry.value) {
        expect(productArtKind(product: name), entry.key, reason: name);
      }
    }
  });

  test('known products beat a previous business and unrelated order title', () {
    expect(
      productArtKind(
        product: 'Chicken mandhi',
        title: 'School bag order',
        business: 'Tailoring',
        unit: 'portions',
      ),
      ProductKind.mandhi,
    );
    expect(
      productArtKind(product: 'Rice chips', unit: 'bag', business: 'bags'),
      ProductKind.snack,
    );
  });

  test(
    'old records use available units, titles and localized business names',
    () {
      expect(
        productArtKind(product: null, unit: 'bags', title: 'Lunch'),
        ProductKind.bag,
      );
      expect(
        productArtKind(
          product: 'Special',
          title: 'Mango pickle',
          unit: 'portion',
        ),
        ProductKind.pickle,
      );
      expect(
        productArtKind(product: null, unit: 'portion', business: 'Stitching'),
        ProductKind.meal,
      );
      expect(
        productArtKind(product: null, business: 'ഭക്ഷ്യ ഉൽപ്പന്നങ്ങൾ'),
        ProductKind.meal,
      );
      expect(
        productArtKind(product: '', business: 'सिलाई'),
        ProductKind.clothing,
      );
      for (final business in ['உணவகம்', 'ಆಹಾರ ಉತ್ಪನ್ನಗಳು', 'ఆహార ఉత్పత్తులు']) {
        expect(
          productArtKind(product: null, business: business),
          ProductKind.meal,
        );
      }
      expect(productArtKind(product: null), ProductKind.parcel);
    },
  );

  Future<void> showArt(WidgetTester tester, String name, double size) async {
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Center(
          child: ProductArt(product: name, size: size),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('art stays decorative and fits compact and detail layouts', (
    tester,
  ) async {
    for (final size in [32.0, 96.0]) {
      for (final entry in products.entries) {
        await showArt(tester, entry.value.first, size);
        expect(tester.getSize(find.byType(ProductArt)), Size.square(size));
        expect(find.byType(ExcludeSemantics), findsWidgets);
        expect(find.byType(Text), findsNothing);
        if (entry.key == ProductKind.bag) {
          expect(
            find.image(const AssetImage('assets/bag_v2.png')),
            findsOneWidget,
          );
        } else {
          expect(find.byType(CustomPaint), findsOneWidget);
        }
        expect(tester.takeException(), isNull);
      }
    }
  });

  testWidgets('reused cards repaint when the product category changes', (
    tester,
  ) async {
    Future<CustomPainter> painter(String name) async {
      await showArt(tester, name, 64);
      return tester.widget<CustomPaint>(find.byType(CustomPaint)).painter!;
    }

    final first = await painter('Chicken mandhi');
    expect((await painter('മന്തി')).shouldRepaint(first), isFalse);
    expect((await painter('Cake')).shouldRepaint(first), isTrue);
  });
}

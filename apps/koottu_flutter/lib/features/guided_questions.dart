import '../core/session.dart';
import '../shared/forms.dart';

enum Business { food, bags, other }

const businessLabels = {
  Business.food: 'intakeFood',
  Business.bags: 'intakeBags',
  Business.other: 'intakeOther',
};

Business? businessDefault(Object? value) {
  final text = value?.toString().trim().toLowerCase() ?? '';
  if (text.isEmpty) return null;
  if (RegExp(
    r'food|cater|restaurant|canteen|bakery|meal|kitchen|ഭക്ഷണ|കാറ്ററ|കാന്റീൻ|കാന്റിന്|खान|खाद्य',
  ).hasMatch(text)) {
    return Business.food;
  }
  if (RegExp(
    r'\bbags?\b|stitch|tailor|sew|textile|tote|തുന്ന|ബാഗ്|बैग|सिलाई',
  ).hasMatch(text)) {
    return Business.bags;
  }
  return Business.other;
}

enum AnswerKind { text, contact, quantity, money, unit, date, time, choice }

enum AnswerField {
  title('title'),
  buyer('buyer_name'),
  contact('buyer_email'),
  product('product'),
  quantity('quantity'),
  unit('unit'),
  price('price_paise'),
  basis('price_basis'),
  priceStatus('price_status'),
  advance('advance_paise'),
  payment('payment_terms'),
  date('due'),
  delivery('delivery_method'),
  time('due_time'),
  packaging('packaging'),
  diet('dietary_notes'),
  material('material'),
  size('dimensions'),
  finish('finish'),
  specs('criteria'),
  sample('sample_required');

  final String key;
  const AnswerField(this.key);

  static AnswerField? fromKey(Object? key) =>
      values.where((field) => field.key == key).firstOrNull;
}

enum IntakeSection { buyer, items, price, delivery }

class IntakeQuestion {
  final AnswerField field;
  final String label, prompt;
  final IntakeSection section;
  final AnswerKind kind;
  final bool required, extra;
  final Set<Business> businesses;
  final Set<AnswerField> dependsOn;
  final Map<Object, String> replies;
  const IntakeQuestion(
    this.field,
    this.label,
    this.prompt,
    this.section, {
    this.kind = AnswerKind.text,
    this.required = true,
    this.extra = false,
    this.businesses = const {},
    this.dependsOn = const {},
    this.replies = const {},
  });

  bool applies(Business business) =>
      businesses.isEmpty || businesses.contains(business);

  bool ready(Json answers) =>
      dependsOn.every((field) => answers[field.key] != null);

  String message(Business business) => switch (field) {
    AnswerField.product => switch (business) {
      Business.food => 'intakeAskDish',
      Business.bags => 'intakeAskBag',
      Business.other => prompt,
    },
    AnswerField.quantity => switch (business) {
      Business.food => 'intakeAskPortions',
      Business.bags => 'intakeAskPieces',
      Business.other => prompt,
    },
    AnswerField.specs => switch (business) {
      Business.food => 'intakeAskFoodSpecs',
      _ => prompt,
    },
    _ => prompt,
  };

  Map<Object, String> quickReplies(Business business) {
    if (kind != AnswerKind.unit) return replies;
    return switch (business) {
      Business.food => {
        'pack': 'intakePack',
        'portion': 'intakePortion',
        'box': 'intakeBox',
        'kg': 'intakeKg',
      },
      Business.bags => {'piece': 'intakePiece', 'set': 'intakeSet'},
      Business.other => {
        'piece': 'intakePiece',
        'box': 'intakeBox',
        'kg': 'intakeKg',
      },
    };
  }

  bool accepts(Object? value) {
    if (value == null) return false;
    return switch (kind) {
      AnswerKind.quantity => value is int && value > 0 && value <= 10000000,
      AnswerKind.money =>
        value is int &&
            value >= (field == AnswerField.advance ? 0 : 1) &&
            value <= 1000000000000,
      AnswerKind.date => value is String && exactDate(value) == value,
      AnswerKind.time => value is String && exactTime(value) == value,
      AnswerKind.choice => replies.containsKey(value),
      AnswerKind.contact =>
        value is String && normalizeBuyerContact(value) == value,
      _ =>
        value is String && value.trim().isNotEmpty && value.runes.length <= 600,
    };
  }

  Object? direct(String input, {required bool mayBeCompound}) {
    final value = normalizeDigits(input.trim());
    final lower = value.toLowerCase();
    final result = switch (kind) {
      AnswerKind.quantity =>
        RegExp(
              r'^(?:[0-9]+|[0-9]{1,3}(?:,[0-9]{2})*,[0-9]{3})$',
            ).hasMatch(value)
            ? int.tryParse(value.replaceAll(',', ''))
            : null,
      AnswerKind.money =>
        field == AnswerField.advance && noAdvance.contains(lower)
            ? 0
            : parsePaise(
                value
                    .replaceFirst(
                      RegExp(r'^(?:INR|Rs\.?)\s*', caseSensitive: false),
                      '',
                    )
                    .replaceFirst(
                      RegExp(
                        r'\s*(?:rupees?|രൂപ|रुपये)$',
                        caseSensitive: false,
                      ),
                      '',
                    ),
              ),
      AnswerKind.date => exactDate(value),
      AnswerKind.time => exactTime(value),
      AnswerKind.choice =>
        (choiceWords[field] ?? {}).entries
            .where((entry) => entry.value.contains(lower))
            .firstOrNull
            ?.key,
      AnswerKind.contact => normalizeBuyerContact(input),
      AnswerKind.unit =>
        mayBeCompound || uncertainUnit.hasMatch(value)
            ? null
            : normalizeUnit(value),
      _ => mayBeCompound && field != AnswerField.title ? null : input.trim(),
    };
    return accepts(result) ? result : null;
  }
}

const questions = [
  IntakeQuestion(
    AnswerField.title,
    'orderTitle',
    'intakeAskTitle',
    IntakeSection.items,
  ),
  IntakeQuestion(
    AnswerField.product,
    'product',
    'intakeAskProduct',
    IntakeSection.items,
  ),
  IntakeQuestion(
    AnswerField.quantity,
    'quantity',
    'intakeAskQuantity',
    IntakeSection.items,
    kind: AnswerKind.quantity,
  ),
  IntakeQuestion(
    AnswerField.unit,
    'unit',
    'intakeAskUnit',
    IntakeSection.items,
    kind: AnswerKind.unit,
    dependsOn: {AnswerField.quantity},
  ),
  IntakeQuestion(
    AnswerField.price,
    'intakePrice',
    'intakeAskPrice',
    IntakeSection.price,
    kind: AnswerKind.money,
  ),
  IntakeQuestion(
    AnswerField.basis,
    'intakeBasis',
    'intakeAskBasis',
    IntakeSection.price,
    kind: AnswerKind.choice,
    dependsOn: {AnswerField.price},
    replies: {'unit': 'intakePerUnit', 'total': 'intakeOrderTotal'},
  ),
  IntakeQuestion(
    AnswerField.priceStatus,
    'intakePriceStatus',
    'intakeAskPriceStatus',
    IntakeSection.price,
    kind: AnswerKind.choice,
    dependsOn: {AnswerField.price},
    replies: {'quoted': 'intakeQuoted', 'agreed': 'intakeAgreed'},
  ),
  IntakeQuestion(
    AnswerField.date,
    'due',
    'intakeAskDue',
    IntakeSection.delivery,
    kind: AnswerKind.date,
  ),
  IntakeQuestion(
    AnswerField.delivery,
    'intakeDeliveryMethod',
    'intakeAskDelivery',
    IntakeSection.delivery,
    kind: AnswerKind.choice,
    required: false,
    replies: {'delivery': 'intakeDeliver', 'pickup': 'intakePickup'},
  ),
  IntakeQuestion(
    AnswerField.time,
    'intakeTime',
    'intakeAskTime',
    IntakeSection.delivery,
    kind: AnswerKind.time,
    required: false,
    businesses: {Business.food},
    dependsOn: {AnswerField.date},
  ),
  IntakeQuestion(
    AnswerField.buyer,
    'buyerName',
    'intakeAskBuyer',
    IntakeSection.buyer,
  ),
  IntakeQuestion(
    AnswerField.contact,
    'intakeContact',
    'intakeAskContact',
    IntakeSection.buyer,
    kind: AnswerKind.contact,
  ),
  IntakeQuestion(
    AnswerField.advance,
    'offeredAdvance',
    'intakeAskAdvance',
    IntakeSection.price,
    kind: AnswerKind.money,
    required: false,
    replies: {0: 'intakeNoAdvance'},
  ),
  IntakeQuestion(
    AnswerField.payment,
    'terms',
    'intakeAskTerms',
    IntakeSection.price,
  ),
  IntakeQuestion(
    AnswerField.material,
    'material',
    'intakeAskMaterial',
    IntakeSection.items,
    businesses: {Business.bags},
    dependsOn: {AnswerField.product},
  ),
  IntakeQuestion(
    AnswerField.size,
    'dimensions',
    'intakeAskSize',
    IntakeSection.items,
    businesses: {Business.bags},
    dependsOn: {AnswerField.product},
  ),
  IntakeQuestion(
    AnswerField.finish,
    'finish',
    'intakeAskFinish',
    IntakeSection.items,
    businesses: {Business.bags},
    dependsOn: {AnswerField.product},
  ),
  sampleQuestion,
  IntakeQuestion(
    AnswerField.specs,
    'criteria',
    'intakeAskSpecs',
    IntakeSection.items,
    dependsOn: {AnswerField.product},
  ),
  IntakeQuestion(
    AnswerField.packaging,
    'intakePackaging',
    'intakeAskPackaging',
    IntakeSection.items,
    required: false,
    extra: true,
    businesses: {Business.food},
    dependsOn: {AnswerField.product},
  ),
  IntakeQuestion(
    AnswerField.diet,
    'intakeDiet',
    'intakeAskDiet',
    IntakeSection.items,
    required: false,
    extra: true,
    businesses: {Business.food},
    dependsOn: {AnswerField.product},
  ),
];

const sampleQuestion = IntakeQuestion(
  AnswerField.sample,
  'sampleRequired',
  'intakeAskSample',
  IntakeSection.items,
  kind: AnswerKind.choice,
  businesses: {Business.bags},
  replies: {true: 'yes', false: 'no'},
);
const optionalSample = IntakeQuestion(
  AnswerField.sample,
  'sampleRequired',
  'intakeAskSample',
  IntakeSection.items,
  kind: AnswerKind.choice,
  required: false,
  extra: true,
  replies: {true: 'yes', false: 'no'},
);

final questionByField = {for (final q in questions) q.field: q};
final compoundReply = RegExp(
  r'[;\n]|₹\s*\d|\b(?:rs\.?|inr)\s*\d|'
  r'\d\s*(?:packs?|packets?|portions?|servings?|plates?|meals?|pieces?|pcs|(?:cloth\s+)?bags?|box(?:es)?|sets?|kg|kilograms?)\b|'
  r'\d\s*(?:പാക്ക്|പാക്കറ്റ്|പാക്കുകൾ|പീസ്|പോർഷൻ|പ്ലേറ്റ്|പൊതിച്ചോറ്|ഊണ്|ബാഗ്|ബാഗുകൾ|എണ്ണം|(?:തുണി\s*)?സഞ്ചി|കിലോ|ബോക്സ്|സെറ്റ്|पैक|प्लेट|पीस|बैग|किलो|बॉक्स)|'
  r'\d\s*(?:rupees?|രൂപ|रुपये)|(?:ഒന്നിന്|ഓരോന്നിനും|പ്രതി)\s*\d|'
  r'\b(?:advance|total|pickup|delivery|buyer|material|size|finish|sample|packaging|allerg\w*)\s*[:=]|'
  r'\b(?:advance|delivery|total)\s*\d|\b\d{4}-\d{2}-\d{2}\b|\b\d{1,2}:\d{2}\b',
  caseSensitive: false,
);
final bagDetails = RegExp(
  r'\b(?:cotton|jute|canvas|polyester|zip(?:per)?|print(?:ed|ing)?|logo)\b|പരുത്തി|കോട്ടൺ|സിപ്പ്|ലോഗോ',
  caseSensitive: false,
);
final foodDetails = RegExp(
  r'\b(?:packag\w*|sealed|allerg\w*|dietary|gluten|peanuts?|vegetarian)\b|അലർജി|പാക്കിംഗ്',
  caseSensitive: false,
);
final uncertainUnit = RegExp(
  r'[/,;]|\b(?:or|maybe|unknown)\b|അല്ലെങ്കിൽ|അറിയില്ല|या',
  caseSensitive: false,
);
const noAdvance = {
  'no advance',
  'zero advance',
  'advance illa',
  'അഡ്വാൻസ് ഇല്ല',
  'മുൻകൂർ ഇല്ല',
  'कोई अग्रिम नहीं',
};
const choiceWords = {
  AnswerField.basis: {
    'unit': {
      'unit',
      'per unit',
      'each',
      'per pack',
      'ഒന്നിന്',
      'ഓരോന്നിനും',
      'प्रति इकाई',
    },
    'total': {'total', 'order total', 'മൊത്തം', 'ആകെ', 'कुल'},
  },
  AnswerField.priceStatus: {
    'agreed': {'agreed', 'accepted', 'സമ്മതിച്ചത്', 'तय'},
    'quoted': {'quoted', 'estimate', 'നിർദ്ദേശിച്ചത്', 'प्रस्तावित'},
  },
  AnswerField.delivery: {
    'delivery': {'delivery', 'deliver', 'ഡെലിവറി', 'डिलीवरी'},
    'pickup': {'pickup', 'pick up', 'collection', 'പിക്കപ്പ്', 'पिकअप'},
  },
  AnswerField.sample: {
    true: {'yes', 'required', 'sample required', 'അതെ', 'വേണം', 'हाँ'},
    false: {
      'no',
      'not required',
      'no sample required',
      'ഇല്ല',
      'വേണ്ട',
      'नहीं',
    },
  },
};

String normalizeUnit(String value) => switch (value.toLowerCase()) {
  'pack' ||
  'packs' ||
  'packet' ||
  'packets' ||
  'പാക്ക്' ||
  'പാക്കറ്റ്' ||
  'പാക്കുകൾ' ||
  'पैक' => 'pack',
  'portion' ||
  'portions' ||
  'serving' ||
  'servings' ||
  'plate' ||
  'plates' ||
  'meal' ||
  'meals' ||
  'പോർഷൻ' ||
  'പ്ലേറ്റ്' ||
  'ഊണ്' ||
  'പൊതിച്ചോറ്' ||
  'प्लेट' => 'portion',
  'piece' ||
  'pieces' ||
  'pcs' ||
  'bag' ||
  'bags' ||
  'പീസ്' ||
  'എണ്ണം' ||
  'കഷണം' ||
  'ബാഗ്' ||
  'ബാഗുകൾ' ||
  'തുണിസഞ്ചി' ||
  'സഞ്ചി' ||
  'बैग' ||
  'पीस' => 'piece',
  'box' || 'boxes' || 'ബോക്സ്' || 'बॉक्स' => 'box',
  'kg' || 'kilogram' || 'kilograms' || 'കിലോ' || 'किलो' => 'kg',
  'set' || 'sets' || 'സെറ്റ്' => 'set',
  _ => value,
};

String? exactDate(String value) {
  final iso = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$').firstMatch(value);
  final local = RegExp(r'^(\d{1,2})/(\d{1,2})/(\d{4})$').firstMatch(value);
  if (iso == null && local == null) return null;
  final year = int.parse(iso?[1] ?? local![3]!);
  final month = int.parse(iso?[2] ?? local![2]!);
  final day = int.parse(iso?[3] ?? local![1]!);
  final date = DateTime(year, month, day);
  if (year < 1 || date.year != year || date.month != month || date.day != day) {
    return null;
  }
  return date.toIso8601String().split('T').first;
}

String? exactTime(String value) {
  final match = RegExp(
    r'^(\d{1,2}):(\d{2})(?:\s*([ap]m))?$',
    caseSensitive: false,
  ).firstMatch(value);
  if (match == null) return null;
  var hour = int.parse(match[1]!);
  if (match[3] != null) {
    if (hour < 1 || hour > 12) return null;
    hour = hour % 12 + (match[3]!.toLowerCase() == 'pm' ? 12 : 0);
  }
  if (hour > 23 || int.parse(match[2]!) > 59) return null;
  return "${hour.toString().padLeft(2, '0')}:${match[2]}";
}

class GuidedDraft {
  static const version = 1;
  Business? business;
  final Json answers;
  final Set<String> skipped;
  final Json ambiguities;
  final Json unfinished;
  final List<Json> turns, corrections;
  String composer;
  Object? composerChoice;
  String? editing;
  bool reviewing;

  GuidedDraft.fromJson(Json saved)
    : business = Business.values
          .where((b) => b.name == saved['business'])
          .firstOrNull,
      answers = Map<String, dynamic>.from(saved['answers'] as Map? ?? {}),
      skipped = Set<String>.from(saved['skipped'] as List? ?? []),
      ambiguities = Map<String, dynamic>.from(
        saved['ambiguities'] as Map? ?? {},
      ),
      unfinished = Map<String, dynamic>.from(saved['unfinished'] as Map? ?? {}),
      turns = (saved['turns'] as List? ?? [])
          .map((item) => Map<String, dynamic>.from(item))
          .toList(),
      corrections = (saved['corrections'] as List? ?? [])
          .map((item) => Map<String, dynamic>.from(item))
          .toList(),
      composer = saved['composer'] as String? ?? '',
      composerChoice = saved['composer_choice'],
      editing = saved['editing'] as String?,
      reviewing = saved['reviewing'] == true;

  Json toJson() => {
    'version': version,
    'business': business?.name,
    'answers': answers,
    'skipped': skipped.toList(),
    'ambiguities': ambiguities,
    if (unfinished.isNotEmpty) 'unfinished': unfinished,
    'turns': turns,
    'corrections': corrections,
    'composer': composer,
    'composer_choice': composerChoice,
    'editing': editing,
    'reviewing': reviewing,
  };

  Iterable<IntakeQuestion> get applicable => [
    for (final q in questions)
      if (business != null && q.applies(business!))
        q
      else if (business != null && q.field == AnswerField.sample)
        optionalSample,
  ];

  IntakeQuestion? definition(AnswerField? field) =>
      applicable.where((q) => q.field == field).firstOrNull;

  bool answered(IntakeQuestion q) => q.accepts(answers[q.field.key]);

  IntakeQuestion? get nextQuestion => applicable
      .where(
        (q) =>
            q.ready(answers) &&
            !answered(q) &&
            (!q.extra || ambiguities.containsKey(q.field.key)) &&
            (q.required || !skipped.contains(q.field.key)),
      )
      .firstOrNull;

  IntakeQuestion? get missingRequired =>
      applicable.where((q) => q.required && !answered(q)).firstOrNull;

  bool get canReview =>
      business != null && missingRequired == null && corrections.isEmpty;

  String get source => turns
      .where((turn) => turn['reply'] != null)
      .map((turn) => turn['reply'])
      .join('\n');

  BigInt? get total {
    final price = answers[AnswerField.price.key],
        qty = answers[AnswerField.quantity.key];
    if (price is! int || qty is! int) return null;
    return switch (answers[AnswerField.basis.key]) {
      'unit' => BigInt.from(price) * BigInt.from(qty),
      'total' => BigInt.from(price),
      _ => null,
    };
  }

  int? get unitPrice {
    final price = answers[AnswerField.price.key],
        qty = answers[AnswerField.quantity.key];
    if (price is! int || qty is! int || qty < 1) return null;
    return switch (answers[AnswerField.basis.key]) {
      'unit' => price,
      'total' when price % qty == 0 && price >= qty => price ~/ qty,
      _ => null,
    };
  }

  String? get priceError {
    if (total == null) return null;
    if (unitPrice == null) return 'intake_total_precision';
    if (total! > BigInt.parse('9223372036854775807')) {
      return 'amount_out_of_range';
    }
    return null;
  }

  Set<AnswerField> staleDetails(
    Business next, {
    bool productChanged = false,
  }) => {
    for (final q in applicable)
      if (answered(q) &&
          ((!q.applies(next)) ||
              ((productChanged || next != business) &&
                  q.field == AnswerField.specs) ||
              productChanged &&
                  (q.businesses.isNotEmpty || q.field == AnswerField.sample)))
        q.field,
  };

  void changeBusiness(Business next, Set<AnswerField> cleared) {
    for (final field in cleared) {
      answers.remove(field.key);
    }
    business = next;
    skipped.removeWhere(
      (key) =>
          !applicable.any((q) => q.field.key == key && !q.required) ||
          cleared.any((f) => f.key == key),
    );
    ambiguities.clear();
    corrections.clear();
    editing = null;
  }

  // Extra notes use the existing free-text specification fields.
  String get criteria => [
    if (answers['criteria'] != null) answers['criteria'],
    if (answers['delivery_method'] != null)
      "Fulfillment: ${answers['delivery_method']}",
    if (answers['due_time'] != null) "Time: ${answers['due_time']}",
    if (answers['dietary_notes'] != null)
      "Buyer dietary notes: ${answers['dietary_notes']}",
  ].join('\n');

  Json forManual() => {
    for (final key in [
      'buyer_name',
      'buyer_email',
      'product',
      'quantity',
      'unit',
      'due',
      'advance_paise',
      'material',
      'dimensions',
      'sample_required',
      'payment_terms',
    ])
      if (answers[key] != null) key: answers[key],
    if (unitPrice != null) 'unit_price_paise': unitPrice,
    if (criteria.isNotEmpty) 'criteria': criteria,
    if (answers['finish'] != null || answers['packaging'] != null)
      'finish': answers['finish'] ?? answers['packaging'],
  };
}

String exactMoney(BigInt paise) {
  final whole = (paise ~/ BigInt.from(100)).toString();
  final fraction = (paise % BigInt.from(100)).toInt();
  if (whole.length <= 3) {
    return '₹$whole${fraction == 0 ? '' : '.${fraction.toString().padLeft(2, '0')}'}';
  }
  final tail = whole.substring(whole.length - 3);
  final head = whole
      .substring(0, whole.length - 3)
      .replaceAllMapped(RegExp(r'(\d)(?=(\d{2})+$)'), (m) => '${m[1]},');
  return '₹$head,$tail${fraction == 0 ? '' : '.${fraction.toString().padLeft(2, '0')}'}';
}

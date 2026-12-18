"""Conservative, language-independent matching for mixed-script order replies."""

import re
from decimal import Decimal


INTEGER = r"(?:[0-9]{1,3}(?:,[0-9]{2})*,[0-9]{3}|[0-9]+)"
AMOUNT = rf"{INTEGER}(?:\.[0-9]{{1,2}})?"
NUMBER_END = r"(?![0-9]|[.,][0-9])"
ABBREVIATION = r"(?:Rs|ரூ|ರೂ|రూ)\.?"
CURRENCY = rf"(?:(?:₹|INR|{ABBREVIATION})\s*)"
CURRENCY_WORD = (
    rf"(?:rupees?|രൂപ|रुपये|रुपया|ரூபாய்(?:கள்)?|ரூபா|ರೂಪಾಯಿ(?:ಗಳು)?|రూపాయ(?:లు|ి)|{ABBREVIATION})"
)

# Match complete words. Python's \w does not include combining vowel signs.
END = r"(?=$|[\s.,;:!?/()\[\]₹\-])"
UNITS = {
    "set": (
        r"sets?|സെറ്റ്|സെറ്റുകൾ|सेट|தொகுப்பு(?:கள்)?|செட்(?:டுகள்|கள்)?|"
        r"ಸೆಟ್(?:\u200c?ಗಳು)?|ಸಮೂಹ(?:ಗಳು)?|సెట్(?:లు)?|సెట్టు|సెట్లు"
    ),
    "pack": (
        r"packs?|packets?|പാക്ക്|പാക്കുകൾ|പാക്കറ്റ്|पैक|पैकेट|"
        r"பொட்டல(?:ம்|ங்கள்)|பாக்கெட்(?:டுகள்|கள்)?|பேக்(?:குகள்)?|"
        r"ಪೊಟ್ಟಣ(?:ಗಳು)?|ಪ್ಯಾಕೆಟ್(?:\u200c?ಗಳು)?|ಪ್ಯಾಕ್(?:\u200c?ಗಳು)?|"
        r"పొట్ల(?:ం|ాలు)|ప్యాకెట్లు|ప్యాకెట్(?:లు)?|ప్యాక్(?:లు)?"
    ),
    "portion": (
        r"portions?|servings?|plates?|meals?|പോർഷൻ|പോർഷനുകൾ|പ്ലേറ്റ്|പൊതിച്ചോറ്|ഊണ്|प्लेट|हिस्स[ेा]|"
        r"தட்டு(?:கள்)?|பிளேட்(?:டுகள்|கள்)?|பரிமாறல்(?:கள்)?|பங்கு(?:கள்)?|"
        r"(?:(?:பேருக்கான|நபருக்கான)\s+)?உணவு(?:கள்)?|"
        r"ತಟ್ಟೆ(?:ಗಳು)?|ಪ್ಲೇಟ್(?:\u200c?ಗಳು)?|ಊಟ(?:ಗಳು)?|ಭಾಗ(?:ಗಳು)?|(?:ಒಬ್ಬರ\s+)?ಪಾಲು(?:ಗಳು)?|"
        r"ప్లేట్లు|ప్లేటు|ప్లేట్(?:లు)?|పళ్లెం|పళ్ళెం|పళ్లేలు|భోజన(?:ం|ాలు)|భాగ(?:ం|ాలు)|పోర్షన్|పోర్షన్లు"
    ),
    "piece": (
        r"pieces?|pcs|(?:cloth\s+)?bags?|കഷണം|പീസ്|ബാഗ്|ബാഗുകൾ|എണ്ണം|"
        r"(?:തുണി\s*)?സഞ്ചി(?:കൾ)?|पीस|बैग|नग|"
        r"(?:துணி(?:ப்)?\s*)?பை(?:கள்)?|எண்ணிக்கை|பீஸ்(?:கள்)?|துண்டு(?:கள்)?|"
        r"(?:ಬಟ್ಟೆ\s*)?ಚೀಲ(?:ಗಳು)?|ಬ್ಯಾಗ್(?:\u200c?ಗಳು)?|ಪೀಸ್(?:\u200c?ಗಳು)?|ತುಂಡು(?:ಗಳು)?|"
        r"(?:గుడ్డ\s*)?సంచ(?:ి|ులు)|బ్యాగ్(?:లు)?|పీసు(?:లు)?|పీస్|ముక్క(?:లు)?"
    ),
    "box": (
        r"box(?:es)?|ബോക്സ്|ബോക്സുകൾ|बॉक्स|डिब्ब[ाे]|பெட்டி(?:கள்)?|பாக்ஸ்|"
        r"ಡಬ್ಬಿ(?:ಗಳು)?|ಪೆಟ್ಟಿಗೆ(?:ಗಳು)?|ಬಾಕ್ಸ್|పెట్టె(?:లు)?|డబ్బా(?:లు)?|బాక్స్"
    ),
    "kg": (
        r"kg|kilograms?|കിലോ|किलो|கிலோ(?:கிராம்|க்கள்)?|கி\.?\s*கி\.?|"
        r"ಕಿಲೋ(?:ಗ್ರಾಂ|ಗಳು)?|ಕೆಜಿ|కిలో(?:లు|గ్రాము(?:లు)?)?|కేజీ"
    ),
}
UNIT_WORD = "|".join(UNITS.values())
COUNT = rf"(?<![0-9./,+₹-])({INTEGER})\s*({UNIT_WORD}){END}"
PER_ITEM = (
    r"(?:ഒന്നിന്|ഓരോന്നിനും|പ്രതി|प्रति इकाई|ஒன்றுக்கு|ஒன்றிற்கு|ஒவ்வொன்றும்|தலா|ஓர் அலகுக்கு|ஒரு அலகுக்கு|"
    r"ಒಂದಕ್ಕೆ|ಪ್ರತಿಯೊಂದಕ್ಕೆ|ಪ್ರತಿ ಘಟಕಕ್ಕೆ|ಪ್ರತಿ|ತಲಾ|ఒక్కొక్కటి|ఒక్కొక్కటికి|ఒక్కోటి|"
    r"ఒక్కో యూనిట్\u200c?కు|ఒక్కో|ఒక్కింటికి|ప్రతి)"
)
# Explicit per-unit constructions in spoken orders often inflect the unit
# ("ತಟ್ಟೆಗೆ", "தட்டுக்கு", "ప్లేట్‌కు"), unlike a standalone quantity.
PER_NAMED_UNIT = (
    r"(?:(?:ஒரு|ஒவ்வொரு)\s+(?:தட்டுக்கு|பிளேட்டுக்கு|பைக்கு|பெட்டிக்கு|கிலோவுக்கு|பாக்கெட்டுக்கு)|"
    r"ಪ್ರತಿ\s+(?:ತಟ್ಟೆ(?:ಗೆ)?|ಪ್ಲೇಟ್(?:\u200c?ಗೆ)?|ಚೀಲ(?:ಕ್ಕೆ)?|ಪ್ಯಾಕೆಟ್(?:\u200c?ಗೆ)?|ಡಬ್ಬಿ(?:ಗೆ)?|ಕಿಲೋ(?:ಗೆ)?)|"
    r"(?:ప్రతి|ఒక్కో)\s+(?:ప్లేట్|సంచి|ప్యాకెట్|పెట్టె|కిలో)(?:\u200c?(?:కు|కి))?)"
)
RATE = (
    rf"(?<![0-9.])(?<![0-9],)(?P<after>{CURRENCY}?{AMOUNT}){NUMBER_END}\s*(?:{CURRENCY_WORD}\s*)?"
    rf"(?:each\b|(?:per\s+|/\s*)(?:{UNIT_WORD}|unit){END}|"
    rf"(?:{PER_ITEM}|വീതം|प्रति|வீதம்|ದಂತೆ|చొప్పున){END})"
    rf"|(?:{PER_NAMED_UNIT}|{PER_ITEM})\s*[:=]?\s*(?P<before>{CURRENCY}?{AMOUNT}){NUMBER_END}"
    rf"(?!\s*(?:{UNIT_WORD}){END})"
    rf"(?:\s*{CURRENCY_WORD})?"
)
TOTAL = (
    r"(?:\btotal\b|മൊത്തം|ആകെ|कुल|மொத்தம்|ஒட்டுமொத்தம்|மொத்த விலை|"
    r"ಒಟ್ಟು(?: ಬೆಲೆ| ಮೊತ್ತ)?|మొత్తం(?: ధర| ఆర్డర్\u200c?కు)?)"
)
ADVANCE = r"(?:\badvance\b|അഡ്വാൻസ്|മുൻകൂർ|अग्रिम|முன்பணம்|அட்வான்ஸ்|ಮುಂಗಡ|అడ్వాన్స్|ముందస్తు చెల్లింపు)"
NO_ADVANCE = (
    "no advance", "zero advance", "അഡ്വാൻസ് ഇല്ല", "മുൻകൂർ ഇല്ല", "advance illa",
    "कोई अग्रिम नहीं", "முன்பணம் இல்லை", "அட்வான்ஸ் இல்லை", "ಮುಂಗಡ ಇಲ್ಲ", "ಮುಂಗಡವಿಲ್ಲ",
    "అడ్వాన్స్ లేదు", "ముందస్తు చెల్లింపు లేదు",
)
ZERO_ADVANCE = re.compile(
    r"(?<!\w)(?:" + "|".join(map(re.escape, NO_ADVANCE)) + r")(?!\w)", re.I
)
UNCERTAIN = (
    r"\b(?:or|maybe|unknown)\b|അല്ലെങ്കിൽ|അറിയില്ല|(?:^|\s)या(?:\s|$)|"
    r"அல்லது|தெரியாது|தெரியவில்லை|ஒருவேளை|ಅಥವಾ|ಗೊತ್ತಿಲ್ಲ|ಬಹುಶಃ|లేదా|తెలియదు|బహుశా"
)
NEGATED = re.compile(
    rf"\b(?:not|no|never|don't|maybe|either|around|about)\b|വേണ്ട|അല്ല|ഇല്ല|नहीं|(?:^|\s)मत{END}|{UNCERTAIN}|"
    r"வேண்டாம்|அல்ல|இல்லை|சுமார்|முதல்|ಬೇಡ|ಅಲ್ಲ|ಇಲ್ಲ|ಸುಮಾರು|ರಿಂದ|"
    r"వద్దు|కాదు|లేదు|సుమారు|నుంచి|నుండి",
    re.I,
)

# A range, negative sign, partial decimal, date or time must not turn into a
# count or a per-unit price just because the last digits precede a unit.
INVALID_PREFIX = re.compile(r"(?:[-+–—−/]\s*|\d\s*(?::|\bto\b)\s*|[0-9.]|\d,)$", re.I)
COUNT_CURRENCY = re.compile(rf"(?:₹|\bINR|\b{ABBREVIATION})\s*$", re.I)
RANGE_END = re.compile(rf"\s*(?:[-–—−]|\bto\b)\s*{CURRENCY}?[0-9]", re.I)


def supported_number(text, start, end, field):
    prefix = text[:start]
    if INVALID_PREFIX.search(prefix) or RANGE_END.match(text[end:]):
        return False
    if field == "quantity" and COUNT_CURRENCY.search(prefix):
        return False
    return re.match(NUMBER_END, text[end:]) is not None


def amount(text):
    text = re.sub("^" + CURRENCY, "", text.strip(), flags=re.I)
    text = re.sub(rf"\s*{CURRENCY_WORD}$", "", text, flags=re.I)
    if re.fullmatch(AMOUNT, text) and len(text) <= 20:
        return int(Decimal(text.replace(",", "")) * 100)
    return None

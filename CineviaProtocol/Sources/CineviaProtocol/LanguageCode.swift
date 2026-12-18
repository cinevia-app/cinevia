// Language codes per the rule in openapi.yaml (info, "Language codes"): output is ISO 639-2/B
// (three lowercase letters as in Matroska); ISO 639-1, ISO 639-2/T and BCP 47 tags are accepted
// too; the server maps every input to the B form.

/// Normalizing and comparing language codes. Standard library only (also runs on Linux without Foundation).
public enum LanguageCode {
    /// Undetermined (`und`), multiple (`mul`), no linguistic content (`zxx`), uncoded (`mis`). // language-check: german-data
    public static let special: Set<String> = ["und", "mul", "zxx", "mis"] // language-check: german-data

    /// ISO 639-1 -> ISO 639-2/B (all 182 two-letter codes).
    public static let fromTwoLetters: [String: String] = [
        "aa": "aar", "ab": "abk", "ae": "ave", "af": "afr", "ak": "aka", "am": "amh", "an": "arg", "ar": "ara",
        "as": "asm", "av": "ava", "ay": "aym", "az": "aze", "ba": "bak", "be": "bel", "bg": "bul", "bi": "bis",
        "bm": "bam", "bn": "ben", "bo": "tib", "br": "bre", "bs": "bos", "ca": "cat", "ce": "che", "ch": "cha",
        "co": "cos", "cr": "cre", "cs": "cze", "cu": "chu", "cv": "chv", "cy": "wel", "da": "dan", "de": "ger",
        "dv": "div", "dz": "dzo", "ee": "ewe", "el": "gre", "en": "eng", "eo": "epo", "es": "spa", "et": "est",
        "eu": "baq", "fa": "per", "ff": "ful", "fi": "fin", "fj": "fij", "fo": "fao", "fr": "fre", "fy": "fry",
        "ga": "gle", "gd": "gla", "gl": "glg", "gn": "grn", "gu": "guj", "gv": "glv", "ha": "hau", "he": "heb",
        "hi": "hin", "ho": "hmo", "hr": "hrv", "ht": "hat", "hu": "hun", "hy": "arm", "hz": "her", "ia": "ina",
        "id": "ind", "ie": "ile", "ig": "ibo", "ii": "iii", "ik": "ipk", "io": "ido", "is": "ice", "it": "ita",
        "iu": "iku", "ja": "jpn", "jv": "jav", "ka": "geo", "kg": "kon", "ki": "kik", "kj": "kua", "kk": "kaz", // language-check: german-data
        "kl": "kal", "km": "khm", "kn": "kan", "ko": "kor", "kr": "kau", "ks": "kas", "ku": "kur", "kv": "kom",
        "kw": "cor", "ky": "kir", "la": "lat", "lb": "ltz", "lg": "lug", "li": "lim", "ln": "lin", "lo": "lao",
        "lt": "lit", "lu": "lub", "lv": "lav", "mg": "mlg", "mh": "mah", "mi": "mao", "mk": "mac", "ml": "mal",
        "mn": "mon", "mr": "mar", "ms": "may", "mt": "mlt", "my": "bur", "na": "nau", "nb": "nob", "nd": "nde",
        "ne": "nep", "ng": "ndo", "nl": "dut", "nn": "nno", "no": "nor", "nr": "nbl", "nv": "nav", "ny": "nya",
        "oc": "oci", "oj": "oji", "om": "orm", "or": "ori", "os": "oss", "pa": "pan", "pi": "pli", "pl": "pol",
        "ps": "pus", "pt": "por", "qu": "que", "rm": "roh", "rn": "run", "ro": "rum", "ru": "rus", "rw": "kin",
        "sa": "san", "sc": "srd", "sd": "snd", "se": "sme", "sg": "sag", "si": "sin", "sk": "slo", "sl": "slv",
        "sm": "smo", "sn": "sna", "so": "som", "sq": "alb", "sr": "srp", "ss": "ssw", "st": "sot", "su": "sun",
        "sv": "swe", "sw": "swa", "ta": "tam", "te": "tel", "tg": "tgk", "th": "tha", "ti": "tir", "tk": "tuk",
        "tn": "tsn", "to": "ton", "tr": "tur", "ts": "tso", "tt": "tat", "tw": "twi", "ty": "tah", "ug": "uig",
        "uk": "ukr", "ur": "urd", "uz": "uzb", "ve": "ven", "vi": "vie", "vo": "vol", "wa": "wln", "wo": "wol",
        "xh": "xho", "yi": "yid", "yo": "yor", "za": "zha", "zh": "chi", "zu": "zul",
    ]

    /// Withdrawn ISO 639-1 codes that Android and older Java runtimes still report.
    public static let stale: [String: String] = ["iw": "heb", "in": "ind", "ji": "yid", "mo": "rum"]

    /// ISO 639-2/T -> ISO 639-2/B (the 20 languages where both forms differ).
    public static let terminologicalTooBibliographic: [String: String] = [
        "bod": "tib", "ces": "cze", "cym": "wel", "deu": "ger", "ell": "gre", "eus": "baq", "fas": "per",
        "fra": "fre", "hye": "arm", "isl": "ice", "kat": "geo", "mkd": "mac", "mri": "mao", "msa": "may",
        "mya": "bur", "nld": "dut", "ron": "rum", "slk": "slo", "sqi": "alb", "zho": "chi",
    ]

    /// Maps `code` to ISO 639-2/B: `de`, `DE`, `deu`, `ger`, `de-DE`, `de_AT` -> `ger`.
    /// Empty input yields `nil`; unknown codes come back lowercased and otherwise unchanged
    /// (the server does not reject them, they only match themselves).
    public static func normalize(_ code: String) -> String? {
        let raw = code.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init) ?? ""
        let k = raw.lowercased()
        if k.isEmpty { return nil }
        switch k.count {
        case 2: return fromTwoLetters[k] ?? stale[k] ?? k
        case 3: return terminologicalTooBibliographic[k] ?? k
        default: return k
        }
    }

    /// Same language, whatever the notation. The undetermined code matches nothing but itself.
    public static func equal(_ a: String?, _ b: String?) -> Bool {
        guard let a, let b, let x = normalize(a), let y = normalize(b) else { return false }
        return x == y
    }

    /// ISO 639-1 for a code, if there is one (`ger` -> `de`), e.g. for platform APIs that
    /// expect two letters.
    public static func twoLetters(_ code: String) -> String? {
        guard let b = normalize(code) else { return nil }
        return back[b]
    }

    static let back: [String: String] = Dictionary(fromTwoLetters.map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
}

// Sprachcodes nach der Regel in openapi.yaml (info, "Sprachcodes"): ausgegeben wird ISO 639-2/B
// (drei Kleinbuchstaben wie in Matroska), angenommen werden auch ISO 639-1, ISO 639-2/T und
// BCP-47-Tags; der Server fuehrt jede Eingabe auf die B-Form zurueck.

/// Normalisieren und Vergleichen von Sprachcodes. Nur Standardbibliothek (laeuft auch unter Linux ohne Foundation).
public enum Sprachcode {
    /// Unbestimmt (`und`), mehrere (`mul`), kein sprachlicher Inhalt (`zxx`), nicht erfasst (`mis`).
    public static let sonder: Set<String> = ["und", "mul", "zxx", "mis"]

    /// ISO 639-1 -> ISO 639-2/B (alle 182 Zweibuchstaben-Codes).
    public static let ausZweiBuchstaben: [String: String] = [
        "aa": "aar", "ab": "abk", "ae": "ave", "af": "afr", "ak": "aka", "am": "amh", "an": "arg", "ar": "ara",
        "as": "asm", "av": "ava", "ay": "aym", "az": "aze", "ba": "bak", "be": "bel", "bg": "bul", "bi": "bis",
        "bm": "bam", "bn": "ben", "bo": "tib", "br": "bre", "bs": "bos", "ca": "cat", "ce": "che", "ch": "cha",
        "co": "cos", "cr": "cre", "cs": "cze", "cu": "chu", "cv": "chv", "cy": "wel", "da": "dan", "de": "ger",
        "dv": "div", "dz": "dzo", "ee": "ewe", "el": "gre", "en": "eng", "eo": "epo", "es": "spa", "et": "est",
        "eu": "baq", "fa": "per", "ff": "ful", "fi": "fin", "fj": "fij", "fo": "fao", "fr": "fre", "fy": "fry",
        "ga": "gle", "gd": "gla", "gl": "glg", "gn": "grn", "gu": "guj", "gv": "glv", "ha": "hau", "he": "heb",
        "hi": "hin", "ho": "hmo", "hr": "hrv", "ht": "hat", "hu": "hun", "hy": "arm", "hz": "her", "ia": "ina",
        "id": "ind", "ie": "ile", "ig": "ibo", "ii": "iii", "ik": "ipk", "io": "ido", "is": "ice", "it": "ita",
        "iu": "iku", "ja": "jpn", "jv": "jav", "ka": "geo", "kg": "kon", "ki": "kik", "kj": "kua", "kk": "kaz",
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

    /// Zurueckgezogene ISO-639-1-Codes, die Android und aeltere Java-Laufzeiten noch melden.
    public static let veraltet: [String: String] = ["iw": "heb", "in": "ind", "ji": "yid", "mo": "rum"]

    /// ISO 639-2/T -> ISO 639-2/B (die 20 Sprachen, bei denen beide Formen verschieden sind).
    public static let terminologischZuBibliografisch: [String: String] = [
        "bod": "tib", "ces": "cze", "cym": "wel", "deu": "ger", "ell": "gre", "eus": "baq", "fas": "per",
        "fra": "fre", "hye": "arm", "isl": "ice", "kat": "geo", "mkd": "mac", "mri": "mao", "msa": "may",
        "mya": "bur", "nld": "dut", "ron": "rum", "slk": "slo", "sqi": "alb", "zho": "chi",
    ]

    /// Fuehrt `code` auf ISO 639-2/B zurueck: `de`, `DE`, `deu`, `ger`, `de-DE`, `de_AT` -> `ger`.
    /// Leere Eingabe ergibt `nil`; unbekannte Codes kommen kleingeschrieben und unveraendert zurueck
    /// (der Server lehnt sie nicht ab, sie passen nur auf sich selbst).
    public static func normalisiere(_ code: String) -> String? {
        let roh = code.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init) ?? ""
        let k = roh.lowercased()
        if k.isEmpty { return nil }
        switch k.count {
        case 2: return ausZweiBuchstaben[k] ?? veraltet[k] ?? k
        case 3: return terminologischZuBibliografisch[k] ?? k
        default: return k
        }
    }

    /// Gleiche Sprache, gleich in welcher Schreibweise. `und` passt auf nichts ausser sich selbst.
    public static func gleich(_ a: String?, _ b: String?) -> Bool {
        guard let a, let b, let x = normalisiere(a), let y = normalisiere(b) else { return false }
        return x == y
    }

    /// ISO 639-1 zu einem Code, falls es einen gibt (`ger` -> `de`), etwa fuer Plattform-APIs, die
    /// zwei Buchstaben erwarten.
    public static func zweiBuchstaben(_ code: String) -> String? {
        guard let b = normalisiere(code) else { return nil }
        return zurueck[b]
    }

    static let zurueck: [String: String] = Dictionary(ausZweiBuchstaben.map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
}

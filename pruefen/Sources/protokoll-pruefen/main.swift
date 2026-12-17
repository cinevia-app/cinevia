import Foundation
import Pruefung

// Konformitaetspruefung eines Servers, Stufen A bis C (protokoll/konformitaet.md 3.4).
//
//   protokoll-pruefen --url http://127.0.0.1:8443 [--token mh1_...] [--pairing-log server.log]
//                     [--pairing-code 123456] [--unsicher | --pin <spki>] [--datei dat-1]
//                     [--sse-sekunden 25] [--stufe A|B|C] [--nur S01,S19] [--bericht pfad/ohne-endung]
//
// Ohne --token koppelt die Pruefung selbst (Code aus --pairing-log oder --pairing-code). Stufe B und C
// koppeln immer ein Geraet (Code noetig); C braucht --token mit dem Recht pflegen und aendert einen
// Titel kurz (S36, danach wiederhergestellt).
// Ergebnis: <bericht>.md und <bericht>.json; Exit 0, wenn kein MUSS-Punkt abweicht, sonst 1.

func hilfe() -> Never {
    print("""
    protokoll-pruefen --url <server> [--token T] [--pairing-log DATEI] [--pairing-code C]
                      [--unsicher] [--pin SPKI] [--datei ID] [--sse-sekunden S] [--stufe A|B|C] [--nur S01,S02]
                      [--testmedien ORDNER] [--scannen] [--stand DATEI] [--alt-stand DATEI] [--bewegen ORDNER] [--erkennen] [--vergabe] [--neustart-probe] [--bericht PFAD] [--still]
    """)
    exit(2)
}

var url: URL?
var e = Einstellungen(url: URL(string: "http://127.0.0.1:8443")!)
var bericht: String?
var still = false
var arg = CommandLine.arguments.dropFirst().makeIterator()
/// "S12-S24" -> S12, S13, ..., S24; alles andere unveraendert.
func punkte(_ s: String) -> [String] {
    let teile = s.split(separator: "-")
    guard teile.count == 2, teile.allSatisfy({ $0.hasPrefix("S") }), let von = Int(teile[0].dropFirst()), let bis = Int(teile[1].dropFirst()),
          von <= bis, bis - von < 200 else { return [s] }
    return (von...bis).map { String(format: "S%02d", $0) }
}
@MainActor func wert(_ name: String) -> String {
    guard let w = arg.next() else { FileHandle.standardError.write(Data("\(name) braucht einen Wert\n".utf8)); exit(2) }
    return w
}
while let a = arg.next() {
    switch a {
    case "--url": url = URL(string: wert(a))
    case "--token": e.token = wert(a)
    case "--pairing-log": e.pairingLog = wert(a)
    case "--pairing-code": e.pairingCode = wert(a)
    case "--unsicher": e.unsicher = true
    case "--pin": e.pin = wert(a)
    case "--datei": e.datei = wert(a)
    case "--testmedien": e.testmedien = wert(a)
    case "--scannen": e.scannen = true
    case "--bewegen": e.bewegen = wert(a)
    case "--neustart-probe": e.neustartProbe = true
    case "--erkennen": e.erkennen = true
    case "--vergabe": e.vergabe = true
    case "--stand": e.stand = wert(a)
    case "--alt-stand": e.altStand = wert(a)
    case "--sse-sekunden": e.sseSekunden = Double(wert(a)) ?? 25
    // Bereiche wie S01-S07 ausschreiben (Lauf 49: vorher still uebergangen, Stufe A lief mit 13 statt 46 Punkten)
    case "--nur": e.nur = Set(wert(a).split(separator: ",").flatMap { punkte(String($0)) })
    case "--stufe":
        guard let s = Stufe(rawValue: wert(a).uppercased()) else { FileHandle.standardError.write(Data("--stufe A, B oder C\n".utf8)); exit(2) }
        e.stufe = s
    case "--bericht": bericht = wert(a)
    case "--still": still = true
    case "-h", "--hilfe", "--help": hilfe()
    default:
        FileHandle.standardError.write(Data("Unbekanntes Argument \(a)\n".utf8))
        hilfe()
    }
}
guard let url else { hilfe() }
if e.pin != nil, !Klient.siehtZertifikat {
    FileHandle.standardError.write(Data("--pin geht nur unter macOS (FoundationNetworking zeigt das Zertifikat nicht); --unsicher nehmen\n".utf8))
    exit(2)
}
if e.token == nil, let t = ProcessInfo.processInfo.environment["PRUEF_TOKEN"] { e.token = t }
e.url = url

let pruefung = Pruefung(e)
let ergebnis = await pruefung.fuehreAus { b in
    guard !still else { return }
    let zeichen = switch b.ergebnis { case .bestanden: "ok  "; case .abweichung: "ABW "; case .uebersprungen: "--  " }
    print("\(zeichen) \(b.punkt.id) \(b.punkt.titel)\(b.meldungen.isEmpty ? "" : ": " + b.meldungen.joined(separator: "; "))")
}
if let bericht {
    try ergebnis.markdown().write(toFile: bericht + ".md", atomically: true, encoding: .utf8)
    try ergebnis.json().write(to: URL(fileURLWithPath: bericht + ".json"))
    print("Bericht: \(bericht).md, \(bericht).json")
}
let z = ergebnis.zaehlung
print("\(ergebnis.bestanden ? "bestanden" : "NICHT bestanden"): \(z[.bestanden] ?? 0) ok, \(z[.abweichung] ?? 0) Abweichungen, \(z[.uebersprungen] ?? 0) uebersprungen")
exit(ergebnis.bestanden ? 0 : 1)

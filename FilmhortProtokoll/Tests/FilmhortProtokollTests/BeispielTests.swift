import Foundation
import Testing

@testable import FilmhortProtokoll

#if canImport(CryptoKit)
import CryptoKit
#endif

/// Testdaten aus protokoll/openapi.yaml (scripts/beispiele.rb).
struct Testdaten: Decodable {
    struct Beispiel: Decodable {
        var ort: String
        var typ: String
        var wert: JSONWert
    }

    var quelle_sha256: String
    var schemas: [String]
    var aufzaehlungen: [String: [String]]
    var felder: [String: [String]]
    var fehlercodes: [String]
    var grundcodes: [String]
    var beispiele: [Beispiel]

    static let ordner = URL(fileURLWithPath: #filePath).deletingLastPathComponent()

    static func laden() throws -> Testdaten {
        try JSONDecoder().decode(Testdaten.self, from: Data(contentsOf: ordner.appendingPathComponent("Beispiele.json")))
    }
}

/// Dekodiert `wert` als `T` und kodiert wieder; liefert das Ergebnis als JSON-Wert.
func rundlauf<T: Codable>(_ typ: T.Type, _ wert: JSONWert) throws -> JSONWert {
    let objekt = try Protokoll.dekodiere(T.self, aus: wert.daten())
    return try JSONWert.lies(Protokoll.kodiere(objekt))
}

/// Schema-Name -> Rundlauf. Enthaelt jedes Schema der Beschreibung.
let typen: [String: @Sendable (JSONWert) throws -> JSONWert] = [
    "Fehler": { try rundlauf(Fehler.self, $0) },
    "Cursor": { try rundlauf(Cursor.self, $0) },
    "MeldungsWerte": { try rundlauf([String: JSONWert].self, $0) },
    "Recht": { try rundlauf(Recht.self, $0) },
    "ServerAuskunft": { try rundlauf(ServerAuskunft.self, $0) },
    "Last": { try rundlauf(Last.self, $0) },
    "Gesundheit": { try rundlauf(Gesundheit.self, $0) },
    "Einrichtung": { try rundlauf(Einrichtung.self, $0) },
    "Aktualisierung": { try rundlauf(Aktualisierung.self, $0) },
    "AktualisierungEinspielen": { try rundlauf(AktualisierungEinspielen.self, $0) },
    "KanalVertrauen": { try rundlauf(KanalVertrauen.self, $0) },
    "KanalZertifikat": { try rundlauf(KanalZertifikat.self, $0) },
    "KanalVertrauenSetzen": { try rundlauf(KanalVertrauenSetzen.self, $0) },
    "NeustartAnkuendigung": { try rundlauf(NeustartAnkuendigung.self, $0) },
    "AktualisierungZustand": { try rundlauf(AktualisierungZustand.self, $0) },
    "AktualisierungWeg": { try rundlauf(AktualisierungWeg.self, $0) },
    "AktualisierungGrund": { try rundlauf(AktualisierungGrund.self, $0) },
    "Freigabe": { try rundlauf(Freigabe.self, $0) },
    "GesundheitGrund": { try rundlauf(GesundheitGrund.self, $0) },
    "EinrichtungAnfrage": { try rundlauf(EinrichtungAnfrage.self, $0) },
    "EinrichtungErgebnis": { try rundlauf(EinrichtungErgebnis.self, $0) },
    "Laufwerke": { try rundlauf(Laufwerke.self, $0) },
    "Laufwerk": { try rundlauf(Laufwerk.self, $0) },
    "QuelleAnlage": { try rundlauf(QuelleAnlage.self, $0) },
    "PairingWartend": { try rundlauf(PairingWartend.self, $0) },
    "PairingAnfrage": { try rundlauf(PairingAnfrage.self, $0) },
    "PairingVorgang": { try rundlauf(PairingVorgang.self, $0) },
    "PairingErgebnis": { try rundlauf(PairingErgebnis.self, $0) },
    "PairingBestaetigung": { try rundlauf(PairingBestaetigung.self, $0) },
    "Token": { try rundlauf(Token.self, $0) },
    "TokenAnlage": { try rundlauf(TokenAnlage.self, $0) },
    "TokenNeu": { try rundlauf(TokenNeu.self, $0) },
    "Zuordnungsstatus": { try rundlauf(Zuordnungsstatus.self, $0) },
    "Umwandlungsstand": { try rundlauf(Umwandlungsstand.self, $0) },
    "TitelArt": { try rundlauf(TitelArt.self, $0) },
    "TitelKurz": { try rundlauf(TitelKurz.self, $0) },
    "SerienBezug": { try rundlauf(SerienBezug.self, $0) },
    "Titel": { try rundlauf(Titel.self, $0) },
    "Identitaet": { try rundlauf(Identitaet.self, $0) },
    "Beleg": { try rundlauf(Beleg.self, $0) },
    "IdentitaetAenderung": { try rundlauf(IdentitaetAenderung.self, $0) },
    "PruefEintrag": { try rundlauf(PruefEintrag.self, $0) },
    "ErgebnisVerweis": { try rundlauf(ErgebnisVerweis.self, $0) },
    "Suchergebnis": { try rundlauf(Suchergebnis.self, $0) },
    "Metadaten": { try rundlauf(Titel.Metadaten.self, $0) },
    "Genre": { try rundlauf(Genre.self, $0) },
    "GenreListe": { try rundlauf(GenreListe.self, $0) },
    "Katalogexport": { try rundlauf(Exportdatei.self, $0) },
    "Serie": { try rundlauf(Serie.self, $0) },
    "Serienliste": { try rundlauf(Serienliste.self, $0) },
    "Pruefliste": { try rundlauf(Pruefliste.self, $0) },
    "Sidecar": { try rundlauf(Sidecar.self, $0) },
    "SidecarTitel": { try rundlauf(SidecarTitel.self, $0) },
    "DateiArt": { try rundlauf(DateiArt.self, $0) },
    "Datei": { try rundlauf(Datei.self, $0) },
    "Speicherort": { try rundlauf(Speicherort.self, $0) },
    "Technik": { try rundlauf(Technik.self, $0) },
    "Container": { try rundlauf(Container.self, $0) },
    "VideoCodec": { try rundlauf(VideoCodec.self, $0) },
    "HDR": { try rundlauf(HDR.self, $0) },
    "AudioCodec": { try rundlauf(AudioCodec.self, $0) },
    "UntertitelFormat": { try rundlauf(UntertitelFormat.self, $0) },
    "AudioSpur": { try rundlauf(AudioSpur.self, $0) },
    "UntertitelSpur": { try rundlauf(UntertitelSpur.self, $0) },
    "UntertitelBilder": { try rundlauf(UntertitelBilder.self, $0) },
    "Kapitel": { try rundlauf(Kapitel.self, $0) },
    "Quelle": { try rundlauf(Quelle.self, $0) },
    "VerwaisteSidecar": { try rundlauf(VerwaisteSidecar.self, $0) },
    "Quellenlink": { try rundlauf(Quellenlink.self, $0) },
    "VerwaisteSidecarEintrag": { try rundlauf(VerwaisteSidecar.Eintrag.self, $0) },
    "Quellenbefunde": { try rundlauf(Quellenbefunde.self, $0) },
    "Standbild": { try rundlauf(Standbild.self, $0) },
    "StandbildListe": { try rundlauf(StandbildListe.self, $0) },
    "StandbildVerworfen": { try rundlauf(StandbildVerworfen.self, $0) },
    "Quellenbefund": { try rundlauf(Quellenbefund.self, $0) },
    "Aufraeumen": { try rundlauf(Aufraeumen.self, $0) },
    "Medienart": { try rundlauf(Medienart.self, $0) },
    "Quelleneintrag": { try rundlauf(Quelleneintrag.self, $0) },
    "Quelleninhalt": { try rundlauf(Quelleninhalt.self, $0) },
    "AbbildOrdner": { try rundlauf(AbbildOrdner.self, $0) },
    "Ich": { try rundlauf(Ich.self, $0) },
    "AuditEintrag": { try rundlauf(AuditEintrag.self, $0) },
    "ScanAnfrage": { try rundlauf(ScanAnfrage.self, $0) },
    "GeraetArt": { try rundlauf(GeraetArt.self, $0) },
    "Faehigkeiten": { try rundlauf(Faehigkeiten.self, $0) },
    "Faehigkeitsregel": { try rundlauf(Faehigkeitsregel.self, $0) },
    "Regelbedingung": { try rundlauf(Regelbedingung.self, $0) },
    "Regelfolge": { try rundlauf(Regelfolge.self, $0) },
    "Geraet": { try rundlauf(Geraet.self, $0) },
    "GeraetAenderung": { try rundlauf(GeraetAenderung.self, $0) },
    "Wiedergabezustand": { try rundlauf(Wiedergabezustand.self, $0) },
    "WiedergabeStart": { try rundlauf(WiedergabeStart.self, $0) },
    "Steuerbefehl": { try rundlauf(Steuerbefehl.self, $0) },
    "BefehlQuittung": { try rundlauf(BefehlQuittung.self, $0) },
    "Fortschritt": { try rundlauf(Fortschritt.self, $0) },
    "ListenEintrag": { try rundlauf(ListenEintrag.self, $0) },
    "ListeGeaendert": { try rundlauf(ListeGeaendert.self, $0) },
    "Profil": { try rundlauf(Profil.self, $0) },
    "ProfilAnlage": { try rundlauf(ProfilAnlage.self, $0) },
    "ProfilAenderung": { try rundlauf(ProfilAenderung.self, $0) },
    "ProfilWahl": { try rundlauf(ProfilWahl.self, $0) },
    "ProfilGeaendert": { try rundlauf(ProfilGeaendert.self, $0) },
    "FortschrittMeldung": { try rundlauf(FortschrittMeldung.self, $0) },
    "Versatz": { try rundlauf(Versatz.self, $0) },
    "VersatzMeldung": { try rundlauf(VersatzMeldung.self, $0) },
    "AushandelnAnfrage": { try rundlauf(AushandelnAnfrage.self, $0) },
    "AushandelnAntwort": { try rundlauf(AushandelnAntwort.self, $0) },
    "Angebot": { try rundlauf(Angebot.self, $0) },
    "Grund": { try rundlauf(Grund.self, $0) },
    "AuftragArt": { try rundlauf(AuftragArt.self, $0) },
    "AuftragStatus": { try rundlauf(AuftragStatus.self, $0) },
    "AuftragAnlage": { try rundlauf(AuftragAnlage.self, $0) },
    "AuftragsStapel": { try rundlauf(AuftragsStapel.self, $0) },
    "StapelErgebnis": { try rundlauf(StapelErgebnis.self, $0) },
    "Einreihen": { try rundlauf(Einreihen.self, $0) },
    "Einreihung": { try rundlauf(Einreihung.self, $0) },
    "Einstellungen": { try rundlauf(Einstellungen.self, $0) },
    "SicherungGeprueft": { try rundlauf(SicherungGeprueft.self, $0) },
    "EinlesenStand": { try rundlauf(EinlesenStand.self, $0) },
    "EinstellungenAenderung": { try rundlauf(EinstellungenAenderung.self, $0) },
    "Auftragsuebersicht": { try rundlauf(Auftragsuebersicht.self, $0) },
    "Auftrag": { try rundlauf(Auftrag.self, $0) },
    "AuftragAbholung": { try rundlauf(AuftragAbholung.self, $0) },
    "Umwandlerstand": { try rundlauf(Umwandlerstand.self, $0) },
    "AuftragMeldung": { try rundlauf(AuftragMeldung.self, $0) },
    "Ereignis": { try rundlauf(Ereignis.self, $0) },
    "Liste<Kapitel>": { try rundlauf(Liste<Kapitel>.self, $0) },
    "Liste<PairingWartend>": { try rundlauf(Liste<PairingWartend>.self, $0) },
    "Pruefbericht": { try rundlauf(Pruefbericht.self, $0) },
    "Liste<Pruefbericht>": { try rundlauf(Liste<Pruefbericht>.self, $0) },
    "Liste<AuditEintrag>": { try rundlauf(Liste<AuditEintrag>.self, $0) },
    "Liste<Auftrag>": { try rundlauf(Liste<Auftrag>.self, $0) },
    "Liste<Datei>": { try rundlauf(Liste<Datei>.self, $0) },
    "Liste<Fortschritt>": { try rundlauf(Liste<Fortschritt>.self, $0) },
    "Liste<Geraet>": { try rundlauf(Liste<Geraet>.self, $0) },
    "Liste<ListenEintrag>": { try rundlauf(Liste<ListenEintrag>.self, $0) },
    "Liste<Profil>": { try rundlauf(Liste<Profil>.self, $0) },
    "Liste<Quelle>": { try rundlauf(Liste<Quelle>.self, $0) },
    "Liste<Token>": { try rundlauf(Liste<Token>.self, $0) },
    "Liste<UntertitelSpur>": { try rundlauf(Liste<UntertitelSpur>.self, $0) },
    "Pruefebene": { try rundlauf(Pruefebene.self, $0) },
    "Pruefergebnis": { try rundlauf(Pruefergebnis.self, $0) },
    "PruefungKurz": { try rundlauf(PruefungKurz.self, $0) },
    "GleicheFilme": { try rundlauf(GleicheFilme.self, $0) },
    "BildNachweis": { try rundlauf(BildNachweis.self, $0) },
    "GleicheFilmeEntscheidung": { try rundlauf(GleicheFilmeEntscheidung.self, $0) },
    "GleicheFilmeErgebnis": { try rundlauf(GleicheFilmeErgebnis.self, $0) },
]

func schluessel<K: CodingKey & CaseIterable>(_: K.Type) -> [String] { K.allCases.map(\.stringValue).sorted() }

/// Objekt-Pfad der Beschreibung -> Feldnamen des Swift-Typs.
let felder: [String: [String]] = [
    "Fehler": schluessel(Fehler.CodingKeys.self),
    "Fehler.felder[]": schluessel(Fehler.Feldfehler.CodingKeys.self),
    "ServerAuskunft": schluessel(ServerAuskunft.CodingKeys.self),
    "ServerAuskunft.software": schluessel(Programm.CodingKeys.self),
    "Last": schluessel(Last.CodingKeys.self),
    "Gesundheit": schluessel(Gesundheit.CodingKeys.self),
    "EinrichtungAnfrage": schluessel(EinrichtungAnfrage.CodingKeys.self),
    "Aktualisierung": schluessel(Aktualisierung.CodingKeys.self),
    "AktualisierungEinspielen": schluessel(AktualisierungEinspielen.CodingKeys.self),
    "KanalVertrauen": schluessel(KanalVertrauen.CodingKeys.self),
    "KanalZertifikat": schluessel(KanalZertifikat.CodingKeys.self),
    "KanalVertrauenSetzen": schluessel(KanalVertrauenSetzen.CodingKeys.self),
    "NeustartAnkuendigung": schluessel(NeustartAnkuendigung.CodingKeys.self),
    "Freigabe": schluessel(Freigabe.CodingKeys.self),
    "EinrichtungErgebnis": schluessel(EinrichtungErgebnis.CodingKeys.self),
    "Laufwerke": schluessel(Laufwerke.CodingKeys.self),
    "Laufwerk": schluessel(Laufwerk.CodingKeys.self),
    "Laufwerk.vorschlaege[]": schluessel(Laufwerk.Vorschlag.CodingKeys.self),
    "QuelleAnlage": schluessel(QuelleAnlage.CodingKeys.self),
    "PairingWartend": schluessel(PairingWartend.CodingKeys.self),
    "PairingAnfrage": schluessel(PairingAnfrage.CodingKeys.self),
    "PairingAnfrage.client": schluessel(Programm.CodingKeys.self),
    "PairingVorgang": schluessel(PairingVorgang.CodingKeys.self),
    "PairingErgebnis": schluessel(PairingErgebnis.CodingKeys.self),
    "PairingBestaetigung": schluessel(PairingBestaetigung.CodingKeys.self),
    "Token": schluessel(Token.CodingKeys.self),
    "TokenAnlage": schluessel(TokenAnlage.CodingKeys.self),
    "TokenNeu": schluessel(TokenNeu.CodingKeys.self),
    "TitelKurz": schluessel(TitelKurz.CodingKeys.self),
    "SerienBezug": schluessel(SerienBezug.CodingKeys.self),
    "Titel": schluessel(Titel.CodingKeys.self),
    "Titel.bilder": schluessel(Titel.Bilder.CodingKeys.self),
    "BildNachweis": schluessel(BildNachweis.CodingKeys.self),
    "Metadaten": schluessel(Titel.Metadaten.CodingKeys.self),
    "Genre": schluessel(Genre.CodingKeys.self),
    "GenreListe": schluessel(GenreListe.CodingKeys.self),
    "Katalogexport": schluessel(Exportdatei.CodingKeys.self),
    "Identitaet": schluessel(Identitaet.CodingKeys.self),
    "Beleg": schluessel(Beleg.CodingKeys.self),
    "IdentitaetAenderung": schluessel(IdentitaetAenderung.CodingKeys.self),
    "PruefEintrag": schluessel(PruefEintrag.CodingKeys.self),
    "ErgebnisVerweis": schluessel(ErgebnisVerweis.CodingKeys.self),
    "PruefEintrag.kandidaten[]": schluessel(PruefEintrag.Kandidat.CodingKeys.self),
    "PruefEintrag.kandidaten[].gruende[]": schluessel(PruefEintrag.Kandidat.Grund.CodingKeys.self),
    "Suchergebnis": schluessel(Suchergebnis.CodingKeys.self),
    "Serie": schluessel(Serie.CodingKeys.self),
    "Serie.staffeln[]": schluessel(Serie.Staffel.CodingKeys.self),
    "Metadaten.familien[]": schluessel(GenreFamilieKurz.CodingKeys.self),
    "Serienliste": schluessel(Serienliste.CodingKeys.self),
    "Pruefliste": schluessel(Pruefliste.CodingKeys.self),
    "Pruefliste.je_status": schluessel(Pruefliste.JeStatus.CodingKeys.self),
    "GleicheFilme": schluessel(GleicheFilme.CodingKeys.self),
    "GleicheFilmeEntscheidung": schluessel(GleicheFilmeEntscheidung.CodingKeys.self),
    "GleicheFilmeErgebnis": schluessel(GleicheFilmeErgebnis.CodingKeys.self),
    "Sidecar": schluessel(Sidecar.CodingKeys.self),
    "Sidecar.datei": schluessel(Sidecar.SidecarDatei.CodingKeys.self),
    "Sidecar.datei.umwandlung": schluessel(Sidecar.SidecarUmwandlung.CodingKeys.self),
    "Sidecar.datei.technik": schluessel(Technik.CodingKeys.self),
    "SidecarTitel": schluessel(SidecarTitel.CodingKeys.self),
    "Datei": schluessel(Datei.CodingKeys.self),
    "Speicherort": schluessel(Speicherort.CodingKeys.self),
    "Technik": schluessel(Technik.CodingKeys.self),
    "Technik.playlist": schluessel(Technik.Playlist.CodingKeys.self),
    "Technik.video": schluessel(Technik.Video.CodingKeys.self),
    "AudioSpur": schluessel(AudioSpur.CodingKeys.self),
    "UntertitelSpur": schluessel(UntertitelSpur.CodingKeys.self),
    "UntertitelBilder": schluessel(UntertitelBilder.CodingKeys.self),
    "UntertitelBilder.aufloesung": schluessel(Aufloesung.CodingKeys.self),
    "UntertitelBilder.eintraege[]": schluessel(UntertitelBilder.Eintrag.CodingKeys.self),
    "Kapitel": schluessel(Kapitel.CodingKeys.self),
    "Quelle": schluessel(Quelle.CodingKeys.self),
    "Quelle.bandbreite[]": schluessel(Quelle.Bandbreite.CodingKeys.self),
    "VerwaisteSidecar": schluessel(VerwaisteSidecar.CodingKeys.self),
    "Quellenlink": schluessel(Quellenlink.CodingKeys.self),
    "VerwaisteSidecarEintrag": schluessel(VerwaisteSidecar.Eintrag.CodingKeys.self),
    "Quellenbefunde": schluessel(Quellenbefunde.CodingKeys.self),
    "Standbild": schluessel(Standbild.CodingKeys.self),
    "StandbildListe": schluessel(StandbildListe.CodingKeys.self),
    "StandbildVerworfen": schluessel(StandbildVerworfen.CodingKeys.self),
    "Quellenbefund": schluessel(Quellenbefund.CodingKeys.self),
    "Quellenbefund.kandidat": schluessel(Quellenbefund.Kandidat.CodingKeys.self),
    "Aufraeumen": schluessel(Aufraeumen.CodingKeys.self),
    "Aufraeumen.bleibt[]": schluessel(Aufraeumen.Bleibt.CodingKeys.self),
    "Quelleneintrag": schluessel(Quelleneintrag.CodingKeys.self),
    "Quelleninhalt": schluessel(Liste<Quelleneintrag>.CodingKeys.self),
    "AbbildOrdner": schluessel(AbbildOrdner.CodingKeys.self),
    "Ich": schluessel(Ich.CodingKeys.self),
    "AuditEintrag": schluessel(AuditEintrag.CodingKeys.self),
    "AbbildOrdner.eintraege[]": schluessel(AbbildOrdner.Eintrag.CodingKeys.self),
    "ScanAnfrage": schluessel(ScanAnfrage.CodingKeys.self),
    "Faehigkeiten": schluessel(Faehigkeiten.CodingKeys.self),
    "Faehigkeiten.max_aufloesung": schluessel(Aufloesung.CodingKeys.self),
    "Faehigkeitsregel": schluessel(Faehigkeitsregel.CodingKeys.self),
    "Regelbedingung": schluessel(Regelbedingung.CodingKeys.self),
    "Regelbedingung.ab_aufloesung": schluessel(Aufloesung.CodingKeys.self),
    "Regelfolge": schluessel(Regelfolge.CodingKeys.self),
    "Geraet": schluessel(Geraet.CodingKeys.self),
    "GeraetAenderung": schluessel(GeraetAenderung.CodingKeys.self),
    "Wiedergabezustand": schluessel(Wiedergabezustand.CodingKeys.self),
    "WiedergabeStart": schluessel(WiedergabeStart.CodingKeys.self),
    "Steuerbefehl": schluessel(Steuerbefehl.CodingKeys.self),
    "BefehlQuittung": schluessel(BefehlQuittung.CodingKeys.self),
    "Fortschritt": schluessel(Fortschritt.CodingKeys.self),
    "ListenEintrag": schluessel(ListenEintrag.CodingKeys.self),
    "ListenEintrag.titel": schluessel(TitelKurz.CodingKeys.self),
    "ListeGeaendert": schluessel(ListeGeaendert.CodingKeys.self),
    "Profil": schluessel(Profil.CodingKeys.self),
    "ProfilAnlage": schluessel(ProfilAnlage.CodingKeys.self),
    "ProfilAenderung": schluessel(ProfilAenderung.CodingKeys.self),
    "ProfilWahl": schluessel(ProfilWahl.CodingKeys.self),
    "ProfilGeaendert": schluessel(ProfilGeaendert.CodingKeys.self),
    "FortschrittMeldung": schluessel(FortschrittMeldung.CodingKeys.self),
    "Versatz": schluessel(Versatz.CodingKeys.self),
    "VersatzMeldung": schluessel(VersatzMeldung.CodingKeys.self),
    "AushandelnAnfrage": schluessel(AushandelnAnfrage.CodingKeys.self),
    "AushandelnAntwort": schluessel(AushandelnAntwort.CodingKeys.self),
    "AushandelnAntwort.abgelehnt[]": schluessel(AushandelnAntwort.Ablehnung.CodingKeys.self),
    "AushandelnAntwort.vorschlag": schluessel(AushandelnAntwort.Vorschlag.CodingKeys.self),
    "Angebot": schluessel(Angebot.CodingKeys.self),
    "Angebot.audio[]": schluessel(Angebot.Audio.CodingKeys.self),
    "Angebot.untertitel[]": schluessel(Angebot.Untertitel.CodingKeys.self),
    "Grund": schluessel(Grund.CodingKeys.self),
    "AuftragAnlage": schluessel(AuftragAnlage.CodingKeys.self),
    "AuftragsStapel": schluessel(AuftragsStapel.CodingKeys.self),
    "StapelErgebnis": ["abgelehnt", "eintraege", "neu"],
    "StapelErgebnis.abgelehnt[]": schluessel(StapelErgebnis.Ablehnung.CodingKeys.self),
    "Einreihen": ["grenze", "parameter", "probe", "vorschaubilder"],
    "Einreihung": schluessel(Einreihung.CodingKeys.self),
    "Einreihung.titel[]": schluessel(Einreihung.Eintrag.CodingKeys.self),
    "Einreihung.abgelehnt[]": schluessel(StapelErgebnis.Ablehnung.CodingKeys.self),
    "Einreihung.uebersprungen[]": schluessel(Einreihung.Uebersprungen.CodingKeys.self),
    "Einstellungen": schluessel(Einstellungen.CodingKeys.self),
    "Einstellungen.sicherung_wiederhergestellt": schluessel(SicherungWiederhergestellt.CodingKeys.self),
    "SicherungGeprueft": schluessel(SicherungGeprueft.CodingKeys.self),
    "EinlesenStand": schluessel(EinlesenStand.CodingKeys.self),
    "EinstellungenAenderung": schluessel(EinstellungenAenderung.CodingKeys.self),
    "Auftragsuebersicht": schluessel(Auftragsuebersicht.CodingKeys.self),
    "Auftragsuebersicht.frei[]": schluessel(Auftragsuebersicht.Frei.CodingKeys.self),
    "Auftragsuebersicht.begleitton": schluessel(Auftragsuebersicht.Begleittonstand.CodingKeys.self),
    "AuftragAnlage.ziel": schluessel(Umwandlungsziel.CodingKeys.self),
    "AuftragAnlage.ziel.max_aufloesung": schluessel(Aufloesung.CodingKeys.self),
    "Auftrag": schluessel(Auftrag.CodingKeys.self),
    "Auftrag.ergebnis": schluessel(Auftrag.Ergebnis.CodingKeys.self),
    "AuftragAbholung": schluessel(AuftragAbholung.CodingKeys.self),
    "Umwandlerstand": schluessel(Umwandlerstand.CodingKeys.self),
    "AuftragAbholung.kann": schluessel(AuftragAbholung.Kann.CodingKeys.self),
    "AuftragAbholung.kann.aufloesung_max": schluessel(Aufloesung.CodingKeys.self),
    "AuftragAbholung.umwandler": schluessel(Programm.CodingKeys.self),
    "Umwandlerstand.umwandler": schluessel(Programm.CodingKeys.self),
    "AuftragMeldung": schluessel(AuftragMeldung.CodingKeys.self),
    "Ereignis": schluessel(Ereignis.CodingKeys.self),
    "Pruefbericht": schluessel(Pruefbericht.CodingKeys.self),
    "Pruefbericht.geraet": schluessel(Pruefbericht.Geraet.CodingKeys.self),
    "Pruefbericht.software": schluessel(Pruefbericht.Software.CodingKeys.self),
    "Pruefbericht.abweichungen[]": schluessel(Pruefbericht.Abweichung.CodingKeys.self),
    "Pruefbericht.nicht_geprueft[]": schluessel(Pruefbericht.NichtGeprueft.CodingKeys.self),
    "PruefungKurz": schluessel(PruefungKurz.CodingKeys.self),
]

func werte<T: OffeneAufzaehlung>(_: T.Type) -> [String] { T.bekannt.map(\.rawValue) }

/// Aufzaehlung der Beschreibung (Pfad) -> bekannte Werte des Swift-Typs.
let aufzaehlungen: [String: [String]] = [
    "Recht": werte(Recht.self),
    "ServerAuskunft.erweiterungen[]": werte(Erweiterung.self),
    "PairingVorgang.status": werte(PairingStatus.self),
    "Einrichtung": werte(Einrichtung.self),
    "AktualisierungZustand": werte(AktualisierungZustand.self),
    "AktualisierungWeg": werte(AktualisierungWeg.self),
    "AktualisierungGrund": werte(AktualisierungGrund.self),
    "KanalVertrauen.art": werte(KanalVertrauenArt.self),
    "KanalVertrauen.quelle": werte(KanalVertrauenQuelle.self),
    "GesundheitGrund": werte(GesundheitGrund.self),
    "Zuordnungsstatus": werte(Zuordnungsstatus.self),
    "GleicheFilmeEntscheidung.entscheidung": werte(GleicheFilmeEntscheidung.Wahl.self),
    "GleicheFilmeErgebnis.entscheidung": werte(GleicheFilmeEntscheidung.Wahl.self),
    "TitelArt": werte(TitelArt.self),
    "Identitaet.herkunft": werte(Herkunft.self),
    "Beleg.feld": werte(BelegFeld.self),
    "Beleg.quelle": werte(Herkunft.self),
    "PruefEintrag.kandidaten[].quelle": werte(Herkunft.self),
    "DateiArt": werte(DateiArt.self),
    "Datei.rolle": werte(DateiRolle.self),
    "Datei.herkunft": werte(Dateiherkunft.self),
    "Sidecar.datei.herkunft": werte(Dateiherkunft.self),
    "Faehigkeiten.bildrate_glaettung": werte(Glaettung.self),
    "Container": werte(Container.self),
    "VideoCodec": werte(VideoCodec.self),
    "HDR": werte(HDR.self),
    "AudioCodec": werte(AudioCodec.self),
    "UntertitelFormat": werte(UntertitelFormat.self),
    "UntertitelSpur.angeboten[]": werte(UntertitelAusgabe.self),
    "Quelle.art": werte(QuellenArt.self),
    "Quellenlink.art": werte(QuellenlinkArt.self),
    "Quellenlink.grund": werte(QuellenlinkGrund.self),
    "Medienart": werte(Medienart.self),
    "GeraetArt": werte(GeraetArt.self),
    "Geraet.status": werte(GeraetStatus.self),
    "Wiedergabezustand.status": werte(WiedergabeStatus.self),
    "Steuerbefehl.befehl": werte(Befehl.self),
    "AushandelnAntwort.vorschlag.aktion": werte(VorschlagAktion.self),
    "Angebot.art": werte(AngebotArt.self),
    "Angebot.protokoll": werte(Abspielweg.self),
    "Angebot.untertitel[].weg": werte(UntertitelWeg.self),
    "Angebot.eignung": werte(Eignung.self),
    "AuftragArt": werte(AuftragArt.self),
    "AuftragStatus": werte(AuftragStatus.self),
    "Ereignis.typ": werte(Ereignistyp.self),
    "ProfilGeaendert.art": werte(ProfilGeaendert.Art.self),
    "Pruefebene": werte(Pruefebene.self),
    "Pruefergebnis": werte(Pruefergebnis.self),
    "Pruefbericht.abweichungen[].schwere": werte(Abweichungsschwere.self),
    "Pruefbericht.menues": [Pruefergebnis.nichtGeprueft.rawValue],
    "Einstellungen.umwandlung_reihenfolge": Einstellungen.reihenfolgen,
    "SicherungGeprueft.ergebnis": [SicherungGeprueft.ok, SicherungGeprueft.fehler],
    "EinstellungenAenderung.umwandlung_reihenfolge": Einstellungen.reihenfolgen,
    "Auftragsuebersicht.wartet_auf": Auftragsuebersicht.wartegruende,
    "Auftragsuebersicht.begleitton.angehalten": Auftragsuebersicht.Begleittonstand.angehaltenWerte,
    "TitelKurz.verfuegbar_grund": TitelKurz.verfuegbarGruende,
    "TitelKurz.formate[]": TitelKurz.formatWerte,
    "Standbild.freigabe": Standbild.freigaben,
    "TitelKurz.treffer_grund": werte(TrefferGrund.self),
    "Quelleneintrag.verfuegbar_grund": TitelKurz.verfuegbarGruende,
    "Quelleneintrag.sidecar": Quelleneintrag.sidecarWerte,
    "VerwaisteSidecarEintrag.haengt[]": VerwaisteSidecar.Eintrag.haengtWerte,
    "Quellenbefund.grund": Quellenbefund.grundWerte,
    "Quellenbefund.vorschlag": Quellenbefund.vorschlagWerte,
    "Quellenbefund.kandidat.passt": Quellenbefund.Kandidat.passtWerte,
]

@Suite("Beispiele aus openapi.yaml")
struct BeispielTests {
    let daten: Testdaten

    init() throws { daten = try Testdaten.laden() }

    @Test func testdatenSindAktuell() throws {
        #if canImport(CryptoKit)
        let quelle = Testdaten.ordner.appendingPathComponent("../../../protokoll/openapi.yaml").standardized
        let hash = SHA256.hash(data: try Data(contentsOf: quelle)).map { String(format: "%02x", $0) }.joined()
        #expect(hash == daten.quelle_sha256, "openapi.yaml geaendert: ruby scripts/beispiele.rb ausfuehren")
        #endif
    }

    @Test func jedesBeispielLaeuftUnveraendertDurch() throws {
        #expect(daten.beispiele.count >= 77)
        for b in daten.beispiele {
            guard let f = typen[b.typ] else {
                Issue.record("\(b.ort): kein Swift-Typ fuer \(b.typ)")
                continue
            }
            do {
                let zurueck = try f(b.wert)
                if let abweichung = b.wert.abweichung(zu: zurueck) {
                    Issue.record("\(b.ort) (\(b.typ)): \(abweichung)")
                }
            } catch {
                Issue.record("\(b.ort) (\(b.typ)): \(error)")
            }
        }
    }

    @Test func jedesSchemaHatEinenTyp() {
        let fehlend = daten.schemas.filter { typen[$0] == nil }
        #expect(fehlend.isEmpty, "Ohne Swift-Typ: \(fehlend)")
    }

    @Test func felderWieInDerBeschreibung() {
        for (pfad, soll) in daten.felder.sorted(by: { $0.key < $1.key }) {
            guard let ist = felder[pfad] else {
                Issue.record("\(pfad): kein Swift-Typ zugeordnet")
                continue
            }
            #expect(ist == soll, "\(pfad): Swift \(ist), Beschreibung \(soll)")
        }
        let ueberzaehlig = Set(felder.keys).subtracting(daten.felder.keys)
        #expect(ueberzaehlig.isEmpty, "Nicht in der Beschreibung: \(ueberzaehlig)")
    }

    @Test func aufzaehlungenVollstaendig() {
        for (pfad, soll) in daten.aufzaehlungen.sorted(by: { $0.key < $1.key }) {
            #expect(aufzaehlungen[pfad] == soll, "\(pfad): Swift \(aufzaehlungen[pfad] ?? []), Beschreibung \(soll)")
        }
        #expect(Set(aufzaehlungen.keys) == Set(daten.aufzaehlungen.keys))
        #expect(werte(Fehlercode.self) == daten.fehlercodes)
        #expect(werte(Grundcode.self) == daten.grundcodes)
    }
}

@Suite("Regeln des Protokolls")
struct RegelTests {
    func json(_ s: String) throws -> JSONWert { try JSONWert.lies(Data(s.utf8)) }

    @Test func unbekannteAufzaehlungswerteBleibenErhalten() throws {
        // Konformitaet G2: ein Client von heute liest Werte einer spaeteren v1.x.
        let roh = try json(#"{"id":"tit-9","art":"dokumentation","titel":"X","status":"geprueft","verfuegbar":true}"#)
        let t = try roh.als(TitelKurz.self)
        #expect(t.art.rawValue == "dokumentation" && !t.art.istBekannt)
        #expect(t.status.rawValue == "geprueft")
        #expect(TitelArt.film.istBekannt)
        #expect(try JSONWert.aus(t) == roh)
    }

    @Test func unbekannteFelderWerdenIgnoriert() throws {
        let roh = try json(#"{"nummer":1,"start":0,"titel":"Kapitel 1","neu_in_v1_3":{"x":1}}"#)
        let k = try roh.als(Kapitel.self)
        #expect(k == Kapitel(nummer: 1, start: 0, titel: "Kapitel 1"))
    }

    @Test func nullUndFehlendSindGleich() throws {
        let mitNull = try json(#"{"spur":2,"codec":"ac3","kern":null,"sprache":"de"}"#)
        let a = try mitNull.als(AudioSpur.self)
        #expect(a.kern == nil)
        // Der Server laesst Felder ohne Wert weg.
        #expect(try JSONWert.aus(a) == json(#"{"spur":2,"codec":"ac3","sprache":"de"}"#))
    }

    @Test func identitaetAenderungUnterscheidetNullUndFehlend() throws {
        let a = try json(#"{"tmdb_id":38541,"wikidata_id":null,"gesperrt":true}"#).als(IdentitaetAenderung.self)
        #expect(a.tmdbId == .setzen(38541))
        #expect(a.wikidataId == .loeschen)
        #expect(a.jahr == .unveraendert)
        #expect(a.serie == .unveraendert)
        #expect(try JSONWert.aus(a) == json(#"{"tmdb_id":38541,"wikidata_id":null,"gesperrt":true}"#))
        let leer = IdentitaetAenderung(serie: nil)
        #expect(try JSONWert.aus(leer) == json(#"{"serie":null}"#))
    }

    @Test func fehlerBehaeltWeitereFelder() throws {
        let roh = try json(#"{"type":"about:blank","title":"Conflict","status":409,"code":"scan_laeuft","auftrag_id":"auf-3","neu":[1,2]}"#)
        let f = try roh.als(Fehler.self)
        #expect(f.code == .scanLaeuft && f.auftragId == "auf-3")
        #expect(f.weitere["neu"] == [1, 2])
        #expect(try JSONWert.aus(f) == roh)
        let neu = Fehler(status: 404, code: .nichtGefunden, detail: "Titel tit-9 gibt es nicht")
        #expect(neu.titel == "Not Found" && neu.typ == "about:blank")
    }

    @Test func zeitpunkteBleibenWieGeschrieben() throws {
        let roh = try json(#"{"befehl_id":"b","geraet_id":"g","zugestellt_am":"2026-11-08T20:15:02.250+01:00"}"#)
        #expect(try JSONWert.aus(roh.als(BefehlQuittung.self)) == roh)
    }

    @Test func ereignisDatenAlsTyp() throws {
        let e = Ereignis(id: "1", typ: .fortschrittGeaendert, zeit: "2026-11-08T21:02:11Z",
                         daten: ["titel_id": "tit-0001", "position": 2712.4, "gesehen": false, "geaendert_am": "2026-11-08T21:02:11Z"])
        let f = try e.daten(als: Fortschritt.self)
        #expect(f.position == 2712.4 && f.titelId == "tit-0001")
    }

    @Test func sidecarName() {
        #expect(Protokoll.sidecarName(zu: "The Divide (2011).mkv") == "The Divide (2011).mkv.mediathek.json")
        #expect(Sidecar.formatName == "mediathek-sidecar")
    }

    @Test func pruefberichtRegeln() {
        var b = Pruefbericht(dateiId: "dat-0001", geprueftAm: "2026-11-08T19:42:00Z",
                             geraet: .init(modell: "Apple TV 4K (3. Generation)"),
                             software: .init(name: "Filmhort", version: "1.2.0 (412)"),
                             ebenen: [.innen], ergebnis: .bestanden)
        #expect(b.widerspruch == nil && b.kurz == nil)
        b.ergebnis = .abweichungen
        #expect(b.widerspruch != nil)
        b.abweichungen = [.init(merkmal: "bildrate", soll: .zahl(23.976), ist: .zahl(59.94))]
        #expect(b.widerspruch == nil)
        b.menues = .bestanden
        #expect(b.widerspruch != nil)
        var c = b
        c.ebenen = [.aussen]
        c.software.system = "tvOS 26.1"
        #expect(c.schluessel == b.schluessel)
        c.software.version = "1.2.1 (420)"
        #expect(c.schluessel != b.schluessel)
        b.id = "pb-0001"
        #expect(b.kurz?.berichtId == "pb-0001" && b.kurz?.ergebnis == .abweichungen)
    }

    @Test func kodierungOhneSchraegstrichMaske() throws {
        let k = Kapitel(nummer: 1, start: 0, vorschau: "/api/v1/dateien/dat-0001/kapitel/1.jpg")
        let text = String(decoding: try Protokoll.kodiere(k), as: UTF8.self)
        #expect(text == #"{"nummer":1,"start":0,"vorschau":"/api/v1/dateien/dat-0001/kapitel/1.jpg"}"#)
    }
}

@Suite("Sprachcodes")
struct SprachcodeTests {
    @Test func normalisiertAufBibliografisch() {
        for e in ["de", "DE", "deu", "ger", "GER", "de-DE", "de_AT"] { #expect(Sprachcode.normalisiere(e) == "ger", "\(e)") }
        #expect(Sprachcode.normalisiere("en") == "eng" && Sprachcode.normalisiere("eng") == "eng")
        #expect(Sprachcode.normalisiere("fra") == "fre" && Sprachcode.normalisiere("fr") == "fre")
        #expect(Sprachcode.normalisiere("zh-Hans-CN") == "chi")
        #expect(Sprachcode.normalisiere("iw") == "heb")
        #expect(Sprachcode.normalisiere("und") == "und" && Sprachcode.normalisiere("qaa") == "qaa")
        #expect(Sprachcode.normalisiere("") == nil)
        #expect(Sprachcode.ausZweiBuchstaben.count == 182)
        #expect(Sprachcode.terminologischZuBibliografisch.count == 20)
        // B-Form ist eindeutig: jede Zweibuchstaben-Sprache hat ihren eigenen Code.
        #expect(Set(Sprachcode.ausZweiBuchstaben.values).count == 182)
        #expect(Set(Sprachcode.terminologischZuBibliografisch.values).isSubset(of: Set(Sprachcode.ausZweiBuchstaben.values)))
    }

    @Test func vergleichUndRueckweg() {
        #expect(Sprachcode.gleich("de", "deu") && Sprachcode.gleich("ger", "de-CH") && Sprachcode.gleich("EN", "eng"))
        #expect(!Sprachcode.gleich("de", "en") && !Sprachcode.gleich(nil, "de") && !Sprachcode.gleich("", ""))
        #expect(Sprachcode.zweiBuchstaben("ger") == "de" && Sprachcode.zweiBuchstaben("deu") == "de")
        #expect(Sprachcode.zweiBuchstaben("und") == nil)
    }

    /// Ausgabebeispiele in openapi.yaml nennen Sprachen in der B-Form.
    @Test func beispieleInBibliografischerForm() throws {
        let daten = try Testdaten.laden()
        var gefunden = 0
        func pruefe(_ w: JSONWert, _ pfad: String) {
            switch w {
            case .objekt(let o):
                for (k, v) in o {
                    if ["sprache", "audio_sprache", "untertitel_sprache"].contains(k), case .text(let t) = v {
                        gefunden += 1
                        #expect(t.count == 3 && Sprachcode.normalisiere(t) == t, "\(pfad).\(k) = \(t)")
                    }
                    pruefe(v, "\(pfad).\(k)")
                }
            case .liste(let l): for (i, v) in l.enumerated() { pruefe(v, "\(pfad)[\(i)]") }
            default: break
            }
        }
        for b in daten.beispiele where !b.ort.contains("anfrage") { pruefe(b.wert, b.ort) }
        #expect(gefunden >= 10)
    }
}

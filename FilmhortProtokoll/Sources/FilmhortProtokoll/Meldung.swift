/// Ein Text, den der Server erzeugt, als stabiler Code mit Werten (protokoll/meldungen.md).
///
/// Im JSON steht neben dem deutschen Text `<feld>` ein `<feld>_code` und, wenn der Text Werte
/// enthaelt, `<feld>_werte` (Objekt). Clients uebersetzen nach dem Code und setzen die Werte ein;
/// fuer unbekannte Codes zeigen sie den deutschen Text. Codes aendern ihre Bedeutung nie, neue kommen
/// hinzu. Die deutschen Vorlagen stehen in `Meldungskatalog.deutsch`.
public struct Meldung: Sendable, Equatable {
    public var code: String
    public var werte: [String: JSONWert]

    public init(_ code: String, _ werte: [String: JSONWert] = [:]) {
        self.code = code
        self.werte = werte
    }

    /// Deutscher Text aus der Vorlage; ohne Vorlage der Code.
    public var text: String { Meldungskatalog.text(code, werte) }
    /// `werte` fuer das JSON (`nil` statt eines leeren Objekts).
    public var werteOderNil: [String: JSONWert]? { werte.isEmpty ? nil : werte }

    /// Mit einer Teilmeldung als Wert `name`: `name` (deutscher Text), `name_code` und `name_werte`.
    /// Clients uebersetzen erst die Teilmeldung und setzen sie dann ein.
    public func mitTeil(_ name: String, _ m: Meldung) -> Meldung {
        var r = self
        r.werte[name] = .text(m.text)
        r.werte[name + "_code"] = .text(m.code)
        if !m.werte.isEmpty { r.werte[name + "_werte"] = .objekt(m.werte) }
        return r
    }
}

/// Deutsche Vorlagen der Meldungscodes. `{name}` steht fuer `werte[name]`; Listen werden mit ", "
/// verbunden, Zahlen ohne unnoetige Nachkommastellen geschrieben. Gibt es `name_code`, ist der Wert
/// eine Teilmeldung: ihr Text aus `name_code` und `name_werte`.
public enum Meldungskatalog {
    public static let deutsch: [String: String] = [
        // Fehler (`detail_code`)
        "titel_unbekannt": "Titel {titel_id} gibt es nicht.",
        "kandidat_unbekannt": "Titel {titel_id} hat keinen Kandidaten {kandidat}.",
        "datei_unbekannt": "Datei {datei_id} gibt es nicht.",
        "serie_unbekannt": "Serie {serie_id} gibt es nicht.",
        "quelle_unbekannt": "Quelle {quelle_id} gibt es nicht.",
        "geraet_unbekannt": "Geraet {geraet_id} gibt es nicht.",
        "token_unbekannt": "Token {token_id} gibt es nicht.",
        "kopplung_unbekannt": "Kopplung {kopplung_id} gibt es nicht.",
        "auftrag_unbekannt": "Auftrag {auftrag_id} gibt es nicht.",
        "speicherort_unbekannt": "Datei {datei_id} hat keinen Speicherort {speicherort_id}.",
        "pfad_unbekannt": "Unbekannter Pfad {pfad}",
        "quelle_nicht_erreichbar": "Quelle {quelle_id} ist nicht erreichbar.",
        "datei_nicht_lesbar": "Datei {datei_id} ist nicht lesbar.",
        "datei_fehlt": "Datei {datei_id} fehlt (verschoben oder geloescht); ihre Sidecar ist noch da.",
        "datei_in_bewegung": "Datei {datei_id} liegt nicht mehr an ihrem Pfad; das Einlesen klaert in {sekunden} s, ob sie nur verschoben wurde.",
        "feld_ungueltig": "Feld {feld}: {meldung}",
        "json_fehlt": "JSON-Koerper fehlt",
        "anfrage_zu_gross": "Anfrage groesser als {bytes} Bytes",
        "methode_nicht_erlaubt": "{methode} ist hier nicht erlaubt",
        "token_fehlt": "Token fehlt (Authorization: Bearer ...)",
        "recht_noetig": "Fuer diese Aktion ist das Recht '{recht}' noetig.",
        "code_falsch": "Code falsch, noch {versuche} Versuche.",
        "kopplung_abgeschlossen": "Kopplung {kopplung_id} ist schon abgeschlossen. Neu anfragen.",
        "kopplung_verworfen": "Kopplung {kopplung_id} wurde nach zu vielen falschen Codes verworfen. Neu anfragen.",
        "kopplung_abgelaufen": "Kopplung {kopplung_id} ist abgelaufen. Neu anfragen.",
        "untertitelspur_unbekannt": "Untertitelspur {spur} gibt es in {datei_id} nicht.",
        "untertitelbild_unbekannt": "Bild {nummer} gibt es in Untertitelspur {spur} von {datei_id} nicht.",
        "untertitel_wird_gelesen": "Die Bilduntertitel von {datei_id} werden gerade gelesen ({prozent} %, {vor} davor); bitte nach Retry-After noch einmal fragen.",
        "nie_abgespielt": "Titel {titel_id} wurde noch nie abgespielt.",
        "liste_unbekannt": "Liste {liste} gibt es nicht (bekannt: merkliste).",
        "nicht_auf_liste": "Titel {titel_id} steht nicht auf der Liste {liste}.",
        "kein_abbild": "Datei {datei_id} ist kein Abbild.",
        "keine_abbild_fassung": "Datei {datei_id} ist keine Fassung in einem Abbild.",
        "im_abbild_unbekannt": "{pfad} gibt es im Abbild nicht.",
        "kein_bild": "Kein Bild {art} fuer {titel_id}.",
        "kein_poster": "Kein Poster fuer {titel_id}.",
        "kopplung_aus": "Kopplung ist an diesem Server abgeschaltet (pairingOffen).",
        "token_erneuert": "Dieses Token wurde schon erneuert; es gilt nur noch bis zu seinem Ablauf.",
        "profil_unbekannt": "Profil {profil_id} gibt es nicht.",
        "profil_name": "Name: 1 bis 40 Zeichen.",
        "profil_farbe": "Farbe als #RRGGBB.",
        "profil_symbol": "Symbol: 1 bis 32 Zeichen aus a-z, 0-9, _ und -.",
        "profil_pin": "PIN: 4 bis 8 Ziffern.",
        "profil_standard": "Das Standardprofil laesst sich nicht loeschen; erst ein anderes zum Standard machen.",
        "profil_standard_wechseln": "Standard gibt man ab, indem man ein anderes Profil zum Standard macht.",
        "pin_falsch": "PIN fuer das Profil {profil} ist falsch.",
        "pin_gesperrt": "Zu viele falsche PINs; in {sekunden} Sekunden wieder versuchen.",
        "schon_eingerichtet": "Der Server ist schon eingerichtet; weitere Zugaenge ueber Kopplung oder POST /tokens.",
        "nur_lokales_netz": "Einrichten geht nur aus dem eigenen Netz (Anfrage von {adresse}).",
        "keine_aktualisierung": "Fassung {version} wird im Aktualisierungskanal nicht angeboten.",
        "aktualisierung_laeuft": "Eine Aktualisierung laeuft schon ({schritt}).",
        "aktualisierung_kanal_aus": "Kein Aktualisierungskanal eingestellt (aktualisierungKanal).",
        "kanal_zertifikat_unbekannt": "Der Kanal {rechner} zeigt ein Zertifikat, dem dieser Server nicht traut (Fingerabdruck {fingerabdruck}). Den Fingerabdruck beim Betreiber des Kanals erfragen und im Web-Client unter Server, Aktualisierung, Zertifikat des Kanals bestaetigen, oder in der Konfiguration aktualisierungKanalFingerabdruck bzw. aktualisierungKanalCA setzen.",
        "kanal_zertifikat_gewechselt": "Der Kanal {rechner} zeigt einen anderen Schluessel als bestaetigt (jetzt {fingerabdruck}, bestaetigt {erwartet}). Hat sein Betreiber das Zertifikat erneuert, den neuen Fingerabdruck pruefen und bestaetigen; sonst nichts tun, jemand koennte sich als Kanal ausgeben.",
        "kanal_ca_passt_nicht": "Das Zertifikat des Kanals {rechner} besteht nicht gegen die CA-Datei {pfad} (Fingerabdruck {fingerabdruck}). CA-Datei und Namen in der Adresse des Kanals pruefen oder stattdessen aktualisierungKanalFingerabdruck setzen.",
        "kanal_ca_datei_fehlt": "CA-Datei des Kanals nicht lesbar: {pfad}. Pfad in aktualisierungKanalCA pruefen (der Server liest sie mit seinem eigenen Benutzer).",
        "kanal_tls_fehlgeschlagen": "Verschluesselte Verbindung zum Kanal gescheitert: {fehler}. Adresse in aktualisierungKanal pruefen.",
        "kanal_ohne_tls": "Der Kanal ist ohne TLS (http://); dort gibt es kein Zertifikat zu bestaetigen.",
        "kanal_vertrauen_konfiguration": "Das Vertrauen in den Kanal steht in der Konfiguration (aktualisierungKanalFingerabdruck bzw. aktualisierungKanalCA) und laesst sich nur dort aendern.",
        "kanal_fingerabdruck_passt_nicht": "Der Kanal zeigt jetzt den Fingerabdruck {jetzt}, nicht {fingerabdruck}. Nichts gespeichert; das Zertifikat neu ansehen.",
        "aktualisierung_stream_laeuft": "Nicht eingespielt: nach {minuten} Minuten Warten lief noch ein Stream. Spaeter erneut versuchen oder mit trotz_stream einspielen (der Neustart wird den Zuschauern angekuendigt).",
        "stream_laeuft": "Es laeuft noch ein Stream, und es wurde schon {minuten} Minuten gewartet. Spaeter erneut versuchen oder mit trotz_stream einspielen (der Neustart wird den Zuschauern angekuendigt).",
        "kanal_nicht_erreichbar": "Freigabeliste nicht lesbar: {grund}",
        "freigabe_ungueltig": "Freigabeliste ungueltig: {grund}",
        "laden_abgebrochen": "Laden des Archivs abgebrochen: {grund}",
        "pruefsumme_falsch": "SHA-256 des Archivs stimmt nicht (erwartet {erwartet}, erhalten {erhalten}).",
        "signatur_falsch": "Signatur des Archivs passt zu keinem Schluessel dieses Servers.",
        "einspielen_nicht_moeglich": "Der Server kann sich hier nicht selbst aktualisieren: {grund}",
        "einspielen_fehlgeschlagen": "Einspielen fehlgeschlagen, die vorige Fassung bleibt: {grund}",
        "neue_fassung_startet_nicht": "Die neue Fassung {version} startet nicht; zurueck auf die vorige.",
        "aktualisierung_neustart_noetig": "Fassung {version} ist eingesetzt und laeuft nach einem Neustart des Servers.",
        "aktualisierung_von_hand": "Archiv geprueft unter {pfad}; einspielen mit: {befehl}",
        "quelle_ueberschneidung": "{pfad} ueberschneidet sich mit der Quelle {quelle_id}.",
        "quelle_fest": "Quelle {quelle_id} steht in der Konfiguration und bleibt (konfiguration.json oder --quelle).",
        "anfragegrenze": "Zu viele Anfragen (hoechstens {je_sekunde} je Sekunde); in {sekunden} Sekunden wieder versuchen.",
        "altersfreigabe": "Fuer das Profil {profil} gesperrt (Altersfreigabe).",
        "altersfreigabe_titel": "Titel {titel_id} ist fuer dieses Profil gesperrt (Altersfreigabe).",
        "nur_geraet_oder_verwalten": "Nur das Geraet selbst oder ein Token mit 'verwalten' darf das.",
        "nur_geraet_selbst": "Den Zustand meldet nur das Geraet selbst (mit seinem Geraete-Token).",
        "mcp_aus": "MCP ist an diesem Server aus.",
        "kein_web_client": "Kein Web-Client eingerichtet (Konfiguration webOrdner).",
        "auftrag_schon_beendet": "{auftrag_id} ist schon {status}.",
        "auftrag_nicht_wiederholbar": "{auftrag_id} ist {status}; wiederholen geht nur nach fehler oder abgebrochen.",
        "datei_nicht_vom_titel": "Datei {datei_id} gehoert nicht zu {titel_id}.",
        "intern": "Interner Fehler",
        "intern_kodieren": "{was} nicht kodierbar",
        "kein_zufall": "Kein Zufall verfuegbar",
        "nur_methode": "nur {methode}",
        "token_ungueltig": "Token unbekannt, widerrufen oder abgelaufen",
        "zugang_ungueltig": "Zugang ungueltig, abgelaufen oder fuer eine andere Datei",
        "zugang_widerrufen": "Zugang widerrufen (Token gilt nicht mehr)",
        "etag_veraltet": "Titel {titel_id} wurde zwischenzeitlich geaendert (jetzt {etag}). Neu lesen und erneut senden.",
        "titel_gesperrt": "Bestaetigt. Zum Aendern gesperrt=false mitsenden.",
        "titel_gesperrt_am": "Bestaetigt am {am}. Zum Aendern gesperrt=false mitsenden.",
        "titel_gesperrt_von": "Bestaetigt von {von}. Zum Aendern gesperrt=false mitsenden.",
        "titel_gesperrt_am_von": "Bestaetigt am {am} von {von}. Zum Aendern gesperrt=false mitsenden.",
        "format_nicht_verfuegbar": "Format fuer diese Spur nicht verfuegbar (angeboten: {angeboten}).",
        "web_datei_fehlt": "Datei nicht gefunden",
        "poster_nicht_abrufbar": "Poster gerade nicht abrufbar: {grund}",
        "datei_nicht_lesbar_grund": "Datei {datei_id} ist nicht lesbar: {grund}",
        "auftrag_nicht_zugeteilt": "{auftrag_id} ist {status} oder bei einem anderen Umwandler; neu abholen",
        "auftrag_neu_vergeben": "{auftrag_id}: Empfang nicht rechtzeitig bestaetigt, der Auftrag wird neu vergeben; nicht weiterarbeiten",
        "kein_film_ohne_serie": "{titel_id} ist kein Film ohne Serie.",
        "verschiedene_tmdb": "{titel_a} und {titel_b} haben verschiedene TMDB-IDs ({wert_a} und {wert_b}).",
        "verschiedene_wikidata": "{titel_a} und {titel_b} haben verschiedene Wikidata-IDs ({wert_a} und {wert_b}).",
        "verschiedene_jahre": "{titel_a} und {titel_b} haben verschiedene Jahre ({wert_a} und {wert_b}).",
        "playlist_unbekannt": "Playlist {playlist} gibt es nicht.",
        "dvd_titel_unbekannt": "Titel {titel} gibt es im Abbild nicht.",
        "segment_unbekannt": "Segment {nummer} gibt es nicht.",
        "schluesselbild_fehlt": "Kein Schluesselbild fuer Segment {nummer}.",
        "schluesselbilder_zu_weit": "Segment {nummer}: Schluesselbilder zu weit auseinander.",
        "kein_ordner_im_abbild": "{pfad} ist kein Ordner im Abbild.",
        "kein_abbild_format": "Datei {datei_id} ist kein Abbild (weder UDF noch ISO 9660).",
        // HLS (`detail_code` bei `/hls/`)
        "hls_teil_unbekannt": "{name} gibt es unter /hls nicht.",
        "hls_kein_ton": "HLS nicht moeglich: keine Tonspur, die HLS traegt ({codecs}); Ton umwandeln lassen.",
        "hls_container_video": "HLS nicht moeglich: {container} mit {video}",
        "hls_video_codec": "HLS nicht moeglich: keine H.264- oder HEVC-Videospur",
        "hls_keine_cues": "HLS nicht moeglich: Datei ohne Cues (Schluesselbild-Index); mit mkvmerge neu schreiben",
        "hls_kein_ts": "HLS nicht moeglich: kein Transportstrom",
        "hls_kein_anfang": "HLS nicht moeglich: keine Parametersaetze oder kein Schluesselbild am Anfang",
        "hls_keine_schluesselbilder": "HLS nicht moeglich: keine Schluesselbilder",
        "hls_kein_bluray": "HLS nicht moeglich: kein Blu-ray-Abbild",
        "hls_playlist_leer": "HLS nicht moeglich: Playlist ohne PlayItems",
        "hls_winkel": "HLS nicht moeglich: Playlist mit Winkeln",
        "hls_ohne_ep_map": "HLS nicht moeglich: {clip}.clpi ohne EP-Map der Videospur",
        "hls_keine_einstiege": "HLS nicht moeglich: keine Einstiege in der EP-Map",
        // Titelstrom (`detail_code` bei `/titelstrom`)
        "titelstrom_playlist_leer": "kein Titelstrom: Playlist ohne PlayItems",
        "titelstrom_winkel": "kein Titelstrom: Playlist mit Winkeln",
        "titelstrom_verschachtelt": "kein Titelstrom: verschachtelte Zellen (Winkel oder nahtlose Verzweigung)",
        "titelstrom_ohne_zellen": "kein Titelstrom: Titel ohne Zellen",
        // Koerper (`detail_code` bei 400)
        "json_ungueltig": "kein gueltiges JSON",
        "json_feld_fehlt": "Feld {feld} fehlt",
        "json_falscher_typ": "Feld {feld}: falscher Typ",
        "json_wert_ungueltig": "Feld {feld}: ungueltiger Wert",
        // Gruende eines Feldfehlers (`detail_werte.meldung_code` bei `feld_ungueltig`)
        "bereich": "{von} bis {bis}",
        "bereich_sekunden": "{von} bis {bis} Sekunden",
        "laenge": "{von} bis {bis} Zeichen",
        "ganzzahl": "ganze Zahl erwartet",
        "ganzzahl_ab": "Ganzzahl ab {von} erwartet",
        "positive_zahl": "positive Zahl",
        "nicht_negativ": "nicht negativ",
        "sekunden_ab_null": "Sekunden ab 0",
        "wahrheitswert": "true oder false",
        "zeitpunkt": "Zeitpunkt nach RFC 3339",
        "vergangen": "liegt in der Vergangenheit",
        "eins_von": "eins von {werte}",
        "pfad_absolut": "absoluter Pfad erwartet",
        "kein_ordner": "{pfad} ist kein Ordner",
        "nicht_lesbar": "{pfad} ist fuer den Server nicht lesbar",
        "quelle_gesperrt": "{pfad} kann keine Quelle sein (Wurzel, Systemordner oder Datenverzeichnis des Servers)",
        "sicherung_ordner_ort": "{pfad}: Sicherungen nur auf einem Laufwerk unter /srv, /mnt, /media, /run/media (macOS /Volumes) oder im Datenverzeichnis",
        "sicherung_ordner_fehlt": "{pfad} fehlt (Platte eingehaengt?)",
        "sicherung_ordner_nur_lesbar": "{pfad} ist fuer den Dienst nur lesbar (systemd: ReadWritePaths im Drop-in, docs/betrieb.md)",
        "sicherung_ordner_schreiben": "{pfad}: kein Schreibrecht fuer den Server ({grund})",
        "nachtfenster_format": "Uhrzeit von-bis, etwa 23:00-06:30",
        "uhrzeit_format": "Uhrzeit HH:MM, etwa 03:30",
        "tmdb_schluessel_format": "TMDB-Schluessel: 16 bis 1024 Zeichen ohne Leerzeichen (API-Schluessel oder Lese-Token)",
        "fingerabdruck_format": "SHA-256 des Schluessels (SPKI) als Base64, 44 Zeichen",
        "eins_von_nicht": "{werte}, nicht {wert}",
        "wert_unbekannt": "{wert} unbekannt",
        "wert_unbekannt_bekannt": "{wert} unbekannt ({bekannt})",
        "gibt_es_nicht": "{id} gibt es nicht",
        "braucht": "{befehl} braucht {feld}",
        "cursor": "Cursor aus weiter",
        "stapel_titel_oder_serie": "titel_ids oder serie_id angeben, nicht beides",
        "staffel_ohne_serie": "staffel nur mit serie_id",
        "schon_umgewandelt": "Titel {titel_id} hat schon eine umgewandelte Fassung.",
        "cursor_heisst_nach": "die Fortsetzung heisst nach (Wert aus weiter der vorigen Seite)",
        "recht_unbekannt": "unbekanntes Recht {recht}",
        "mindestens_ein_recht": "mindestens ein Recht",
        "mindestens_zwei_titel": "mindestens zwei verschiedene Titel",
        "nur_idx": "nur idx (VobSub)",
        "sechs_ziffern": "sechs Ziffern",
        "nur_mit_status": "nur mit status {status}",
        "name_oder_faehigkeiten": "name oder faehigkeiten noetig",
        "serie_kennung": "TMDB-ID der Serie oder id aus GET /serien (ser-...)",
        "staffel_nummer": "Nummer der Staffel",
        "jahr_zahl": "Jahreszahl (vierstellig)",
        "jahr_reihenfolge": "jahr_von nicht nach jahr_bis",
        "fsk_stufe": "eine der Stufen {stufen}",
        "sortierung_wert": "eine von {werte}, mit - davor absteigend",
        "textsprache": "de oder en (auch ger, eng, deu, de-DE ...)",
        "wikidata_kennung": "Q gefolgt von Ziffern",
        "datei_oder_titel": "datei_id oder titel_id angeben",
        "auftrag_art_server": "der Server nimmt {arten} an",
        "kein_video": "Fassung hat kein Video",
        "bildrate_schon": "Fassung hat schon {bildrate} Bilder/s",
        "ziel_codec_fehlt": "Ziel-Codec fehlt, z. B. eac3, flac, pcm",
        "kein_ziel": "{codec} ist kein Ziel",
        "spurliste": "Liste von Spurnummern",
        "spur_unbekannt": "Spur {spur} gibt es nicht",
        "keine_spur_umwandeln": "keine Spur zum Umwandeln (DTS, DTS-HD, TrueHD)",
        "ergebnis_fehlt": "Ergebnis fehlt; erst PUT /auftraege/{auftrag_id}/ergebnis",
        "ergebnis_ist": "Ergebnis ist {ergebnis}",
        "ergebnis_schon_da": "Ergebnis ist schon da ({datei_id})",
        "original_weg": "Original ist nicht mehr im Katalog",
        "ergebnis_ohne_bildrate": "Ergebnis hat kein Video mit Bildrate",
        "ergebnis_bildrate": "Ergebnis hat {ist} statt {soll} Bilder/s",
        "ergebnis_ohne_codec": "Ergebnis hat keine {codec}-Spur",
        "kopf_nicht_lesbar": "Kopf nicht lesbar ({grund})",
        "teil_nicht_in_quelle": "{pfad}.teil liegt nicht in der Quelle",
        "pfad_relativ": "relativ zur Quelle, ohne . und ..",
        "pfad_ordner": "im Ordner des Originals ({ordner}) oder in {umwandlungen}",
        "pfad_endung": "Endung .{endung} wie ziel.container",
        "pfad_vorhanden": "{pfad} gibt es schon",
        "mehr_als_laenge": "Mehr Daten als Content-Length",
        "weniger_als_laenge": "{ist} statt {soll} Bytes",
        "ergebnis_nicht_geschrieben": "Ergebnis nicht geschrieben: {grund}",
        // Aushandeln (`Grund.text_code`, `Vorschlag.text_code`)
        "container_nicht_lesbar": "Container {container} kann das Geraet nicht lesen",
        "video_nicht_dekodierbar": "{codec} kann das Geraet nicht dekodieren",
        "aufloesung_zu_hoch": "{breite}x{hoehe} ueber {max_breite}x{max_hoehe}",
        "bildrate_zu_hoch": "{bildrate} Bilder/s ueber {max}",
        "hdr_rueckfall": "{hdr} wird als {als} gezeigt",
        "hdr_nicht_darstellbar": "HDR-Format {hdr} nicht darstellbar",
        "bitrate_zu_hoch": "{mbit} Mbit/s ueber {max_mbit} Mbit/s",
        "ton_nur_kern": "Spur {spur} ({codec}, {sprache}) nur als {kern}-Kern",
        "ton_nicht_abspielbar": "Spur {spur} ({codec}, {sprache}) nicht abspielbar",
        "ton_eingeschraenkt": "Spur {spur} ({codec}, {sprache}) nur eingeschraenkt abspielbar (kein Begleitton)",
        "ton_fehlt_hls": "Sprache {sprache} fehlt im HLS (nur {codecs})",
        "kein_ton_abspielbar": "Keine Tonspur abspielbar ({codecs})",
        "keine_wunschsprache": "Keine abspielbare Tonspur in {sprachen}",
        "untertitel_nicht_im_remux": "{anzahl} Untertitelspur(en) nicht im HLS-Remux",
        "untertitel_nicht_darstellbar": "{anzahl} Untertitelspur(en) nicht darstellbar ({formate})",
        "kein_speicherort": "Kein Speicherort erreichbar",
        "dv_nur_im_original": "Dolby Vision nur im Original",
        "vorschlag_ton_umwandeln": "Ton von {datei_id} nach {codec} umwandeln lassen (Auftrag ton_umwandeln).",
        "vorschlag_video_umwandeln": "Video von {datei_id} nach {codec} umwandeln lassen (das Geraet kann MPEG-2 nicht)",
        "vorschlag_quelle_pruefen": "Keine Fassung erreichbar; ist die Quelle eingehaengt?",
        "vorschlag_glaetten": "Fassung mit {bildrate} Bildern/s von {datei_id} rechnen lassen (Auftrag glaetten).",
        // Pruefberichte (`detail_code` bei `PUT /titel/{id}/pruefberichte`)
        "pruefbericht_menues": "menues muss nicht_geprueft sein: Disc-Menues spielt der Server nicht ab.",
        "pruefbericht_bestanden_mit_abweichungen": "ergebnis bestanden, aber {anzahl} Abweichung(en).",
        "pruefbericht_ohne_abweichung": "ergebnis abweichungen, aber keine Abweichung angegeben.",
        // Pruefliste (`grund_code`)
        "nur_dateiname": "Nur Dateiname bekannt",
        "nur_dateiname_ohne_jahr": "Nur Dateiname bekannt, ohne Jahr",
        "keine_identitaet": "Keine belastbare Identitaet",
        "vorschlag_unpassend": "Vorschlag mit {anzahl} unpassenden Belegen",
        "vorschlag_unbestaetigt": "Vorschlag (Herkunft {herkunft}), Bestaetigung fehlt",
        "gleiche_id_anderer_name": "Gleiche {ids}, anderer Dateiname",
        // Kandidaten der Pruefliste (`kandidaten[].gruende[].text_code`)
        "kandidat_ueber_kennung": "Ueber die bekannte Kennung gefunden",
        "kandidat_titel_gleich": "Titel gleich",
        "kandidat_titel_aehnlich": "Titel aehnlich",
        "kandidat_jahr_gleich": "Jahr {jahr} wie erwartet",
        "kandidat_jahr_nah": "Jahr {jahr} statt {erwartet}, ein Jahr daneben",
        "kandidat_jahr_anders": "Jahr {jahr} statt {erwartet}",
        "kandidat_laufzeit_passt": "Laufzeit {minuten} min passt zur Datei",
        "kandidat_laufzeit_anders": "Laufzeit {minuten} min, die Datei hat {datei_minuten} min",
        "kandidat_tmdb_kennung": "Mit TMDB-Kennung",
        "kandidat_ist_serie": "Eine Serie, gesucht ist ein Film",
        "kandidat_ist_film": "Ein Film, gesucht ist eine Serie",
        "kandidat_suchtext": "Gefunden ueber den kuerzeren Suchtext {suchtext}",
        "kandidat_einziger_gleicher": "Als einziger gleich benannt; {anzahl} weitere heissen nur aehnlich",
        // Belege (`wert_code`)
        "folgen_nicht_eindeutig": "{anzahl} Folgen in einer Datei, Aufteilung nach Disc-Stuecken nicht eindeutig",
        "ganze_staffel": "ganze Staffel in einer Datei, Folgen offen",
        "disc_stueck": "Stueck {nummer}, {playlist}",
        // Hinweise an Belegen (`hinweis_code`)
        "laufzeit_andere_fassung": "Andere Fassung moeglich: die Datei laeuft {minuten} min ({prozent} %) laenger",
        "laufzeit_teile": "Teil einer Fassung: {teile} Teile laufen zusammen {minuten} min",
        // Auftraege (`meldung_code`)
        "wartet_auf_umwandler": "Wartet auf einen Umwandler",
        "wartet_auf_nachtfenster": "Wartet auf das Nachtfenster ({von} bis {bis})",
        "video_umwandeln_nur_dvd": "video_umwandeln gibt es nur fuer DVD-Titel in einem Abbild",
        "video_schon": "Das Video ist schon {codec}",
        "begleitton_nicht_moeglich": "Kein Begleitton moeglich: {grund}",
        "begleitton_von_begleitton": "Eine Tondatei bekommt keinen Begleitton",
        "begleitton_nur_eac3": "Begleitton gibt es nur als E-AC-3",
        "begleitton_schon_da": "Begleitton gibt es schon ({datei_id})",
        "ziel_nicht_beschreibbar": "Der Server darf in {pfad} nicht schreiben; dort soll das Ergebnis hin (Rechte der Quelle pruefen, cinevia-server diagnose)",
        "begleitton_ergebnis": "Tondatei passt nicht zum Auftrag: {ist} statt {soll} E-AC-3-Spuren ohne Bild",
        "vorschaubild_nur_dvd": "vorschaubild gibt es nur fuer DVD-Titel in einem Abbild",
        "bild_nur_vorschaubild": "Ein Bild als Ergebnis nimmt nur ein Auftrag vorschaubild oder hintergrundbild an ({auftrag_id})",
        "hintergrundbild_nicht_moeglich": "Kein Standbild aus dieser Fassung moeglich: {grund}",
        "bild_nicht_quer": "Ein Hintergrund muss quer sein ({breite}x{hoehe})",
        "standbild_unbekannt": "Zu {titel_id} gibt es kein Standbild",
        "bild_ungueltig": "Kein JPEG oder zu gross (hoechstens {bytes} Bytes, {breite} Pixel)",
        "untertitel_erkennen_nur_datei": "untertitel_erkennen gibt es nur fuer Dateien, nicht fuer Fassungen in einem Abbild",
        "spur_kein_bild": "Spur {spur} ist {format}, kein Bilduntertitel (pgs, vobsub)",
        "sprachcode": "Sprachcode wie ger, de oder de-DE",
        "untertitel_nur_erkennen": "Eine Untertiteldatei als Ergebnis nimmt nur ein Auftrag untertitel_erkennen an ({auftrag_id})",
        "untertitel_erkannt": "Untertitel erkannt: {datei}",
        "untertitel_ungueltig": "Kein gueltiges WebVTT: {grund}",
        "untertitel_ablegen": "Untertiteldatei nicht abgelegt: {grund}",
        "dvd_unlesbar": "DVD nicht lesbar: {grund}",
        "dvd_titel_fehlt": "DVD-Titel {titel} gibt es im Abbild nicht",
        "dvd_titelstrom": "Titelstrom nicht moeglich: {grund}",
        "einreihung": "{neu} Auftraege video_umwandeln angelegt ({filme} Filme, {folgen} Folgen, {stunden} h Film), {uebrig} DVD-Titel bleiben",
        "einreihung_probe": "{neu} Auftraege video_umwandeln wuerden angelegt ({filme} Filme, {folgen} Folgen, {stunden} h Film), {uebrig} DVD-Titel blieben",
        "uebersprungen_auftrag_offen": "Auftrag {auftrag_id} ist offen ({status})",
        "uebersprungen_gleiche_datei": "Gleiche Datei wie {pfad} ({titel_id}), dort gezaehlt",
        "uebersprungen_nicht_gelesen": "Abbild ohne Fassung im Katalog (Kopf oder Technik nicht gelesen, oder wird noch geschrieben)",
        "uebersprungen_technik_fehlt": "Technik des Abbilds nicht gelesen, Video unbekannt",
        "uebersprungen_abbild_fehlt": "Abbild fehlt, nur die Sidecar ist da (verschoben oder geloescht)",
        "aufraeumen": "{verschoben} verwaiste Sidecars nach {ziel} verschoben, {titel} Titel entfernt, {bleibt} bleiben",
        "aufraeumen_probe": "{verschoben} verwaiste Sidecars kaemen nach {ziel}, {titel} Titel fielen weg, {bleibt} blieben",
        "aufraeumen_haengt": "Bleibt: an {titel_ids} haengt {haengt}",
        // GET /quellen/{id}/befunde (Server-Sitzung 34): Vorschlag je verwaiste Sidecar
        "befund_verschieben": "{kandidat} hat Namen und Groesse der fehlenden Datei: an {pfad} zurueckverschieben",
        "befund_neu_rechnen": "{kandidat} passt nur nach {passt}: Pruefsumme vergleichen, dann verschieben oder aufraeumen",
        "befund_behalten": "Keine passende Datei in den Quellen; an {titel_ids} haengt {haengt}: Datei zurueckbringen oder bewusst aufgeben",
        "befund_sidecar_verwaisen": "Keine Datei gleichen Namens oder gleicher Groesse in den Quellen: Sidecar nach {ziel} (aufraeumen)",
        "befund_begleitton_verwaist": "Tondatei passt nicht mehr zu {datei_id} ({grund}); sie bleibt liegen, von Hand loeschen",
        "wartet_auf_gleichzeitig": "Wartet, bis ein Umwandler frei ist (hoechstens {gleichzeitig} gleichzeitig)",
        "wartet_auf_tagesgrenze": "Wartet auf den naechsten Tag (hoechstens {je_tag} je Tag)",
        "wartet_auf_datei": "Wartet: Datei {datei_id} fehlt, wird verschoben oder ihre Quelle ist nicht erreichbar; beginnt, sobald sie wieder da ist",
        "auftraege_uebersicht": "{wartet} warten ({stunden} h Film), {laeuft} laufen, {fertig} fertig",
        "auftraege_uebersicht_zeit": "{wartet} warten ({stunden} h Film), {laeuft} laufen, {fertig} fertig; bei {geschwindigkeit}-facher Echtzeit {rechenstunden} h Rechenzeit",
        // Server-Sitzung 48: dazu offene Auftraege anderer Arten (der Teil fuer Video bleibt wortgleich)
        "auftraege_uebersicht_andere": "{wartet} warten ({stunden} h Film), {laeuft} laufen, {fertig} fertig; andere Arten: {andere_wartet} warten, {andere_laeuft} laufen ({arten})",
        "auftraege_uebersicht_zeit_andere": "{wartet} warten ({stunden} h Film), {laeuft} laufen, {fertig} fertig; bei {geschwindigkeit}-facher Echtzeit {rechenstunden} h Rechenzeit; andere Arten: {andere_wartet} warten, {andere_laeuft} laufen ({arten})",
        "scan_laeuft_schon": "Fuer Quelle {quelle_id} laeuft schon ein Scan ({auftrag_id}).",
        "ordner_unbekannt": "Ordner {pfad} gibt es in Quelle {quelle_id} nicht.",
        "unterordner": "Ein Ordner der Quelle, relativ, ohne . und .. und ohne Links",
        "scan_wartet": "Wartet auf das laufende Einlesen",
        "scan_liest": "Liest {quelle_id} ein{unterordner}",
        "scan_fertig": "{gesamt} Dateien gelesen, {neu} neu, {geaendert} geaendert, {entfernt} entfernt; {titel_neu} Titel neu, {titel_entfernt} entfernt",
        "scan_pruefsummen": "SHA-256: {fertig} von {gesamt} Dateien ({gb_fertig} von {gb_gesamt} GB)",
        "scan_pruefsummen_wartet": "SHA-256 wartet auf das Nachtfenster {nachtfenster} ({fertig} von {gesamt} Dateien fertig)",
        "scan_fertig_mit_pruefsummen": "{gesamt} Dateien gelesen, {neu} neu, {geaendert} geaendert, {entfernt} entfernt; {titel_neu} Titel neu, {titel_entfernt} entfernt. SHA-256 fuer {pruefsummen} Dateien, {uebersprungen} uebersprungen",
        "scan_fehler": "Einlesen fehlgeschlagen: {fehler}",
        "scan_neustart": "Der Server wurde waehrend des Einlesens beendet",
        // Vom Umwandler (`meldung_code` bei `fehler`, Werte dazu `einzelheiten`)
        "ergebnis_unstimmig": "Selbstpruefung des Ergebnisses: {anzahl} Befunde: {befunde}",
        "platz_knapp": "Platz knapp in {ordner}: {frei_gb} GB frei, mindestens {mindestens_gb} GB",
        "begleitton_pruefung": "Selbstpruefung des Begleittons nicht bestanden ({anzahl} Befunde): {grund}",
        "begleitton_geprueft": "Begleitton fertig, Selbstpruefung bestanden",
    ]

    /// Text zu `code` mit eingesetzten Werten; ohne Vorlage der Code selbst.
    public static func text(_ code: String, _ werte: [String: JSONWert]) -> String {
        guard let vorlage = deutsch[code] else { return code }
        var r = "", name = "", inName = false
        for z in vorlage {
            if z == "{" { inName = true; name = ""; continue }
            if z == "}", inName {
                if case let .text(c)? = werte[name + "_code"] {
                    var w: [String: JSONWert] = [:]
                    if case let .objekt(o)? = werte[name + "_werte"] { w = o }
                    r += text(c, w)
                } else { r += werte[name].map(Self.schreibe) ?? "{\(name)}" }
                inName = false
                continue
            }
            if inName { name.append(z) } else { r.append(z) }
        }
        return r
    }

    static func schreibe(_ w: JSONWert) -> String {
        switch w {
        case .null: ""
        case let .bool(b): b ? "ja" : "nein"
        case let .ganz(i): String(i)
        // Kommazahlen deutsch mit Komma ("12,5 GB"), wie der Web-Client (Liste 54 Punkt 5)
        case let .zahl(d): d.rounded() == d && abs(d) < 1e15 ? String(Int64(d))
            : String(String((d * 1000).rounded() / 1000).map { $0 == "." ? "," : $0 })
        case let .text(s): s
        case let .liste(l): l.map(schreibe).joined(separator: ", ")
        case .objekt: ""
        }
    }
}

# Meldungscodes

Texte, die der Server erzeugt, tragen neben dem deutschen Text einen stabilen Code und, wenn der
Text Werte enthaelt, die Werte als Objekt: `detail` mit `detail_code` und `detail_werte` (Fehler),
`text` mit `text_code` und `text_werte` (Gruende und Vorschlag im Aushandeln), `grund` mit
`grund_code` und `grund_werte` (Pruefliste, gleiche Filme), `wert` mit `wert_code` und `wert_werte`
(Belege, deren Wert ein Text des Servers ist), `meldung` mit `meldung_code` und `meldung_werte`
(Auftraege: Meldungen des Servers und Codes, die der Umwandler mit `PUT /auftraege/{id}/fortschritt`
schickt) und `felder[].meldung_code`.

Regeln fuer Clients: nach dem Code uebersetzen und `{name}` durch den Wert ersetzen (Listen mit
", " verbinden); ein unbekannter Code heisst: den deutschen Text zeigen. Codes behalten ihre
Bedeutung, neue kommen hinzu. Ist bei einem Fehler `detail_code` gleich `code`, gibt es (noch)
keine feinere Meldung. In `grund_werte` der Pruefliste steht zusaetzlich `vertrauen` (Prozent),
das der deutsche Text als ", Vertrauen n %" anhaengt. Ein `hinweis` einer Faehigkeitsregel steht
nur in `text` (in Klammern), nicht in den Werten. Zahlen stehen in den Werten als JSON-Zahl; der
deutsche Text schreibt Kommazahlen mit Komma (`12,5 GB`), Clients formatieren nach ihrer Sprache.

Teilmeldungen: Steht in den Werten neben `name` auch `name_code` (und `name_werte`), ist der Wert
selbst eine Meldung; Clients uebersetzen sie zuerst und setzen ihren Text fuer `{name}` ein. So
traegt `feld_ungueltig` den Grund als `meldung` mit `meldung_code` (z. B. `bereich` mit `von`, `bis`).
Werte namens `grund` in `poster_nicht_abrufbar`, `kopf_nicht_lesbar`, `datei_nicht_lesbar_grund`
und `ergebnis_nicht_geschrieben` sind Fehlertexte des Systems und bleiben unuebersetzt.

Diese Seite schreibt `FilmhortProtokoll/scripts/meldungen.py` aus `Meldung.swift`.


## Fehler (`detail_code`)

| Code | Deutsch | Werte |
|---|---|---|
| `titel_unbekannt` | Titel {titel_id} gibt es nicht. | `titel_id` |
| `kandidat_unbekannt` | Titel {titel_id} hat keinen Kandidaten {kandidat}. | `titel_id`, `kandidat` |
| `datei_unbekannt` | Datei {datei_id} gibt es nicht. | `datei_id` |
| `serie_unbekannt` | Serie {serie_id} gibt es nicht. | `serie_id` |
| `quelle_unbekannt` | Quelle {quelle_id} gibt es nicht. | `quelle_id` |
| `geraet_unbekannt` | Geraet {geraet_id} gibt es nicht. | `geraet_id` |
| `token_unbekannt` | Token {token_id} gibt es nicht. | `token_id` |
| `kopplung_unbekannt` | Kopplung {kopplung_id} gibt es nicht. | `kopplung_id` |
| `auftrag_unbekannt` | Auftrag {auftrag_id} gibt es nicht. | `auftrag_id` |
| `speicherort_unbekannt` | Datei {datei_id} hat keinen Speicherort {speicherort_id}. | `datei_id`, `speicherort_id` |
| `pfad_unbekannt` | Unbekannter Pfad {pfad} | `pfad` |
| `quelle_nicht_erreichbar` | Quelle {quelle_id} ist nicht erreichbar. | `quelle_id` |
| `datei_nicht_lesbar` | Datei {datei_id} ist nicht lesbar. | `datei_id` |
| `datei_fehlt` | Datei {datei_id} fehlt (verschoben oder geloescht); ihre Sidecar ist noch da. | `datei_id` |
| `datei_in_bewegung` | Datei {datei_id} liegt nicht mehr an ihrem Pfad; das Einlesen klaert in {sekunden} s, ob sie nur verschoben wurde. | `datei_id`, `sekunden` |
| `feld_ungueltig` | Feld {feld}: {meldung} | `feld`, `meldung` |
| `json_fehlt` | JSON-Koerper fehlt |  |
| `anfrage_zu_gross` | Anfrage groesser als {bytes} Bytes | `bytes` |
| `methode_nicht_erlaubt` | {methode} ist hier nicht erlaubt | `methode` |
| `token_fehlt` | Token fehlt (Authorization: Bearer ...) |  |
| `recht_noetig` | Fuer diese Aktion ist das Recht '{recht}' noetig. | `recht` |
| `code_falsch` | Code falsch, noch {versuche} Versuche. | `versuche` |
| `kopplung_abgeschlossen` | Kopplung {kopplung_id} ist schon abgeschlossen. Neu anfragen. | `kopplung_id` |
| `kopplung_verworfen` | Kopplung {kopplung_id} wurde nach zu vielen falschen Codes verworfen. Neu anfragen. | `kopplung_id` |
| `kopplung_abgelaufen` | Kopplung {kopplung_id} ist abgelaufen. Neu anfragen. | `kopplung_id` |
| `untertitelspur_unbekannt` | Untertitelspur {spur} gibt es in {datei_id} nicht. | `spur`, `datei_id` |
| `untertitelbild_unbekannt` | Bild {nummer} gibt es in Untertitelspur {spur} von {datei_id} nicht. | `nummer`, `spur`, `datei_id` |
| `untertitel_wird_gelesen` | Die Bilduntertitel von {datei_id} werden gerade gelesen ({prozent} %, {vor} davor); bitte nach Retry-After noch einmal fragen. | `datei_id`, `prozent`, `vor` |
| `nie_abgespielt` | Titel {titel_id} wurde noch nie abgespielt. | `titel_id` |
| `liste_unbekannt` | Liste {liste} gibt es nicht (bekannt: merkliste). | `liste` |
| `nicht_auf_liste` | Titel {titel_id} steht nicht auf der Liste {liste}. | `titel_id`, `liste` |
| `kein_abbild` | Datei {datei_id} ist kein Abbild. | `datei_id` |
| `keine_abbild_fassung` | Datei {datei_id} ist keine Fassung in einem Abbild. | `datei_id` |
| `im_abbild_unbekannt` | {pfad} gibt es im Abbild nicht. | `pfad` |
| `kein_bild` | Kein Bild {art} fuer {titel_id}. | `art`, `titel_id` |
| `kein_poster` | Kein Poster fuer {titel_id}. | `titel_id` |
| `kopplung_aus` | Kopplung ist an diesem Server abgeschaltet (pairingOffen). |  |
| `token_erneuert` | Dieses Token wurde schon erneuert; es gilt nur noch bis zu seinem Ablauf. |  |
| `profil_unbekannt` | Profil {profil_id} gibt es nicht. | `profil_id` |
| `profil_name` | Name: 1 bis 40 Zeichen. |  |
| `profil_farbe` | Farbe als #RRGGBB. |  |
| `profil_symbol` | Symbol: 1 bis 32 Zeichen aus a-z, 0-9, _ und -. |  |
| `profil_pin` | PIN: 4 bis 8 Ziffern. |  |
| `profil_standard` | Das Standardprofil laesst sich nicht loeschen; erst ein anderes zum Standard machen. |  |
| `profil_standard_wechseln` | Standard gibt man ab, indem man ein anderes Profil zum Standard macht. |  |
| `pin_falsch` | PIN fuer das Profil {profil} ist falsch. | `profil` |
| `pin_gesperrt` | Zu viele falsche PINs; in {sekunden} Sekunden wieder versuchen. | `sekunden` |
| `schon_eingerichtet` | Der Server ist schon eingerichtet; weitere Zugaenge ueber Kopplung oder POST /tokens. |  |
| `nur_lokales_netz` | Einrichten geht nur aus dem eigenen Netz (Anfrage von {adresse}). | `adresse` |
| `keine_aktualisierung` | Fassung {version} wird im Aktualisierungskanal nicht angeboten. | `version` |
| `aktualisierung_laeuft` | Eine Aktualisierung laeuft schon ({schritt}). | `schritt` |
| `aktualisierung_kanal_aus` | Kein Aktualisierungskanal eingestellt (aktualisierungKanal). |  |
| `kanal_zertifikat_unbekannt` | Der Kanal {rechner} zeigt ein Zertifikat, dem dieser Server nicht traut (Fingerabdruck {fingerabdruck}). Den Fingerabdruck beim Betreiber des Kanals erfragen und im Web-Client unter Server, Aktualisierung, Zertifikat des Kanals bestaetigen, oder in der Konfiguration aktualisierungKanalFingerabdruck bzw. aktualisierungKanalCA setzen. | `fingerabdruck`, `rechner` |
| `kanal_zertifikat_gewechselt` | Der Kanal {rechner} zeigt einen anderen Schluessel als bestaetigt (jetzt {fingerabdruck}, bestaetigt {erwartet}). Hat sein Betreiber das Zertifikat erneuert, den neuen Fingerabdruck pruefen und bestaetigen; sonst nichts tun, jemand koennte sich als Kanal ausgeben. | `erwartet`, `fingerabdruck`, `rechner` |
| `kanal_ca_passt_nicht` | Das Zertifikat des Kanals {rechner} besteht nicht gegen die CA-Datei {pfad} (Fingerabdruck {fingerabdruck}). CA-Datei und Namen in der Adresse des Kanals pruefen oder stattdessen aktualisierungKanalFingerabdruck setzen. | `fingerabdruck`, `pfad`, `rechner` |
| `kanal_ca_datei_fehlt` | CA-Datei des Kanals nicht lesbar: {pfad}. Pfad in aktualisierungKanalCA pruefen (der Server liest sie mit seinem eigenen Benutzer). | `pfad` |
| `kanal_tls_fehlgeschlagen` | Verschluesselte Verbindung zum Kanal gescheitert: {fehler}. Adresse in aktualisierungKanal pruefen. | `fehler` |
| `kanal_ohne_tls` | Der Kanal ist ohne TLS (http://); dort gibt es kein Zertifikat zu bestaetigen. |  |
| `kanal_vertrauen_konfiguration` | Das Vertrauen in den Kanal steht in der Konfiguration (aktualisierungKanalFingerabdruck bzw. aktualisierungKanalCA) und laesst sich nur dort aendern. |  |
| `kanal_fingerabdruck_passt_nicht` | Der Kanal zeigt jetzt den Fingerabdruck {jetzt}, nicht {fingerabdruck}. Nichts gespeichert; das Zertifikat neu ansehen. | `fingerabdruck`, `jetzt` |
| `aktualisierung_stream_laeuft` | Nicht eingespielt: nach {minuten} Minuten Warten lief noch ein Stream. Spaeter erneut versuchen oder mit trotz_stream einspielen (der Neustart wird den Zuschauern angekuendigt). | `minuten` |
| `stream_laeuft` | Es laeuft noch ein Stream, und es wurde schon {minuten} Minuten gewartet. Spaeter erneut versuchen oder mit trotz_stream einspielen (der Neustart wird den Zuschauern angekuendigt). | `minuten` |
| `kanal_nicht_erreichbar` | Freigabeliste nicht lesbar: {grund} | `grund` |
| `freigabe_ungueltig` | Freigabeliste ungueltig: {grund} | `grund` |
| `laden_abgebrochen` | Laden des Archivs abgebrochen: {grund} | `grund` |
| `pruefsumme_falsch` | SHA-256 des Archivs stimmt nicht (erwartet {erwartet}, erhalten {erhalten}). | `erwartet`, `erhalten` |
| `signatur_falsch` | Signatur des Archivs passt zu keinem Schluessel dieses Servers. |  |
| `einspielen_nicht_moeglich` | Der Server kann sich hier nicht selbst aktualisieren: {grund} | `grund` |
| `einspielen_fehlgeschlagen` | Einspielen fehlgeschlagen, die vorige Fassung bleibt: {grund} | `grund` |
| `neue_fassung_startet_nicht` | Die neue Fassung {version} startet nicht; zurueck auf die vorige. | `version` |
| `aktualisierung_neustart_noetig` | Fassung {version} ist eingesetzt und laeuft nach einem Neustart des Servers. | `version` |
| `aktualisierung_von_hand` | Archiv geprueft unter {pfad}; einspielen mit: {befehl} | `pfad`, `befehl` |
| `quelle_ueberschneidung` | {pfad} ueberschneidet sich mit der Quelle {quelle_id}. | `pfad`, `quelle_id` |
| `quelle_fest` | Quelle {quelle_id} steht in der Konfiguration und bleibt (konfiguration.json oder --quelle). | `quelle_id` |
| `anfragegrenze` | Zu viele Anfragen (hoechstens {je_sekunde} je Sekunde); in {sekunden} Sekunden wieder versuchen. | `je_sekunde`, `sekunden` |
| `altersfreigabe` | Fuer das Profil {profil} gesperrt (Altersfreigabe). | `profil` |
| `altersfreigabe_titel` | Titel {titel_id} ist fuer dieses Profil gesperrt (Altersfreigabe). | `titel_id` |
| `nur_geraet_oder_verwalten` | Nur das Geraet selbst oder ein Token mit 'verwalten' darf das. |  |
| `nur_geraet_selbst` | Den Zustand meldet nur das Geraet selbst (mit seinem Geraete-Token). |  |
| `mcp_aus` | MCP ist an diesem Server aus. |  |
| `kein_web_client` | Kein Web-Client eingerichtet (Konfiguration webOrdner). |  |
| `auftrag_schon_beendet` | {auftrag_id} ist schon {status}. | `auftrag_id`, `status` |
| `auftrag_nicht_wiederholbar` | {auftrag_id} ist {status}; wiederholen geht nur nach fehler oder abgebrochen. | `auftrag_id`, `status` |
| `datei_nicht_vom_titel` | Datei {datei_id} gehoert nicht zu {titel_id}. | `datei_id`, `titel_id` |
| `intern` | Interner Fehler |  |
| `intern_kodieren` | {was} nicht kodierbar | `was` |
| `kein_zufall` | Kein Zufall verfuegbar |  |
| `nur_methode` | nur {methode} | `methode` |
| `token_ungueltig` | Token unbekannt, widerrufen oder abgelaufen |  |
| `zugang_ungueltig` | Zugang ungueltig, abgelaufen oder fuer eine andere Datei |  |
| `zugang_widerrufen` | Zugang widerrufen (Token gilt nicht mehr) |  |
| `etag_veraltet` | Titel {titel_id} wurde zwischenzeitlich geaendert (jetzt {etag}). Neu lesen und erneut senden. | `titel_id`, `etag` |
| `titel_gesperrt` | Bestaetigt. Zum Aendern gesperrt=false mitsenden. |  |
| `titel_gesperrt_am` | Bestaetigt am {am}. Zum Aendern gesperrt=false mitsenden. | `am` |
| `titel_gesperrt_von` | Bestaetigt von {von}. Zum Aendern gesperrt=false mitsenden. | `von` |
| `titel_gesperrt_am_von` | Bestaetigt am {am} von {von}. Zum Aendern gesperrt=false mitsenden. | `am`, `von` |
| `format_nicht_verfuegbar` | Format fuer diese Spur nicht verfuegbar (angeboten: {angeboten}). | `angeboten` |
| `web_datei_fehlt` | Datei nicht gefunden |  |
| `poster_nicht_abrufbar` | Poster gerade nicht abrufbar: {grund} | `grund` |
| `datei_nicht_lesbar_grund` | Datei {datei_id} ist nicht lesbar: {grund} | `datei_id`, `grund` |
| `auftrag_nicht_zugeteilt` | {auftrag_id} ist {status} oder bei einem anderen Umwandler; neu abholen | `auftrag_id`, `status` |
| `auftrag_neu_vergeben` | {auftrag_id}: Empfang nicht rechtzeitig bestaetigt, der Auftrag wird neu vergeben; nicht weiterarbeiten | `auftrag_id`, `status` |
| `kein_film_ohne_serie` | {titel_id} ist kein Film ohne Serie. | `titel_id` |
| `verschiedene_tmdb` | {titel_a} und {titel_b} haben verschiedene TMDB-IDs ({wert_a} und {wert_b}). | `titel_a`, `titel_b`, `wert_a`, `wert_b` |
| `verschiedene_wikidata` | {titel_a} und {titel_b} haben verschiedene Wikidata-IDs ({wert_a} und {wert_b}). | `titel_a`, `titel_b`, `wert_a`, `wert_b` |
| `verschiedene_jahre` | {titel_a} und {titel_b} haben verschiedene Jahre ({wert_a} und {wert_b}). | `titel_a`, `titel_b`, `wert_a`, `wert_b` |
| `playlist_unbekannt` | Playlist {playlist} gibt es nicht. | `playlist` |
| `dvd_titel_unbekannt` | Titel {titel} gibt es im Abbild nicht. | `titel` |
| `segment_unbekannt` | Segment {nummer} gibt es nicht. | `nummer` |
| `schluesselbild_fehlt` | Kein Schluesselbild fuer Segment {nummer}. | `nummer` |
| `schluesselbilder_zu_weit` | Segment {nummer}: Schluesselbilder zu weit auseinander. | `nummer` |
| `kein_ordner_im_abbild` | {pfad} ist kein Ordner im Abbild. | `pfad` |
| `kein_abbild_format` | Datei {datei_id} ist kein Abbild (weder UDF noch ISO 9660). | `datei_id` |

## HLS (`detail_code` bei `/hls/`)

| Code | Deutsch | Werte |
|---|---|---|
| `hls_teil_unbekannt` | {name} gibt es unter /hls nicht. | `name` |
| `hls_kein_ton` | HLS nicht moeglich: keine Tonspur, die HLS traegt ({codecs}); Ton umwandeln lassen. | `codecs` |
| `hls_container_video` | HLS nicht moeglich: {container} mit {video} | `container`, `video` |
| `hls_video_codec` | HLS nicht moeglich: keine H.264- oder HEVC-Videospur |  |
| `hls_keine_cues` | HLS nicht moeglich: Datei ohne Cues (Schluesselbild-Index); mit mkvmerge neu schreiben |  |
| `hls_kein_ts` | HLS nicht moeglich: kein Transportstrom |  |
| `hls_kein_anfang` | HLS nicht moeglich: keine Parametersaetze oder kein Schluesselbild am Anfang |  |
| `hls_keine_schluesselbilder` | HLS nicht moeglich: keine Schluesselbilder |  |
| `hls_kein_bluray` | HLS nicht moeglich: kein Blu-ray-Abbild |  |
| `hls_playlist_leer` | HLS nicht moeglich: Playlist ohne PlayItems |  |
| `hls_winkel` | HLS nicht moeglich: Playlist mit Winkeln |  |
| `hls_ohne_ep_map` | HLS nicht moeglich: {clip}.clpi ohne EP-Map der Videospur | `clip` |
| `hls_keine_einstiege` | HLS nicht moeglich: keine Einstiege in der EP-Map |  |

## Titelstrom (`detail_code` bei `/titelstrom`)

| Code | Deutsch | Werte |
|---|---|---|
| `titelstrom_playlist_leer` | kein Titelstrom: Playlist ohne PlayItems |  |
| `titelstrom_winkel` | kein Titelstrom: Playlist mit Winkeln |  |
| `titelstrom_verschachtelt` | kein Titelstrom: verschachtelte Zellen (Winkel oder nahtlose Verzweigung) |  |
| `titelstrom_ohne_zellen` | kein Titelstrom: Titel ohne Zellen |  |

## Koerper (`detail_code` bei 400)

| Code | Deutsch | Werte |
|---|---|---|
| `json_ungueltig` | kein gueltiges JSON |  |
| `json_feld_fehlt` | Feld {feld} fehlt | `feld` |
| `json_falscher_typ` | Feld {feld}: falscher Typ | `feld` |
| `json_wert_ungueltig` | Feld {feld}: ungueltiger Wert | `feld` |

## Gruende eines Feldfehlers (`detail_werte.meldung_code` bei `feld_ungueltig`)

| Code | Deutsch | Werte |
|---|---|---|
| `bereich` | {von} bis {bis} | `von`, `bis` |
| `bereich_sekunden` | {von} bis {bis} Sekunden | `von`, `bis` |
| `laenge` | {von} bis {bis} Zeichen | `von`, `bis` |
| `ganzzahl` | ganze Zahl erwartet |  |
| `ganzzahl_ab` | Ganzzahl ab {von} erwartet | `von` |
| `positive_zahl` | positive Zahl |  |
| `nicht_negativ` | nicht negativ |  |
| `sekunden_ab_null` | Sekunden ab 0 |  |
| `wahrheitswert` | true oder false |  |
| `zeitpunkt` | Zeitpunkt nach RFC 3339 |  |
| `vergangen` | liegt in der Vergangenheit |  |
| `eins_von` | eins von {werte} | `werte` |
| `pfad_absolut` | absoluter Pfad erwartet |  |
| `kein_ordner` | {pfad} ist kein Ordner | `pfad` |
| `quelle_gesperrt` | {pfad} kann keine Quelle sein (Wurzel, Systemordner oder Datenverzeichnis des Servers) | `pfad` |
| `sicherung_ordner_ort` | {pfad}: Sicherungen nur auf einem Laufwerk unter /srv, /mnt, /media, /run/media (macOS /Volumes) oder im Datenverzeichnis | `pfad` |
| `sicherung_ordner_fehlt` | {pfad} fehlt (Platte eingehaengt?) | `pfad` |
| `sicherung_ordner_nur_lesbar` | {pfad} ist fuer den Dienst nur lesbar (systemd: ReadWritePaths im Drop-in, docs/betrieb.md) | `pfad` |
| `sicherung_ordner_schreiben` | {pfad}: kein Schreibrecht fuer den Server ({grund}) | `pfad`, `grund` |
| `nicht_lesbar` | {pfad} ist fuer den Server nicht lesbar | `pfad` |
| `nachtfenster_format` | Uhrzeit von-bis, etwa 23:00-06:30 |  |
| `uhrzeit_format` | Uhrzeit HH:MM, etwa 03:30 |  |
| `tmdb_schluessel_format` | TMDB-Schluessel: 16 bis 1024 Zeichen ohne Leerzeichen (API-Schluessel oder Lese-Token) | (Server-Sitzung 65) |
| `fingerabdruck_format` | SHA-256 des Schluessels (SPKI) als Base64, 44 Zeichen |  |
| `eins_von_nicht` | {werte}, nicht {wert} | `werte`, `wert` |
| `wert_unbekannt` | {wert} unbekannt | `wert` |
| `wert_unbekannt_bekannt` | {wert} unbekannt ({bekannt}) | `wert`, `bekannt` |
| `gibt_es_nicht` | {id} gibt es nicht | `id` |
| `braucht` | {befehl} braucht {feld} | `befehl`, `feld` |
| `cursor` | Cursor aus weiter |  |
| `stapel_titel_oder_serie` | titel_ids oder serie_id angeben, nicht beides |  |
| `staffel_ohne_serie` | staffel nur mit serie_id |  |
| `schon_umgewandelt` | Titel {titel_id} hat schon eine umgewandelte Fassung. | `titel_id` |
| `cursor_heisst_nach` | die Fortsetzung heisst nach (Wert aus weiter der vorigen Seite) |  |
| `recht_unbekannt` | unbekanntes Recht {recht} | `recht` |
| `mindestens_ein_recht` | mindestens ein Recht |  |
| `mindestens_zwei_titel` | mindestens zwei verschiedene Titel |  |
| `nur_idx` | nur idx (VobSub) |  |
| `sechs_ziffern` | sechs Ziffern |  |
| `nur_mit_status` | nur mit status {status} | `status` |
| `name_oder_faehigkeiten` | name oder faehigkeiten noetig |  |
| `serie_kennung` | TMDB-ID der Serie oder id aus GET /serien (ser-...) |  |
| `staffel_nummer` | Nummer der Staffel |  |
| `jahr_zahl` | Jahreszahl (vierstellig) |  |
| `jahr_reihenfolge` | jahr_von nicht nach jahr_bis |  |
| `fsk_stufe` | eine der Stufen {stufen} | `stufen` |
| `sortierung_wert` | eine von {werte}, mit - davor absteigend | `werte` |
| `textsprache` | de oder en (auch ger, eng, deu, de-DE ...) |  |
| `wikidata_kennung` | Q gefolgt von Ziffern |  |
| `datei_oder_titel` | datei_id oder titel_id angeben |  |
| `auftrag_art_server` | der Server nimmt {arten} an | `arten` |
| `kein_video` | Fassung hat kein Video |  |
| `bildrate_schon` | Fassung hat schon {bildrate} Bilder/s | `bildrate` |
| `ziel_codec_fehlt` | Ziel-Codec fehlt, z. B. eac3, flac, pcm |  |
| `kein_ziel` | {codec} ist kein Ziel | `codec` |
| `spurliste` | Liste von Spurnummern |  |
| `spur_unbekannt` | Spur {spur} gibt es nicht | `spur` |
| `keine_spur_umwandeln` | keine Spur zum Umwandeln (DTS, DTS-HD, TrueHD) |  |
| `ergebnis_fehlt` | Ergebnis fehlt; erst PUT /auftraege/{auftrag_id}/ergebnis | `auftrag_id` |
| `ergebnis_ist` | Ergebnis ist {ergebnis} | `ergebnis` |
| `ergebnis_schon_da` | Ergebnis ist schon da ({datei_id}) | `datei_id` |
| `original_weg` | Original ist nicht mehr im Katalog |  |
| `ergebnis_ohne_bildrate` | Ergebnis hat kein Video mit Bildrate |  |
| `ergebnis_bildrate` | Ergebnis hat {ist} statt {soll} Bilder/s | `ist`, `soll` |
| `ergebnis_ohne_codec` | Ergebnis hat keine {codec}-Spur | `codec` |
| `kopf_nicht_lesbar` | Kopf nicht lesbar ({grund}) | `grund` |
| `teil_nicht_in_quelle` | {pfad}.teil liegt nicht in der Quelle | `pfad` |
| `pfad_relativ` | relativ zur Quelle, ohne . und .. |  |
| `pfad_ordner` | im Ordner des Originals ({ordner}) oder in {umwandlungen} | `ordner`, `umwandlungen` |
| `pfad_endung` | Endung .{endung} wie ziel.container | `endung` |
| `pfad_vorhanden` | {pfad} gibt es schon | `pfad` |
| `mehr_als_laenge` | Mehr Daten als Content-Length |  |
| `weniger_als_laenge` | {ist} statt {soll} Bytes | `ist`, `soll` |
| `ergebnis_nicht_geschrieben` | Ergebnis nicht geschrieben: {grund} | `grund` |

## Aushandeln (`Grund.text_code`, `Vorschlag.text_code`)

| Code | Deutsch | Werte |
|---|---|---|
| `container_nicht_lesbar` | Container {container} kann das Geraet nicht lesen | `container` |
| `video_nicht_dekodierbar` | {codec} kann das Geraet nicht dekodieren | `codec` |
| `aufloesung_zu_hoch` | {breite}x{hoehe} ueber {max_breite}x{max_hoehe} | `breite`, `hoehe`, `max_breite`, `max_hoehe` |
| `bildrate_zu_hoch` | {bildrate} Bilder/s ueber {max} | `bildrate`, `max` |
| `hdr_rueckfall` | {hdr} wird als {als} gezeigt | `hdr`, `als` |
| `hdr_nicht_darstellbar` | HDR-Format {hdr} nicht darstellbar | `hdr` |
| `bitrate_zu_hoch` | {mbit} Mbit/s ueber {max_mbit} Mbit/s | `mbit`, `max_mbit` |
| `ton_nur_kern` | Spur {spur} ({codec}, {sprache}) nur als {kern}-Kern | `spur`, `codec`, `sprache`, `kern` |
| `ton_nicht_abspielbar` | Spur {spur} ({codec}, {sprache}) nicht abspielbar | `spur`, `codec`, `sprache` |
| `ton_eingeschraenkt` | Spur {spur} ({codec}, {sprache}) nur eingeschraenkt abspielbar (kein Begleitton) | `spur`, `codec`, `sprache` |
| `ton_fehlt_hls` | Sprache {sprache} fehlt im HLS (nur {codecs}) | `sprache`, `codecs` |
| `kein_ton_abspielbar` | Keine Tonspur abspielbar ({codecs}) | `codecs` |
| `keine_wunschsprache` | Keine abspielbare Tonspur in {sprachen} | `sprachen` |
| `untertitel_nicht_im_remux` | {anzahl} Untertitelspur(en) nicht im HLS-Remux | `anzahl` |
| `untertitel_nicht_darstellbar` | {anzahl} Untertitelspur(en) nicht darstellbar ({formate}) | `anzahl`, `formate` |
| `kein_speicherort` | Kein Speicherort erreichbar |  |
| `dv_nur_im_original` | Dolby Vision nur im Original |  |
| `vorschlag_ton_umwandeln` | Ton von {datei_id} nach {codec} umwandeln lassen (Auftrag ton_umwandeln). | `datei_id`, `codec` |
| `vorschlag_video_umwandeln` | Video von {datei_id} nach {codec} umwandeln lassen (das Geraet kann MPEG-2 nicht) | `datei_id`, `codec` |
| `vorschlag_quelle_pruefen` | Keine Fassung erreichbar; ist die Quelle eingehaengt? |  |
| `vorschlag_glaetten` | Fassung mit {bildrate} Bildern/s von {datei_id} rechnen lassen (Auftrag glaetten). | `bildrate`, `datei_id` |

## Pruefberichte (`detail_code` bei `PUT /titel/{id}/pruefberichte`)

| Code | Deutsch | Werte |
|---|---|---|
| `pruefbericht_menues` | menues muss nicht_geprueft sein: Disc-Menues spielt der Server nicht ab. |  |
| `pruefbericht_bestanden_mit_abweichungen` | ergebnis bestanden, aber {anzahl} Abweichung(en). | `anzahl` |
| `pruefbericht_ohne_abweichung` | ergebnis abweichungen, aber keine Abweichung angegeben. |  |

## Pruefliste (`grund_code`)

| Code | Deutsch | Werte |
|---|---|---|
| `nur_dateiname` | Nur Dateiname bekannt |  |
| `nur_dateiname_ohne_jahr` | Nur Dateiname bekannt, ohne Jahr |  |
| `keine_identitaet` | Keine belastbare Identitaet |  |
| `vorschlag_unpassend` | Vorschlag mit {anzahl} unpassenden Belegen | `anzahl` |
| `vorschlag_unbestaetigt` | Vorschlag (Herkunft {herkunft}), Bestaetigung fehlt | `herkunft` |
| `gleiche_id_anderer_name` | Gleiche {ids}, anderer Dateiname | `ids` |

## Kandidaten der Pruefliste (`kandidaten[].gruende[].text_code`)

| Code | Deutsch | Werte |
|---|---|---|
| `kandidat_ueber_kennung` | Ueber die bekannte Kennung gefunden |  |
| `kandidat_titel_gleich` | Titel gleich |  |
| `kandidat_titel_aehnlich` | Titel aehnlich |  |
| `kandidat_jahr_gleich` | Jahr {jahr} wie erwartet | `jahr` |
| `kandidat_jahr_nah` | Jahr {jahr} statt {erwartet}, ein Jahr daneben | `jahr`, `erwartet` |
| `kandidat_jahr_anders` | Jahr {jahr} statt {erwartet} | `jahr`, `erwartet` |
| `kandidat_laufzeit_passt` | Laufzeit {minuten} min passt zur Datei | `minuten` |
| `kandidat_laufzeit_anders` | Laufzeit {minuten} min, die Datei hat {datei_minuten} min | `minuten`, `datei_minuten` |
| `kandidat_tmdb_kennung` | Mit TMDB-Kennung |  |
| `kandidat_ist_serie` | Eine Serie, gesucht ist ein Film |  |
| `kandidat_ist_film` | Ein Film, gesucht ist eine Serie |  |
| `kandidat_suchtext` | Gefunden ueber den kuerzeren Suchtext {suchtext} | `suchtext` |
| `kandidat_einziger_gleicher` | Als einziger gleich benannt; {anzahl} weitere heissen nur aehnlich | `anzahl` |

## Belege (`wert_code`)

| Code | Deutsch | Werte |
|---|---|---|
| `folgen_nicht_eindeutig` | {anzahl} Folgen in einer Datei, Aufteilung nach Disc-Stuecken nicht eindeutig | `anzahl` |
| `ganze_staffel` | ganze Staffel in einer Datei, Folgen offen |  |
| `disc_stueck` | Stueck {nummer}, {playlist} | `nummer`, `playlist` |

## Hinweise an Belegen (`hinweis_code`)

| Code | Deutsch | Werte |
|---|---|---|
| `laufzeit_andere_fassung` | Andere Fassung moeglich: die Datei laeuft {minuten} min ({prozent} %) laenger | `minuten`, `prozent` (Server-Sitzung 59); `fassung` (Fassungswort im Namen, wenn es den Hinweis ueber 8 % hinaus traegt, Server-Sitzung 65) |
| `laufzeit_teile` | Teil einer Fassung: {teile} Teile laufen zusammen {minuten} min | `teile`, `minuten`; am Beleg mit `passt: true` (Disc 1 und 2 zusammen gegen die Laufzeit, Server-Sitzung 65) |

## Auftraege (`meldung_code`)

| Code | Deutsch | Werte |
|---|---|---|
| `wartet_auf_umwandler` | Wartet auf einen Umwandler |  |
| `wartet_auf_nachtfenster` | Wartet auf das Nachtfenster ({von} bis {bis}) | `von`, `bis` |
| `video_umwandeln_nur_dvd` | video_umwandeln gibt es nur fuer DVD-Titel in einem Abbild |  |
| `video_schon` | Das Video ist schon {codec} | `codec` |
| `begleitton_nicht_moeglich` | Kein Begleitton moeglich: {grund} | `grund` |
| `begleitton_von_begleitton` | Eine Tondatei bekommt keinen Begleitton | |
| `begleitton_nur_eac3` | Begleitton gibt es nur als E-AC-3 | |
| `begleitton_schon_da` | Begleitton gibt es schon ({datei_id}) | `datei_id` |
| `ziel_nicht_beschreibbar` | Der Server darf in {pfad} nicht schreiben; dort soll das Ergebnis hin (Rechte der Quelle pruefen, cinevia-server diagnose) | `pfad` |
| `begleitton_ergebnis` | Tondatei passt nicht zum Auftrag: {ist} statt {soll} E-AC-3-Spuren ohne Bild | `ist`, `soll` |
| `vorschaubild_nur_dvd` | vorschaubild gibt es nur fuer DVD-Titel in einem Abbild |  |
| `bild_nur_vorschaubild` | Ein Bild als Ergebnis nimmt nur ein Auftrag vorschaubild oder hintergrundbild an ({auftrag_id}) | `auftrag_id` |
| `hintergrundbild_nicht_moeglich` | Kein Standbild aus dieser Fassung moeglich: {grund} (seit Server-Sitzung 73) | `grund` |
| `bild_nicht_quer` | Ein Hintergrund muss quer sein ({breite}x{hoehe}) (seit Server-Sitzung 73) | `breite`, `hoehe` |
| `standbild_unbekannt` | Zu {titel_id} gibt es kein Standbild (seit Server-Sitzung 73, Auftrag 68) | `titel_id` |
| `bild_ungueltig` | Kein JPEG oder zu gross (hoechstens {bytes} Bytes, {breite} Pixel) | `bytes`, `breite` |
| `untertitel_erkennen_nur_datei` | untertitel_erkennen gibt es nur fuer Dateien, nicht fuer Fassungen in einem Abbild |  |
| `spur_kein_bild` | Spur {spur} ist {format}, kein Bilduntertitel (pgs, vobsub) | `spur`, `format` |
| `sprachcode` | Sprachcode wie ger, de oder de-DE |  |
| `untertitel_nur_erkennen` | Eine Untertiteldatei als Ergebnis nimmt nur ein Auftrag untertitel_erkennen an ({auftrag_id}) | `auftrag_id` |
| `untertitel_erkannt` | Untertitel erkannt: {datei} | `datei` (Name der WebVTT-Datei neben der Datei der Fassung; Server-Sitzung 47) |
| `untertitel_ungueltig` | Kein gueltiges WebVTT: {grund} | `grund` |
| `untertitel_ablegen` | Untertiteldatei nicht abgelegt: {grund} | `grund` |
| `dvd_unlesbar` | DVD nicht lesbar: {grund} | `grund` |
| `dvd_titel_fehlt` | DVD-Titel {titel} gibt es im Abbild nicht | `titel` |
| `dvd_titelstrom` | Titelstrom nicht moeglich: {grund} | `grund` |
| `einreihung` | {neu} Auftraege video_umwandeln angelegt ({filme} Filme, {folgen} Folgen, {stunden} h Film), {uebrig} DVD-Titel bleiben | `neu`, `filme`, `folgen`, `stunden`, `uebrig` |
| `einreihung_probe` | {neu} Auftraege video_umwandeln wuerden angelegt ({filme} Filme, {folgen} Folgen, {stunden} h Film), {uebrig} DVD-Titel blieben | `neu`, `filme`, `folgen`, `stunden`, `uebrig` |
| `uebersprungen_auftrag_offen` | Auftrag {auftrag_id} ist offen ({status}) | `auftrag_id`, `status` |
| `uebersprungen_gleiche_datei` | Gleiche Datei wie {pfad} ({titel_id}), dort gezaehlt | `pfad`, `titel_id` |
| `uebersprungen_nicht_gelesen` | Abbild ohne Fassung im Katalog (Kopf oder Technik nicht gelesen, oder wird noch geschrieben) |  |
| `uebersprungen_technik_fehlt` | Technik des Abbilds nicht gelesen, Video unbekannt |  |
| `uebersprungen_abbild_fehlt` | Abbild fehlt, nur die Sidecar ist da (verschoben oder geloescht) |  |
| `aufraeumen` | {verschoben} verwaiste Sidecars nach {ziel} verschoben, {titel} Titel entfernt, {bleibt} bleiben | `verschoben`, `ziel`, `titel`, `bleibt` |
| `aufraeumen_probe` | {verschoben} verwaiste Sidecars kaemen nach {ziel}, {titel} Titel fielen weg, {bleibt} blieben | `verschoben`, `ziel`, `titel`, `bleibt` |
| `aufraeumen_haengt` | Bleibt: an {titel_ids} haengt {haengt} | `titel_ids`, `haengt` |
| `befund_verschieben` | {kandidat} hat Namen und Groesse der fehlenden Datei: an {pfad} zurueckverschieben | `kandidat`, `pfad` |
| `befund_neu_rechnen` | {kandidat} passt nur nach {passt}: Pruefsumme vergleichen, dann verschieben oder aufraeumen | `kandidat`, `passt` |
| `befund_behalten` | Keine passende Datei in den Quellen; an {titel_ids} haengt {haengt}: Datei zurueckbringen oder bewusst aufgeben | `titel_ids`, `haengt` |
| `befund_sidecar_verwaisen` | Keine Datei gleichen Namens oder gleicher Groesse in den Quellen: Sidecar nach {ziel} (aufraeumen) | `ziel` |
| `befund_begleitton_verwaist` | Tondatei passt nicht mehr zu {datei_id} ({grund}); sie bleibt liegen, von Hand loeschen | `datei_id`, `grund` (`fassung_weg`, `original_geaendert`, `ersetzt`) |
| `wartet_auf_gleichzeitig` | Wartet, bis ein Umwandler frei ist (hoechstens {gleichzeitig} gleichzeitig) | `gleichzeitig` |
| `wartet_auf_tagesgrenze` | Wartet auf den naechsten Tag (hoechstens {je_tag} je Tag) | `je_tag` |
| `wartet_auf_datei` | Wartet: Datei {datei_id} fehlt, wird verschoben oder ihre Quelle ist nicht erreichbar; beginnt, sobald sie wieder da ist | `datei_id` |
| `auftraege_uebersicht` | {wartet} warten ({stunden} h Film), {laeuft} laufen, {fertig} fertig | `wartet`, `stunden`, `laeuft`, `fertig` |
| `auftraege_uebersicht_zeit` | {wartet} warten ({stunden} h Film), {laeuft} laufen, {fertig} fertig; bei {geschwindigkeit}-facher Echtzeit {rechenstunden} h Rechenzeit | `wartet`, `stunden`, `laeuft`, `fertig`, `geschwindigkeit`, `rechenstunden` |
| `auftraege_uebersicht_andere` | {wartet} warten ({stunden} h Film), {laeuft} laufen, {fertig} fertig; andere Arten: {andere_wartet} warten, {andere_laeuft} laufen ({arten}) | `wartet`, `stunden`, `laeuft`, `fertig`, `andere_wartet`, `andere_laeuft`, `arten` |
| `auftraege_uebersicht_zeit_andere` | {wartet} warten ({stunden} h Film), {laeuft} laufen, {fertig} fertig; bei {geschwindigkeit}-facher Echtzeit {rechenstunden} h Rechenzeit; andere Arten: {andere_wartet} warten, {andere_laeuft} laufen ({arten}) | `wartet`, `stunden`, `laeuft`, `fertig`, `geschwindigkeit`, `rechenstunden`, `andere_wartet`, `andere_laeuft`, `arten` |
| `scan_laeuft_schon` | Fuer Quelle {quelle_id} laeuft schon ein Scan ({auftrag_id}). | `quelle_id`, `auftrag_id` |
| `ordner_unbekannt` | Ordner {pfad} gibt es in Quelle {quelle_id} nicht. | `pfad`, `quelle_id` |
| `unterordner` | Ein Ordner der Quelle, relativ, ohne . und .. und ohne Links |  |
| `scan_wartet` | Wartet auf das laufende Einlesen |  |
| `scan_liest` | Liest {quelle_id} ein{unterordner} | `quelle_id`, `unterordner` |
| `scan_fertig` | {gesamt} Dateien gelesen, {neu} neu, {geaendert} geaendert, {entfernt} entfernt; {titel_neu} Titel neu, {titel_entfernt} entfernt | `gesamt`, `neu`, `geaendert`, `entfernt`, `titel_neu`, `titel_entfernt` |
| `scan_pruefsummen` | SHA-256: {fertig} von {gesamt} Dateien ({gb_fertig} von {gb_gesamt} GB) | `fertig`, `gesamt`, `gb_fertig`, `gb_gesamt` |
| `scan_pruefsummen_wartet` | SHA-256 wartet auf das Nachtfenster {nachtfenster} ({fertig} von {gesamt} Dateien fertig) | `nachtfenster`, `fertig`, `gesamt` |
| `scan_fertig_mit_pruefsummen` | {gesamt} Dateien gelesen, {neu} neu, {geaendert} geaendert, {entfernt} entfernt; {titel_neu} Titel neu, {titel_entfernt} entfernt. SHA-256 fuer {pruefsummen} Dateien, {uebersprungen} uebersprungen | `gesamt`, `neu`, `geaendert`, `entfernt`, `titel_neu`, `titel_entfernt`, `pruefsummen`, `uebersprungen` |
| `scan_fehler` | Einlesen fehlgeschlagen: {fehler} | `fehler` |
| `scan_neustart` | Der Server wurde waehrend des Einlesens beendet |  |

## Vom Umwandler (`meldung_code` bei `fehler`, Werte dazu `einzelheiten`)

| Code | Deutsch | Werte |
|---|---|---|
| `ergebnis_unstimmig` | Selbstpruefung des Ergebnisses: {anzahl} Befunde: {befunde} | `anzahl`, `befunde` |
| `platz_knapp` | Platz knapp in {ordner}: {frei_gb} GB frei, mindestens {mindestens_gb} GB | `ordner`, `frei_gb`, `mindestens_gb` |
| `begleitton_pruefung` | Selbstpruefung des Begleittons nicht bestanden ({anzahl} Befunde): {grund} | `anzahl`, `grund`, `pruefung` (Kurzfassung) |
| `begleitton_geprueft` | Begleitton fertig, Selbstpruefung bestanden (bei `fertig`) | `pruefung` (Kurzfassung) |

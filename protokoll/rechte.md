# Rechte-Matrix

Jede Operation aus `openapi.yaml` mit der Anmeldung, die sie verlangt, und der erwarteten Antwort
ohne Token und mit einem Token, das genau ein Recht hat. "durch" heisst: weder 401 noch 403 (der
Status haengt dann vom Beispiel ab, etwa 404 fuer ein unbekanntes Objekt). Die Beispielpfade nennen
bei Geraeten und Tokens ein fremdes Objekt. Rechte schliessen einander nicht ein: auch `verwalten`
darf nur, was es ausdruecklich nennt. In openapi.yaml steht dasselbe je Operation als `x-recht`.

Pruefen: `RechtematrixTests` (Server, alle Zeilen mit jedem Recht, dazu Abgleich mit openapi.yaml)
und Pruefpunkt S50 (Pruef-CLI; schickt nur Anfragen, die abgewiesen werden muessen).
Diese Seite schreibt `Rechtematrix.markdown()` (FilmhortProtokoll); `FILMHORT_GOLDEN=schreiben swift test
--filter Rechtematrix` in FilmhortProtokoll erneuert sie.

| Methode | Pfad | Anmeldung | ohne Token | lesen | abspielen | steuern | pflegen | umwandeln | verwalten | messen | Hinweis |
|---|---|---|---|---|---|---|---|---|---|---|---|
| GET | `/server` | ohne Token | durch | durch | durch | durch | durch | durch | durch | durch |  |
| GET | `/gesundheit` | ohne Token | durch | durch | durch | durch | durch | durch | durch | durch | fuer Healthchecks; Anfragegrenze gilt |
| GET | `/metrics` | `messen` | 401 | 403 | 403 | 403 | 403 | 403 | 403 | durch | Prometheus-Textformat |
| POST | `/einrichtung` | ohne Token | durch | durch | durch | durch | durch | durch | durch | durch | nur solange kein Token mit verwalten existiert, nur aus dem eigenen Netz (sonst 409 bzw. 403) |
| GET | `/einrichtung/laufwerke` | `verwalten` | 401 | 403 | 403 | 403 | 403 | 403 | durch | 403 | eingehaengte Laufwerke mit Vorschlaegen fuer Quellen |
| GET | `/aktualisierung` | `verwalten` | 401 | 403 | 403 | 403 | 403 | 403 | durch | 403 | Kanal, verfuegbare Fassung, letzter Lauf |
| POST | `/aktualisierung/pruefen` | `verwalten` | 401 | 403 | 403 | 403 | 403 | 403 | durch | 403 | Freigabeliste jetzt lesen |
| POST | `/aktualisierung/einspielen` | `verwalten` | 401 | 403 | 403 | 403 | 403 | 403 | durch | 403 | laden, pruefen (SHA-256, Ed25519), einspielen; 409 ohne passende Fassung |
| GET | `/aktualisierung/kanal/zertifikat` | `verwalten` | 401 | 403 | 403 | 403 | 403 | 403 | durch | 403 | Zertifikat des Kanals zum Vergleichen; 409 ohne Kanal, 502 nicht erreichbar |
| PUT | `/aktualisierung/kanal/vertrauen` | `verwalten` | 401 | 403 | 403 | 403 | 403 | 403 | durch | 403 | dem Schluessel des Kanals trauen; 409 anderer Schluessel oder Konfiguration |
| DELETE | `/aktualisierung/kanal/vertrauen` | `verwalten` | 401 | 403 | 403 | 403 | 403 | 403 | durch | 403 | Vertrauen vom Web-Client entfernen |
| GET | `/pairing` | `verwalten` | 401 | 403 | 403 | 403 | 403 | 403 | durch | 403 | wartende Kopplungen mit Code, fuer die Web-Oberflaeche |
| POST | `/pairing` | ohne Token | durch | durch | durch | durch | durch | durch | durch | durch | Kopplung anfragen; Versuchsgrenze je Quelle |
| GET | `/pairing/{pairing_id}` | ohne Token | durch | durch | durch | durch | durch | durch | durch | durch |  |
| POST | `/pairing/{pairing_id}/bestaetigen` | ohne Token | durch | durch | durch | durch | durch | durch | durch | durch | Code statt Token |
| POST | `/pairing/{pairing_id}/freigeben` | `verwalten` | 401 | 403 | 403 | 403 | 403 | 403 | durch | 403 | Freigabe am Server, das Geraet bestaetigt selbst |
| GET | `/ich` | Token | 401 | durch | durch | durch | durch | durch | durch | durch |  |
| POST | `/ich/erneuern` | Token | 401 | durch | durch | durch | durch | durch | durch | durch |  |
| PATCH | `/ich` | `steuern` | 401 | 403 | 403 | durch | 403 | 403 | 403 | 403 | aktives Profil waehlen |
| GET | `/profile` | `lesen` | 401 | durch | 403 | 403 | 403 | 403 | 403 | 403 |  |
| POST | `/profile` | `pflegen` | 401 | 403 | 403 | 403 | durch | 403 | 403 | 403 |  |
| GET | `/profile/{profil_id}` | `lesen` | 401 | durch | 403 | 403 | 403 | 403 | 403 | 403 |  |
| PATCH | `/profile/{profil_id}` | `pflegen` | 401 | 403 | 403 | 403 | durch | 403 | 403 | 403 |  |
| DELETE | `/profile/{profil_id}` | `pflegen` | 401 | 403 | 403 | 403 | durch | 403 | 403 | 403 |  |
| GET | `/audit` | `verwalten` | 401 | 403 | 403 | 403 | 403 | 403 | durch | 403 |  |
| GET | `/tokens` | `verwalten` | 401 | 403 | 403 | 403 | 403 | 403 | durch | 403 |  |
| POST | `/tokens` | `verwalten` | 401 | 403 | 403 | 403 | 403 | 403 | durch | 403 |  |
| DELETE | `/tokens/{token_id}` | eigenes oder `verwalten` | 401 | 403 | 403 | 403 | 403 | 403 | durch | 403 | das eigene immer, fremde mit `verwalten` |
| GET | `/titel` | `lesen` | 401 | durch | 403 | 403 | 403 | 403 | 403 | 403 |  |
| GET | `/export` | `verwalten` | 401 | 403 | 403 | 403 | 403 | 403 | durch | 403 |  |
| GET | `/einstellungen` | `verwalten` | 401 | 403 | 403 | 403 | 403 | 403 | durch | 403 |  |
| PATCH | `/einstellungen` | `verwalten` | 401 | 403 | 403 | 403 | 403 | 403 | durch | 403 | Nachtfenster, Reihenfolge, Grenzen des Umwandlers |
| GET | `/genres` | `lesen` | 401 | durch | 403 | 403 | 403 | 403 | 403 | 403 |  |
| GET | `/serien` | `lesen` | 401 | durch | 403 | 403 | 403 | 403 | 403 | 403 |  |
| GET | `/serien/{serie_id}/folgen` | `lesen` | 401 | durch | 403 | 403 | 403 | 403 | 403 | 403 |  |
| GET | `/serien/{serie_id}/bilder/{bild_art}` | `lesen` | 401 | durch | 403 | 403 | 403 | 403 | 403 | 403 |  |
| GET | `/titel/{titel_id}` | `lesen` | 401 | durch | 403 | 403 | 403 | 403 | 403 | 403 |  |
| GET | `/titel/{titel_id}/identitaet` | `lesen` | 401 | durch | 403 | 403 | 403 | 403 | 403 | 403 |  |
| PUT | `/titel/{titel_id}/identitaet` | `pflegen` | 401 | 403 | 403 | 403 | durch | 403 | 403 | 403 |  |
| GET | `/titel/{titel_id}/pruefberichte` | `lesen` | 401 | durch | 403 | 403 | 403 | 403 | 403 | 403 |  |
| PUT | `/titel/{titel_id}/pruefberichte` | `pflegen` | 401 | 403 | 403 | 403 | durch | 403 | 403 | 403 |  |
| GET | `/titel/{titel_id}/fassungen` | `lesen` | 401 | durch | 403 | 403 | 403 | 403 | 403 | 403 |  |
| GET | `/titel/{titel_id}/bilder/{bild_art}` | `lesen` | 401 | durch | 403 | 403 | 403 | 403 | 403 | 403 |  |
| GET | `/titel/{titel_id}/kandidaten/{kandidat}/bild` | `lesen` | 401 | durch | 403 | 403 | 403 | 403 | 403 | 403 | Poster eines Kandidaten der Pruefliste |
| GET | `/pruefen` | `lesen` | 401 | durch | 403 | 403 | 403 | 403 | 403 | 403 |  |
| POST | `/pruefen/gleiche-filme` | `pflegen` | 401 | 403 | 403 | 403 | durch | 403 | 403 | 403 |  |
| GET | `/dateien/{datei_id}` | `lesen` | 401 | durch | 403 | 403 | 403 | 403 | 403 | 403 |  |
| GET | `/dateien/{datei_id}/stream` | `abspielen` | 401 | 403 | durch | 403 | 403 | 403 | 403 | 403 | auch mit Zugangs-URL (`?zugang=`) |
| HEAD | `/dateien/{datei_id}/stream` | `abspielen` | 401 | 403 | durch | 403 | 403 | 403 | 403 | 403 |  |
| GET | `/dateien/{datei_id}/inhalt/{innerer_pfad}` | `abspielen` | 401 | 403 | durch | 403 | 403 | 403 | 403 | 403 |  |
| GET | `/dateien/{datei_id}/titelstrom` | `abspielen` | 401 | 403 | durch | 403 | 403 | 403 | 403 | 403 |  |
| GET | `/dateien/{datei_id}/hls/{hls_pfad}` | `abspielen` | 401 | 403 | durch | 403 | 403 | 403 | 403 | 403 |  |
| GET | `/dateien/{datei_id}/untertitel` | `abspielen` | 401 | 403 | durch | 403 | 403 | 403 | 403 | 403 |  |
| GET | `/dateien/{datei_id}/untertitel/{spur}` | `abspielen` | 401 | 403 | durch | 403 | 403 | 403 | 403 | 403 |  |
| GET | `/dateien/{datei_id}/untertitel/{spur}/bilder/{nummer}` | `abspielen` | 401 | 403 | durch | 403 | 403 | 403 | 403 | 403 | PGS und VobSub aus MKV |
| GET | `/dateien/{datei_id}/kapitel` | `abspielen` | 401 | 403 | durch | 403 | 403 | 403 | 403 | 403 |  |
| GET | `/dateien/{datei_id}/versatz` | `lesen` | 401 | durch | 403 | 403 | 403 | 403 | 403 | 403 |  |
| PUT | `/dateien/{datei_id}/versatz` | `abspielen` | 401 | 403 | durch | 403 | 403 | 403 | 403 | 403 |  |
| GET | `/quellen` | `lesen` | 401 | durch | 403 | 403 | 403 | 403 | 403 | 403 | Quellen kommen aus der Konfiguration; wurzel nur mit pflegen oder verwalten |
| POST | `/quellen` | `verwalten` | 401 | 403 | 403 | 403 | 403 | 403 | durch | 403 | Ordner als Quelle aufnehmen, ohne Neustart |
| GET | `/quellen/{quelle_id}` | `lesen` | 401 | durch | 403 | 403 | 403 | 403 | 403 | 403 |  |
| DELETE | `/quellen/{quelle_id}` | `verwalten` | 401 | 403 | 403 | 403 | 403 | 403 | durch | 403 | nur mit POST /quellen aufgenommene (entfernbar), sonst 409 |
| GET | `/quellen/{quelle_id}/inhalt` | `verwalten` | 401 | 403 | 403 | 403 | 403 | 403 | durch | 403 | Dateien wie auf dem Datentraeger, mit Sidecar-Zustand |
| GET | `/quellen/{quelle_id}/befunde` | `verwalten` | 401 | 403 | 403 | 403 | 403 | 403 | durch | 403 | verwaiste Sidecars mit Kandidat und Vorschlag, nur lesend |
| GET | `/standbilder` | `verwalten` | 401 | 403 | 403 | 403 | 403 | 403 | durch | 403 | Standbilder aus eigenen Dateien, Standard nur ungepruefte |
| GET | `/standbilder/{titel_id}/bild` | `verwalten` | 401 | 403 | 403 | 403 | 403 | 403 | durch | 403 | Standbild auch vor der Freigabe |
| POST | `/standbilder/{titel_id}/freigeben` | `verwalten` | 401 | 403 | 403 | 403 | 403 | 403 | durch | 403 | Standbild als Hintergrund zeigen |
| POST | `/standbilder/{titel_id}/verwerfen` | `verwalten` | 401 | 403 | 403 | 403 | 403 | 403 | durch | 403 | Standbild loeschen, neuer Auftrag an anderer Stelle |
| POST | `/quellen/{quelle_id}/scannen` | `pflegen` | 401 | 403 | 403 | 403 | durch | 403 | 403 | 403 | Einlesen jetzt, 202 mit Auftrag art scan, 409 wenn schon einer laeuft |
| POST | `/quellen/{quelle_id}/aufraeumen` | `pflegen` | 401 | 403 | 403 | 403 | durch | 403 | 403 | 403 | verwaiste Sidecars nach .verwaist/, ?probe=1 zaehlt nur |
| POST | `/wiedergabe/aushandeln` | `abspielen` | 401 | 403 | durch | 403 | 403 | 403 | 403 | 403 |  |
| GET | `/geraete` | `lesen` | 401 | durch | 403 | 403 | 403 | 403 | 403 | 403 |  |
| GET | `/geraete/{geraet_id}` | `lesen` | 401 | durch | 403 | 403 | 403 | 403 | 403 | 403 |  |
| PATCH | `/geraete/{geraet_id}` | `lesen`, eigenes oder `verwalten` | 401 | 403 | 403 | 403 | 403 | 403 | 403 | 403 |  |
| DELETE | `/geraete/{geraet_id}` | `lesen`, eigenes oder `verwalten` | 401 | 403 | 403 | 403 | 403 | 403 | 403 | 403 |  |
| POST | `/geraete/{geraet_id}/wiedergabe` | `steuern` | 401 | 403 | 403 | durch | 403 | 403 | 403 | 403 |  |
| POST | `/geraete/{geraet_id}/befehle` | `steuern` | 401 | 403 | 403 | durch | 403 | 403 | 403 | 403 |  |
| PUT | `/geraete/{geraet_id}/zustand` | nur das Geraet selbst | 401 | 403 | 403 | 403 | 403 | 403 | 403 | 403 | meldet das Geraet selbst |
| GET | `/fortschritt` | `lesen` | 401 | durch | 403 | 403 | 403 | 403 | 403 | 403 |  |
| GET | `/fortschritt/{titel_id}` | `lesen` | 401 | durch | 403 | 403 | 403 | 403 | 403 | 403 |  |
| PUT | `/fortschritt/{titel_id}` | `abspielen` | 401 | 403 | durch | 403 | 403 | 403 | 403 | 403 |  |
| DELETE | `/fortschritt/{titel_id}` | `abspielen` | 401 | 403 | durch | 403 | 403 | 403 | 403 | 403 |  |
| GET | `/listen/{liste}` | `lesen` | 401 | durch | 403 | 403 | 403 | 403 | 403 | 403 |  |
| GET | `/listen/{liste}/{titel_id}` | `lesen` | 401 | durch | 403 | 403 | 403 | 403 | 403 | 403 |  |
| PUT | `/listen/{liste}/{titel_id}` | `abspielen` | 401 | 403 | durch | 403 | 403 | 403 | 403 | 403 |  |
| DELETE | `/listen/{liste}/{titel_id}` | `abspielen` | 401 | 403 | durch | 403 | 403 | 403 | 403 | 403 |  |
| GET | `/ereignisse` | `lesen` | 401 | durch | 403 | 403 | 403 | 403 | 403 | 403 |  |
| GET | `/auftraege` | `lesen` | 401 | durch | 403 | 403 | 403 | 403 | 403 | 403 |  |
| POST | `/auftraege` | `pflegen` | 401 | 403 | 403 | 403 | durch | 403 | 403 | 403 |  |
| GET | `/auftraege/{auftrag_id}` | `lesen` | 401 | durch | 403 | 403 | 403 | 403 | 403 | 403 |  |
| DELETE | `/auftraege/{auftrag_id}` | `pflegen` | 401 | 403 | 403 | 403 | durch | 403 | 403 | 403 |  |
| POST | `/auftraege/{auftrag_id}/wiederholen` | `pflegen` | 401 | 403 | 403 | 403 | durch | 403 | 403 | 403 | nach fehler oder abgebrochen neu anlegen |
| POST | `/auftraege/abholen` | `umwandeln` | 401 | 403 | 403 | 403 | 403 | durch | 403 | 403 |  |
| POST | `/auftraege/stapel` | `pflegen` | 401 | 403 | 403 | 403 | durch | 403 | 403 | 403 | ein Auftrag je Titel oder Folge einer Staffel |
| POST | `/auftraege/einreihen` | `pflegen` | 401 | 403 | 403 | 403 | durch | 403 | 403 | 403 | video_umwandeln fuer alle DVD-Titel, ?probe=1 zaehlt nur |
| GET | `/auftraege/uebersicht` | `lesen` | 401 | durch | 403 | 403 | 403 | 403 | 403 | 403 | Stand, Restzeit und Platz der Warteschlange |
| PUT | `/auftraege/{auftrag_id}/fortschritt` | `umwandeln` | 401 | 403 | 403 | 403 | 403 | durch | 403 | 403 |  |
| PUT | `/auftraege/{auftrag_id}/ergebnis` | `umwandeln` | 401 | 403 | 403 | 403 | 403 | durch | 403 | 403 |  |

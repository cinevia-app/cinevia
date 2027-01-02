import CineviaProtocol

extension LegacyV1 {
    /// German templates of the message codes: the texts of `/api/v1` responses and of the old MCP tool names.
    static let germanCatalog: [String: String] = [
        // Fehler (`detail_code`)
        "title_unknown": "Titel {title_id} gibt es nicht.",   // wire-compat for app build 18, remove after 2.0.0
        "candidate_unknown": "Titel {title_id} hat keinen Kandidaten {candidate}.",   // wire-compat for app build 18, remove after 2.0.0
        "file_unknown": "Datei {file_id} gibt es nicht.",   // wire-compat for app build 18, remove after 2.0.0
        "series_unknown": "Serie {series_id} gibt es nicht.",   // wire-compat for app build 18, remove after 2.0.0
        "source_unknown": "Quelle {source_id} gibt es nicht.",   // wire-compat for app build 18, remove after 2.0.0
        "device_unknown": "Geraet {device_id} gibt es nicht.",   // wire-compat for app build 18, remove after 2.0.0
        "token_unknown": "Token {token_id} gibt es nicht.",   // wire-compat for app build 18, remove after 2.0.0
        "pairing_unknown": "Kopplung {pairing_id} gibt es nicht.",   // wire-compat for app build 18, remove after 2.0.0
        "invitation_unknown": "Einladung {invitation_id} gibt es nicht.",   // wire-compat for app build 18, remove after 2.0.0
        "invitation_invalid": "Diese Einladung gilt nicht: falsch, abgelaufen oder schon benutzt. Bitte um eine neue.",   // wire-compat for app build 18, remove after 2.0.0
        "invitations_full": "Von diesem Geraet duerfen hoechstens {count} Einladungen gleichzeitig offen sein. Zieh eine zurueck oder warte, bis eine benutzt ist.",   // wire-compat for app build 18, remove after 2.0.0
        "invitation_not_waiting": "Unter der Einladung {invitation_id} wartet kein Geraet auf eine Freigabe.",   // wire-compat for app build 18, remove after 2.0.0
        "approval_pending": "Dieses Geraet muss noch vom Besitzer des Servers freigegeben werden.",   // wire-compat for app build 18, remove after 2.0.0
        "device_not_released": "Der Besitzer hat dieses Geraet nicht fuer unterwegs freigegeben.",   // wire-compat for app build 18, remove after 2.0.0
        "device_not_home": "Das geht nur mit einem zu Hause gekoppelten Geraet. Dieses kam mit einer Einladung oder ist nicht mehr gekoppelt.",   // wire-compat for app build 18, remove after 2.0.0
        "away_off": "Der Zugriff aus dem Internet ist an diesem Server nicht eingerichtet. Schalte ihn in der Web-Oberflaeche unter Koppeln ein und trage eine Adresse ein.",   // wire-compat for app build 18, remove after 2.0.0
        "away_check_off": "Der Test von aussen ist an diesem Server nicht eingerichtet (awayCheck).",   // wire-compat for app build 18, remove after 2.0.0
        "performance_busy": "Auf einem anderen Geraet laeuft schon eine Leistungspruefung. Versuche es in einer Minute noch einmal.",   // wire-compat for app build 18, remove after 2.0.0
        "performance_playing": "Gerade schaut jemand. Die Pruefung wuerde den Film stoeren und falsch messen; starte sie, wenn nichts laeuft.",   // wire-compat for app build 18, remove after 2.0.0
        "performance_run_unknown": "Diese Leistungspruefung ist beendet. Starte eine neue.",   // wire-compat for app build 18, remove after 2.0.0
        "performance_no_film": "In der Mediathek gibt es keine Filmdatei, die fuer die Pruefung gelesen werden kann.",   // wire-compat for app build 18, remove after 2.0.0
        "away_no_tls": "Der Zugriff aus dem Internet braucht TLS, und dieser Server laeuft ohne.",   // wire-compat for app build 18, remove after 2.0.0
        "away_port_busy": "Port {port} liess sich nicht oeffnen, wahrscheinlich benutzt ihn ein anderes Programm. Waehle einen anderen.",   // wire-compat for app build 18, remove after 2.0.0
        "away_port_range": "Der Port muss zwischen 1024 und 65535 liegen und darf nicht {port} sein, der normale Port dieses Servers.",   // wire-compat for app build 18, remove after 2.0.0
        "away_address": "Das ist kein Name und keine Adresse. Trage sie ohne https:// und ohne Pfad ein, zum Beispiel zuhause.example.org; hoechstens vier.",   // wire-compat for app build 18, remove after 2.0.0
        "away_address_local": "Diese Adresse gilt nur im Heimnetz. Gebraucht wird die deines Anschlusses im Internet oder sein DynDNS-Name.",   // wire-compat for app build 18, remove after 2.0.0
        "job_unknown": "Auftrag {job_id} gibt es nicht.",   // wire-compat for app build 18, remove after 2.0.0
        "location_unknown": "Datei {file_id} hat keinen Speicherort {location_id}.",   // wire-compat for app build 18, remove after 2.0.0
        "path_unknown": "Unbekannter Pfad {path}",   // wire-compat for app build 18, remove after 2.0.0
        "source_unreachable": "Quelle {source_id} ist nicht erreichbar.",   // wire-compat for app build 18, remove after 2.0.0
        "file_unreadable": "Datei {file_id} ist nicht lesbar.",   // wire-compat for app build 18, remove after 2.0.0
        "file_missing": "Datei {file_id} fehlt (verschoben oder geloescht); ihre Sidecar ist noch da.",   // wire-compat for app build 18, remove after 2.0.0
        "file_moving": "Datei {file_id} liegt nicht mehr an ihrem Pfad; das Einlesen klaert in {seconds} s, ob sie nur verschoben wurde.",   // wire-compat for app build 18, remove after 2.0.0
        "field_invalid": "Feld {field}: {message}",   // wire-compat for app build 18, remove after 2.0.0
        "json_missing": "JSON-Koerper fehlt",   // wire-compat for app build 18, remove after 2.0.0
        "request_too_large": "Anfrage groesser als {bytes} Bytes",   // wire-compat for app build 18, remove after 2.0.0
        "method_not_allowed": "{method} ist hier nicht erlaubt",   // wire-compat for app build 18, remove after 2.0.0
        "token_missing": "Token fehlt (Authorization: Bearer ...)",   // wire-compat for app build 18, remove after 2.0.0
        "permission_needed": "Fuer diese Aktion ist das Recht '{permission}' noetig.",   // wire-compat for app build 18, remove after 2.0.0
        "code_wrong": "Code falsch, noch {attempts} Versuche.",   // wire-compat for app build 18, remove after 2.0.0
        "pairing_completed": "Kopplung {pairing_id} ist schon abgeschlossen. Neu anfragen.",   // wire-compat for app build 18, remove after 2.0.0
        "pairing_discarded": "Kopplung {pairing_id} wurde nach zu vielen falschen Codes verworfen. Neu anfragen.",   // wire-compat for app build 18, remove after 2.0.0
        "pairing_timed_out": "Kopplung {pairing_id} ist abgelaufen. Neu anfragen.",   // wire-compat for app build 18, remove after 2.0.0
        "subtitle_track_unknown": "Untertitelspur {track} gibt es in {file_id} nicht.",   // wire-compat for app build 18, remove after 2.0.0
        "subtitle_image_unknown": "Bild {number} gibt es in Untertitelspur {track} von {file_id} nicht.",   // wire-compat for app build 18, remove after 2.0.0
        "subtitle_being_read": "Die Bilduntertitel von {file_id} werden gerade gelesen ({percent} %, {before} davor); bitte nach Retry-After noch einmal fragen.",   // wire-compat for app build 18, remove after 2.0.0
        "never_played": "Titel {title_id} wurde noch nie abgespielt.",   // wire-compat for app build 18, remove after 2.0.0
        "list_unknown": "Liste {list} gibt es nicht (bekannt: merkliste).",   // wire-compat for app build 18, remove after 2.0.0
        "not_on_list": "Titel {title_id} steht nicht auf der Liste {list}.",   // wire-compat for app build 18, remove after 2.0.0
        "no_disc_image": "Datei {file_id} ist kein Abbild.",   // wire-compat for app build 18, remove after 2.0.0
        "no_disc_image_variant": "Datei {file_id} ist keine Fassung in einem Abbild.",   // wire-compat for app build 18, remove after 2.0.0
        "in_disc_image_unknown": "{path} gibt es im Abbild nicht.",   // wire-compat for app build 18, remove after 2.0.0
        "no_image": "Kein Bild {kind} fuer {title_id}.",   // wire-compat for app build 18, remove after 2.0.0
        "no_poster": "Kein Poster fuer {title_id}.",   // wire-compat for app build 18, remove after 2.0.0
        "pairing_off": "Kopplung ist an diesem Server abgeschaltet (pairingOffen).",   // wire-compat for app build 18, remove after 2.0.0
        "token_renewed": "Dieses Token wurde schon erneuert; es gilt nur noch bis zu seinem Ablauf.",   // wire-compat for app build 18, remove after 2.0.0
        "profile_unknown": "Profil {profile_id} gibt es nicht.",   // wire-compat for app build 18, remove after 2.0.0
        "profile_name": "Name: 1 bis 40 Zeichen.",   // wire-compat for app build 18, remove after 2.0.0
        "profile_color": "Farbe als #RRGGBB.",   // wire-compat for app build 18, remove after 2.0.0
        "profile_symbol": "Symbol: 1 bis 32 Zeichen aus a-z, 0-9, _ und -.",   // wire-compat for app build 18, remove after 2.0.0
        "profile_pin": "PIN: 4 bis 8 Ziffern.",   // wire-compat for app build 18, remove after 2.0.0
        "profile_default": "Das Standardprofil laesst sich nicht loeschen; erst ein anderes zum Standard machen.",   // wire-compat for app build 18, remove after 2.0.0
        "profile_default_switch": "Standard gibt man ab, indem man ein anderes Profil zum Standard macht.",   // wire-compat for app build 18, remove after 2.0.0
        "child_not_default": "Ein Kinderprofil kann nicht das Standardprofil sein.",   // wire-compat for app build 18, remove after 2.0.0
        "kids_area_off": "Der Kinderbereich ist ausgeschaltet; er beginnt mit einer Eltern-PIN.",   // wire-compat for app build 18, remove after 2.0.0
        "child_hours": "Die Uhrzeiten brauchen die Form HH:MM, und das Ende muss nach dem Anfang liegen.",   // wire-compat for app build 18, remove after 2.0.0
        "kids_times_off": "Fuer dieses Kind sind keine Zeitregeln eingeschaltet.",   // wire-compat for app build 18, remove after 2.0.0
        "time_zone_unknown": "Unbekannte Zeitzone: {value}",   // wire-compat for app build 18, remove after 2.0.0
        "kids_over_amount": "Fuer heute ist Schluss. Morgen geht es weiter.",   // wire-compat for app build 18, remove after 2.0.0
        "kids_over_film": "Ein Film ist heute zu viel. Eine Folge passt noch.",   // wire-compat for app build 18, remove after 2.0.0
        "kids_over_hours": "Schauen geht von {from} bis {to} Uhr.",   // wire-compat for app build 18, remove after 2.0.0
        "parent_pin_needed": "Dafuer ist die Eltern-PIN noetig.",   // wire-compat for app build 18, remove after 2.0.0
        "parent_pin_wrong": "Die Eltern-PIN ist falsch.",   // wire-compat for app build 18, remove after 2.0.0
        "release_rule": "rule: released, hidden oder null.",   // wire-compat for app build 18, remove after 2.0.0
        "pin_wrong": "PIN fuer das Profil {profile} ist falsch.",   // wire-compat for app build 18, remove after 2.0.0
        "pin_locked": "Zu viele falsche PINs; in {seconds} Sekunden wieder versuchen.",   // wire-compat for app build 18, remove after 2.0.0
        "already_set_up": "Der Server ist schon eingerichtet; weitere Zugaenge ueber Kopplung oder POST /tokens.",   // wire-compat for app build 18, remove after 2.0.0
        "only_local_network": "Einrichten geht nur aus dem eigenen Netz (Anfrage von {address}).",   // wire-compat for app build 18, remove after 2.0.0
        "no_update": "Fassung {version} wird im Aktualisierungskanal nicht angeboten.",   // wire-compat for app build 18, remove after 2.0.0
        "update_running": "Eine Aktualisierung laeuft schon ({step}).",   // wire-compat for app build 18, remove after 2.0.0
        "update_channel_off": "Kein Aktualisierungskanal eingestellt (aktualisierungKanal).",   // wire-compat for app build 18, remove after 2.0.0
        "channel_certificate_unknown": "Der Kanal {computer} zeigt ein Zertifikat, dem dieser Server nicht traut (Fingerabdruck {fingerprint}). Den Fingerabdruck beim Betreiber des Kanals erfragen und im Web-Client unter Server, Aktualisierung, Zertifikat des Kanals bestaetigen, oder in der Konfiguration aktualisierungKanalFingerabdruck bzw. aktualisierungKanalCA setzen.",   // wire-compat for app build 18, remove after 2.0.0
        "channel_certificate_switched": "Der Kanal {computer} zeigt einen anderen Schluessel als bestaetigt (jetzt {fingerprint}, bestaetigt {expected}). Hat sein Betreiber das Zertifikat erneuert, den neuen Fingerabdruck pruefen und bestaetigen; sonst nichts tun, jemand koennte sich als Kanal ausgeben.",   // wire-compat for app build 18, remove after 2.0.0
        "channel_ca_mismatch": "Das Zertifikat des Kanals {computer} besteht nicht gegen die CA-Datei {path} (Fingerabdruck {fingerprint}). CA-Datei und Namen in der Adresse des Kanals pruefen oder stattdessen aktualisierungKanalFingerabdruck setzen.",   // wire-compat for app build 18, remove after 2.0.0
        "channel_ca_file_missing": "CA-Datei des Kanals nicht lesbar: {path}. Pfad in aktualisierungKanalCA pruefen (der Server liest sie mit seinem eigenen Benutzer).",   // wire-compat for app build 18, remove after 2.0.0
        "channel_tls_failed": "Verschluesselte Verbindung zum Kanal gescheitert: {error}. Adresse in aktualisierungKanal pruefen.",   // wire-compat for app build 18, remove after 2.0.0
        "channel_without_tls": "Der Kanal ist ohne TLS (http://); dort gibt es kein Zertifikat zu bestaetigen.",   // wire-compat for app build 18, remove after 2.0.0
        "channel_trust_configuration": "Das Vertrauen in den Kanal steht in der Konfiguration (aktualisierungKanalFingerabdruck bzw. aktualisierungKanalCA) und laesst sich nur dort aendern.",   // wire-compat for app build 18, remove after 2.0.0
        "channel_fingerprint_mismatch": "Der Kanal zeigt jetzt den Fingerabdruck {now}, nicht {fingerprint}. Nichts gespeichert; das Zertifikat neu ansehen.",   // wire-compat for app build 18, remove after 2.0.0
        "update_stream_running": "Nicht eingespielt: nach {minutes} Minuten Warten lief noch ein Stream. Spaeter erneut versuchen oder mit trotz_stream einspielen (der Neustart wird den Zuschauern angekuendigt).",   // wire-compat for app build 18, remove after 2.0.0
        "stream_running": "Es laeuft noch ein Stream, und es wurde schon {minutes} Minuten gewartet. Spaeter erneut versuchen oder mit trotz_stream einspielen (der Neustart wird den Zuschauern angekuendigt).",   // wire-compat for app build 18, remove after 2.0.0
        "channel_unreachable": "Freigabeliste nicht lesbar: {reason}",   // wire-compat for app build 18, remove after 2.0.0
        "approval_invalid": "Freigabeliste ungueltig: {reason}",   // wire-compat for app build 18, remove after 2.0.0
        "load_canceled": "Laden des Archivs abgebrochen: {reason}",   // wire-compat for app build 18, remove after 2.0.0
        "checksum_wrong": "SHA-256 des Archivs stimmt nicht (erwartet {expected}, erhalten {received}).",   // wire-compat for app build 18, remove after 2.0.0
        "signature_wrong": "Signatur des Archivs passt zu keinem Schluessel dieses Servers.",   // wire-compat for app build 18, remove after 2.0.0
        "install_not_possible": "Der Server kann sich hier nicht selbst aktualisieren: {reason}",   // wire-compat for app build 18, remove after 2.0.0
        "install_failed": "Einspielen fehlgeschlagen, die vorige Fassung bleibt: {reason}",   // wire-compat for app build 18, remove after 2.0.0
        "new_version_fails_to_start": "Die neue Fassung {version} startet nicht; zurueck auf die vorige.",   // wire-compat for app build 18, remove after 2.0.0
        "update_restart_needed": "Fassung {version} ist eingesetzt und laeuft nach einem Neustart des Servers.",   // wire-compat for app build 18, remove after 2.0.0
        "update_manual": "Archiv geprueft unter {path}; einspielen mit: {command}",   // wire-compat for app build 18, remove after 2.0.0
        "source_overlap": "{path} ueberschneidet sich mit der Quelle {source_id}.",   // wire-compat for app build 18, remove after 2.0.0
        "source_fixed": "Quelle {source_id} steht in der Konfiguration und bleibt (konfiguration.json oder --quelle).",   // wire-compat for app build 18, remove after 2.0.0
        "request_limit": "Zu viele Anfragen (hoechstens {per_second} je Sekunde); in {seconds} Sekunden wieder versuchen.",   // wire-compat for app build 18, remove after 2.0.0
        "age_rating": "Fuer das Profil {profile} gesperrt (Altersfreigabe).",   // wire-compat for app build 18, remove after 2.0.0
        "age_rating_title": "Titel {title_id} ist fuer dieses Profil gesperrt (Altersfreigabe).",   // wire-compat for app build 18, remove after 2.0.0
        "only_device_or_manage": "Nur das Geraet selbst oder ein Token mit 'verwalten' darf das.",   // wire-compat for app build 18, remove after 2.0.0
        "only_device_self": "Den Zustand meldet nur das Geraet selbst (mit seinem Geraete-Token).",   // wire-compat for app build 18, remove after 2.0.0
        "mcp_off": "MCP ist an diesem Server aus.",   // wire-compat for app build 18, remove after 2.0.0
        "no_web_client": "Kein Web-Client eingerichtet (Konfiguration webOrdner).",   // wire-compat for app build 18, remove after 2.0.0
        "job_already_finished": "{job_id} ist schon {status}.",   // wire-compat for app build 18, remove after 2.0.0
        "job_not_retryable": "{job_id} ist {status}; wiederholen geht nur nach fehler oder abgebrochen.",   // wire-compat for app build 18, remove after 2.0.0
        "file_not_from_title": "Datei {file_id} gehoert nicht zu {title_id}.",   // wire-compat for app build 18, remove after 2.0.0
        "internal": "Interner Fehler",   // wire-compat for app build 18, remove after 2.0.0
        "internal_encoding": "{what} nicht kodierbar",   // wire-compat for app build 18, remove after 2.0.0
        "no_random_source": "Kein Zufall verfuegbar",   // wire-compat for app build 18, remove after 2.0.0
        "only_method": "nur {method}",   // wire-compat for app build 18, remove after 2.0.0
        "token_invalid": "Token unbekannt, widerrufen oder abgelaufen",   // wire-compat for app build 18, remove after 2.0.0
        "access_invalid": "Zugang ungueltig, abgelaufen oder fuer eine andere Datei",   // wire-compat for app build 18, remove after 2.0.0
        "access_revoked": "Zugang widerrufen (Token gilt nicht mehr)",   // wire-compat for app build 18, remove after 2.0.0
        "etag_stale": "Titel {title_id} wurde zwischenzeitlich geaendert (jetzt {etag}). Neu lesen und erneut senden.",   // wire-compat for app build 18, remove after 2.0.0
        "title_locked": "Bestaetigt. Zum Aendern gesperrt=false mitsenden.",   // wire-compat for app build 18, remove after 2.0.0
        "title_locked_at": "Bestaetigt am {at}. Zum Aendern gesperrt=false mitsenden.",   // wire-compat for app build 18, remove after 2.0.0
        "title_locked_by": "Bestaetigt von {from}. Zum Aendern gesperrt=false mitsenden.",   // wire-compat for app build 18, remove after 2.0.0
        "title_locked_at_by": "Bestaetigt am {at} von {from}. Zum Aendern gesperrt=false mitsenden.",   // wire-compat for app build 18, remove after 2.0.0
        "format_not_available": "Format fuer diese Spur nicht verfuegbar (angeboten: {offered}).",   // wire-compat for app build 18, remove after 2.0.0
        "web_file_missing": "Datei nicht gefunden",   // wire-compat for app build 18, remove after 2.0.0
        "poster_not_fetchable": "Poster gerade nicht abrufbar: {reason}",   // wire-compat for app build 18, remove after 2.0.0
        "file_unreadable_reason": "Datei {file_id} ist nicht lesbar: {reason}",   // wire-compat for app build 18, remove after 2.0.0
        "job_not_assigned": "{job_id} ist {status} oder bei einem anderen Umwandler; neu abholen",   // wire-compat for app build 18, remove after 2.0.0
        "job_reassigned": "{job_id}: Empfang nicht rechtzeitig bestaetigt, der Auftrag wird neu vergeben; nicht weiterarbeiten",   // wire-compat for app build 18, remove after 2.0.0
        "no_movie_without_series": "{title_id} ist kein Film ohne Serie.",   // wire-compat for app build 18, remove after 2.0.0
        "different_tmdb": "{title_a} und {title_b} haben verschiedene TMDB-IDs ({value_a} und {value_b}).",   // wire-compat for app build 18, remove after 2.0.0
        "different_wikidata": "{title_a} und {title_b} haben verschiedene Wikidata-IDs ({value_a} und {value_b}).",   // wire-compat for app build 18, remove after 2.0.0
        "different_years": "{title_a} und {title_b} haben verschiedene Jahre ({value_a} und {value_b}).",   // wire-compat for app build 18, remove after 2.0.0
        "playlist_unknown": "Playlist {playlist} gibt es nicht.",   // wire-compat for app build 18, remove after 2.0.0
        "dvd_title_unknown": "Titel {title} gibt es im Abbild nicht.",   // wire-compat for app build 18, remove after 2.0.0
        "segment_unknown": "Segment {number} gibt es nicht.",   // wire-compat for app build 18, remove after 2.0.0
        "keyframe_missing": "Kein Schluesselbild fuer Segment {number}.",   // wire-compat for app build 18, remove after 2.0.0
        "keyframes_too_far": "Segment {number}: Schluesselbilder zu weit auseinander.",   // wire-compat for app build 18, remove after 2.0.0
        "no_folder_in_disc_image": "{path} ist kein Ordner im Abbild.",   // wire-compat for app build 18, remove after 2.0.0
        "no_disc_image_format": "Datei {file_id} ist kein Abbild (weder UDF noch ISO 9660).",   // wire-compat for app build 18, remove after 2.0.0
        // HLS (`detail_code` bei `/hls/`)
        "hls_part_unknown": "{name} gibt es unter /hls nicht.",   // wire-compat for app build 18, remove after 2.0.0
        "hls_no_audio": "HLS nicht moeglich: keine Tonspur, die HLS traegt ({codecs}); Ton umwandeln lassen.",   // wire-compat for app build 18, remove after 2.0.0
        "hls_container_video": "HLS nicht moeglich: {container} mit {video}",   // wire-compat for app build 18, remove after 2.0.0
        "hls_video_codec": "HLS nicht moeglich: keine H.264- oder HEVC-Videospur",   // wire-compat for app build 18, remove after 2.0.0
        "hls_no_cues": "HLS nicht moeglich: Datei ohne Cues (Schluesselbild-Index); mit mkvmerge neu schreiben",   // wire-compat for app build 18, remove after 2.0.0
        "hls_no_ts": "HLS nicht moeglich: kein Transportstrom",   // wire-compat for app build 18, remove after 2.0.0
        "hls_no_start": "HLS nicht moeglich: keine Parametersaetze oder kein Schluesselbild am Anfang",   // wire-compat for app build 18, remove after 2.0.0
        "hls_no_keyframes": "HLS nicht moeglich: keine Schluesselbilder",   // wire-compat for app build 18, remove after 2.0.0
        "hls_no_bluray": "HLS nicht moeglich: kein Blu-ray-Abbild",   // wire-compat for app build 18, remove after 2.0.0
        "hls_playlist_empty": "HLS nicht moeglich: Playlist ohne PlayItems",   // wire-compat for app build 18, remove after 2.0.0
        "hls_angle": "HLS nicht moeglich: Playlist mit Winkeln",   // wire-compat for app build 18, remove after 2.0.0
        "hls_without_ep_map": "HLS nicht moeglich: {clip}.clpi ohne EP-Map der Videospur",   // wire-compat for app build 18, remove after 2.0.0
        "hls_no_entries": "HLS nicht moeglich: keine Einstiege in der EP-Map",   // wire-compat for app build 18, remove after 2.0.0
        // Titelstrom (`detail_code` bei `/titelstrom`)
        "title_stream_playlist_empty": "kein Titelstrom: Playlist ohne PlayItems",   // wire-compat for app build 18, remove after 2.0.0
        "title_stream_angle": "kein Titelstrom: Playlist mit Winkeln",   // wire-compat for app build 18, remove after 2.0.0
        "title_stream_nested": "kein Titelstrom: verschachtelte Zellen (Winkel oder nahtlose Verzweigung)",   // wire-compat for app build 18, remove after 2.0.0
        "title_stream_without_cells": "kein Titelstrom: Titel ohne Zellen",   // wire-compat for app build 18, remove after 2.0.0
        // Koerper (`detail_code` bei 400)
        "json_invalid": "kein gueltiges JSON",   // wire-compat for app build 18, remove after 2.0.0
        "json_field_missing": "Feld {field} fehlt",   // wire-compat for app build 18, remove after 2.0.0
        "json_wrong_type": "Feld {field}: falscher Typ",   // wire-compat for app build 18, remove after 2.0.0
        "json_value_invalid": "Feld {field}: ungueltiger Wert",   // wire-compat for app build 18, remove after 2.0.0
        // Gruende eines Feldfehlers (`detail_werte.meldung_code` bei `feld_ungueltig`)
        "range_between": "{from} bis {to}",   // wire-compat for app build 18, remove after 2.0.0
        "range_seconds": "{from} bis {to} Sekunden",   // wire-compat for app build 18, remove after 2.0.0
        "length": "{from} bis {to} Zeichen",   // wire-compat for app build 18, remove after 2.0.0
        "integer": "ganze Zahl erwartet",   // wire-compat for app build 18, remove after 2.0.0
        "integer_from": "Ganzzahl ab {from} erwartet",   // wire-compat for app build 18, remove after 2.0.0
        "positive_number": "positive Zahl",   // wire-compat for app build 18, remove after 2.0.0
        "not_negative": "nicht negativ",   // wire-compat for app build 18, remove after 2.0.0
        "seconds_from_zero": "Sekunden ab 0",   // wire-compat for app build 18, remove after 2.0.0
        "boolean": "true oder false",   // wire-compat for app build 18, remove after 2.0.0
        "timestamp": "Zeitpunkt nach RFC 3339",   // wire-compat for app build 18, remove after 2.0.0
        "in_past": "liegt in der Vergangenheit",   // wire-compat for app build 18, remove after 2.0.0
        "one_of": "eins von {values}",   // wire-compat for app build 18, remove after 2.0.0
        "path_absolute": "absoluter Pfad erwartet",   // wire-compat for app build 18, remove after 2.0.0
        "no_folder": "{path} ist kein Ordner",   // wire-compat for app build 18, remove after 2.0.0
        "unreadable": "{path} ist fuer den Server nicht lesbar",   // wire-compat for app build 18, remove after 2.0.0
        "source_locked": "{path} kann keine Quelle sein (Wurzel, Systemordner oder Datenverzeichnis des Servers)",   // wire-compat for app build 18, remove after 2.0.0
        "backup_folder_location": "{path}: Sicherungen nur auf einem Laufwerk unter /srv, /mnt, /media, /run/media (macOS /Volumes) oder im Datenverzeichnis",   // wire-compat for app build 18, remove after 2.0.0
        "backup_folder_missing": "{path} fehlt (Platte eingehaengt?)",   // wire-compat for app build 18, remove after 2.0.0
        "backup_folder_read_only": "{path} ist fuer den Dienst nur lesbar (systemd: ReadWritePaths im Drop-in, docs/operations.md)",   // wire-compat for app build 18, remove after 2.0.0
        "backup_folder_write": "{path}: kein Schreibrecht fuer den Server ({reason})",   // wire-compat for app build 18, remove after 2.0.0
        "night_window_format": "Uhrzeit von-bis, etwa 23:00-06:30",   // wire-compat for app build 18, remove after 2.0.0
        "time_format": "Uhrzeit HH:MM, etwa 03:30",   // wire-compat for app build 18, remove after 2.0.0
        "tmdb_key_format": "TMDB-Schluessel: 16 bis 1024 Zeichen ohne Leerzeichen (API-Schluessel oder Lese-Token)",   // wire-compat for app build 18, remove after 2.0.0
        "fingerprint_format": "SHA-256 des Schluessels (SPKI) als Base64, 44 Zeichen",   // wire-compat for app build 18, remove after 2.0.0
        "not_one_of": "{values}, nicht {value}",   // wire-compat for app build 18, remove after 2.0.0
        "value_unknown": "{value} unbekannt",   // wire-compat for app build 18, remove after 2.0.0
        "value_unknown_known": "{value} unbekannt ({known})",   // wire-compat for app build 18, remove after 2.0.0
        "does_not_exist": "{id} gibt es nicht",   // wire-compat for app build 18, remove after 2.0.0
        "needs": "{command} braucht {field}",   // wire-compat for app build 18, remove after 2.0.0
        "cursor": "Cursor aus weiter",   // wire-compat for app build 18, remove after 2.0.0
        "batch_title_or_series": "titel_ids oder serie_id angeben, nicht beides",   // wire-compat for app build 18, remove after 2.0.0
        "season_without_series": "staffel nur mit serie_id",   // wire-compat for app build 18, remove after 2.0.0
        "already_converted": "Titel {title_id} hat schon eine umgewandelte Fassung.",   // wire-compat for app build 18, remove after 2.0.0
        "cursor_param_is_after": "die Fortsetzung heisst nach (Wert aus weiter der vorigen Seite)",   // wire-compat for app build 18, remove after 2.0.0
        "permission_unknown": "unbekanntes Recht {permission}",   // wire-compat for app build 18, remove after 2.0.0
        "at_least_one_permission": "mindestens ein Recht",   // wire-compat for app build 18, remove after 2.0.0
        "at_least_two_titles": "mindestens zwei verschiedene Titel",   // wire-compat for app build 18, remove after 2.0.0
        "only_idx": "nur idx (VobSub)",   // wire-compat for app build 18, remove after 2.0.0
        "six_digits": "sechs Ziffern",   // wire-compat for app build 18, remove after 2.0.0
        "only_with_status": "nur mit status {status}",   // wire-compat for app build 18, remove after 2.0.0
        "name_or_capabilities": "name oder faehigkeiten noetig",   // wire-compat for app build 18, remove after 2.0.0
        "series_id": "TMDB-ID der Serie oder id aus GET /serien (ser-...)",   // wire-compat for app build 18, remove after 2.0.0
        "season_number": "Nummer der Staffel",   // wire-compat for app build 18, remove after 2.0.0
        "year_number": "Jahreszahl (vierstellig)",   // wire-compat for app build 18, remove after 2.0.0
        "year_order": "jahr_von nicht nach jahr_bis",   // wire-compat for app build 18, remove after 2.0.0
        "fsk_level": "eine der Stufen {tiers}",   // wire-compat for app build 18, remove after 2.0.0
        "sort_value": "eine von {values}, mit - davor absteigend",   // wire-compat for app build 18, remove after 2.0.0
        "text_language": "de oder en (auch ger, eng, deu, de-DE ...)",   // wire-compat for app build 18, remove after 2.0.0
        "wikidata_id": "Q gefolgt von Ziffern",   // wire-compat for app build 18, remove after 2.0.0
        "file_or_title": "datei_id oder titel_id angeben",   // wire-compat for app build 18, remove after 2.0.0
        "job_kind_server": "der Server nimmt {kinds} an",   // wire-compat for app build 18, remove after 2.0.0
        "no_video": "Fassung hat kein Video",   // wire-compat for app build 18, remove after 2.0.0
        "frame_rate_already": "Fassung hat schon {frame_rate} Bilder/s",   // wire-compat for app build 18, remove after 2.0.0
        "target_codec_missing": "Ziel-Codec fehlt, z. B. eac3, flac, pcm",   // wire-compat for app build 18, remove after 2.0.0
        "no_target": "{codec} ist kein Ziel",   // wire-compat for app build 18, remove after 2.0.0
        "track_list": "Liste von Spurnummern",   // wire-compat for app build 18, remove after 2.0.0
        "track_unknown": "Spur {track} gibt es nicht",   // wire-compat for app build 18, remove after 2.0.0
        "no_track_convert": "keine Spur zum Umwandeln (DTS, DTS-HD, TrueHD)",   // wire-compat for app build 18, remove after 2.0.0
        "result_missing": "Ergebnis fehlt; erst PUT /auftraege/{job_id}/ergebnis",   // wire-compat for app build 18, remove after 2.0.0
        "result_is": "Ergebnis ist {result}",   // wire-compat for app build 18, remove after 2.0.0
        "result_already_present": "Ergebnis ist schon da ({file_id})",   // wire-compat for app build 18, remove after 2.0.0
        "original_gone": "Original ist nicht mehr im Katalog",   // wire-compat for app build 18, remove after 2.0.0
        "result_without_frame_rate": "Ergebnis hat kein Video mit Bildrate",   // wire-compat for app build 18, remove after 2.0.0
        "result_frame_rate": "Ergebnis hat {actual} statt {nominal} Bilder/s",   // wire-compat for app build 18, remove after 2.0.0
        "result_without_codec": "Ergebnis hat keine {codec}-Spur",   // wire-compat for app build 18, remove after 2.0.0
        "header_unreadable": "Kopf nicht lesbar ({reason})",   // wire-compat for app build 18, remove after 2.0.0
        "part_not_in_source": "{path}.part liegt nicht in der Quelle",   // wire-compat for app build 18, remove after 2.0.0
        "path_relative": "relativ zur Quelle, ohne . und ..",   // wire-compat for app build 18, remove after 2.0.0
        "path_folder": "im Ordner des Originals ({folder}) oder in {conversions}",   // wire-compat for app build 18, remove after 2.0.0
        "path_suffix": "Endung .{suffix} wie ziel.container",   // wire-compat for app build 18, remove after 2.0.0
        "path_present": "{path} gibt es schon",   // wire-compat for app build 18, remove after 2.0.0
        "more_than_length": "Mehr Daten als Content-Length",   // wire-compat for app build 18, remove after 2.0.0
        "less_than_length": "{actual} statt {nominal} Bytes",   // wire-compat for app build 18, remove after 2.0.0
        "result_not_written": "Ergebnis nicht geschrieben: {reason}",   // wire-compat for app build 18, remove after 2.0.0
        // Aushandeln (`Grund.text_code`, `Vorschlag.text_code`)
        "container_unreadable": "Container {container} kann das Geraet nicht lesen",   // wire-compat for app build 18, remove after 2.0.0
        "disc_encrypted": "Dieses Disc-Abbild ist verschluesselt",   // wire-compat for app build 18, remove after 2.0.0
        "video_not_decodable": "{codec} kann das Geraet nicht dekodieren",   // wire-compat for app build 18, remove after 2.0.0
        "resolution_too_high": "{width}x{height} ueber {max_width}x{max_height}",   // wire-compat for app build 18, remove after 2.0.0
        "frame_rate_too_high": "{frame_rate} Bilder/s ueber {max}",   // wire-compat for app build 18, remove after 2.0.0
        "hdr_fallback": "{hdr} wird als {as} gezeigt",   // wire-compat for app build 18, remove after 2.0.0
        "hdr_not_displayable": "HDR-Format {hdr} nicht darstellbar",   // wire-compat for app build 18, remove after 2.0.0
        "bitrate_too_high": "{mbit} Mbit/s ueber {max_mbit} Mbit/s",   // wire-compat for app build 18, remove after 2.0.0
        "audio_core_only": "Spur {track} ({codec}, {language}) nur als {core}-Kern",   // wire-compat for app build 18, remove after 2.0.0
        "audio_not_playable": "Spur {track} ({codec}, {language}) nicht abspielbar",   // wire-compat for app build 18, remove after 2.0.0
        "audio_limited": "Spur {track} ({codec}, {language}) nur eingeschraenkt abspielbar (kein Begleitton)",   // wire-compat for app build 18, remove after 2.0.0
        "audio_missing_hls": "Sprache {language} fehlt im HLS (nur {codecs})",   // wire-compat for app build 18, remove after 2.0.0
        "no_audio_playable": "Keine Tonspur abspielbar ({codecs})",   // wire-compat for app build 18, remove after 2.0.0
        "no_preferred_language": "Keine abspielbare Tonspur in {languages}",   // wire-compat for app build 18, remove after 2.0.0
        "subtitle_not_in_remux": "{count} Untertitelspur(en) nicht im HLS-Remux",   // wire-compat for app build 18, remove after 2.0.0
        "subtitle_not_displayable": "{count} Untertitelspur(en) nicht darstellbar ({formats})",   // wire-compat for app build 18, remove after 2.0.0
        "no_location": "Kein Speicherort erreichbar",   // wire-compat for app build 18, remove after 2.0.0
        "dv_only_in_original": "Dolby Vision nur im Original",   // wire-compat for app build 18, remove after 2.0.0
        "suggestion_convert_audio": "Ton von {file_id} nach {codec} umwandeln lassen (Auftrag ton_umwandeln).",   // wire-compat for app build 18, remove after 2.0.0
        "suggestion_convert_video": "Video von {file_id} nach {codec} umwandeln lassen (das Geraet kann MPEG-2 nicht)",   // wire-compat for app build 18, remove after 2.0.0
        "suggestion_check_source": "Keine Fassung erreichbar; ist die Quelle eingehaengt?",   // wire-compat for app build 18, remove after 2.0.0
        "suggestion_smooth": "Fassung mit {frame_rate} Bildern/s von {file_id} rechnen lassen (Auftrag glaetten).",   // wire-compat for app build 18, remove after 2.0.0
        // Pruefberichte (`detail_code` bei `PUT /titel/{id}/pruefberichte`)
        "check_report_menus": "menues muss nicht_geprueft sein: Disc-Menues spielt der Server nicht ab.",   // wire-compat for app build 18, remove after 2.0.0
        "check_report_passed_with_deviations": "ergebnis bestanden, aber {count} Abweichung(en).",   // wire-compat for app build 18, remove after 2.0.0
        "check_report_without_deviation": "ergebnis abweichungen, aber keine Abweichung angegeben.",   // wire-compat for app build 18, remove after 2.0.0
        // Pruefliste (`grund_code`)
        "only_filename": "Nur Dateiname bekannt",   // wire-compat for app build 18, remove after 2.0.0
        "only_filename_without_year": "Nur Dateiname bekannt, ohne Jahr",   // wire-compat for app build 18, remove after 2.0.0
        "no_identity": "Keine belastbare Identitaet",   // wire-compat for app build 18, remove after 2.0.0
        "suggestion_mismatched": "Vorschlag mit {count} unpassenden Belegen",   // wire-compat for app build 18, remove after 2.0.0
        "suggestion_unconfirmed": "Vorschlag (Herkunft {origin}), Bestaetigung fehlt",   // wire-compat for app build 18, remove after 2.0.0
        "same_id_other_name": "Gleiche {ids}, anderer Dateiname",   // wire-compat for app build 18, remove after 2.0.0
        // Kandidaten der Pruefliste (`kandidaten[].gruende[].text_code`)
        "candidate_via_id": "Ueber die bekannte Kennung gefunden",   // wire-compat for app build 18, remove after 2.0.0
        "candidate_title_equal": "Titel gleich",   // wire-compat for app build 18, remove after 2.0.0
        "candidate_title_similar": "Titel aehnlich",   // wire-compat for app build 18, remove after 2.0.0
        "candidate_year_equal": "Jahr {year} wie erwartet",   // wire-compat for app build 18, remove after 2.0.0
        "candidate_year_near": "Jahr {year} statt {expected}, ein Jahr daneben",   // wire-compat for app build 18, remove after 2.0.0
        "candidate_year_different": "Jahr {year} statt {expected}",   // wire-compat for app build 18, remove after 2.0.0
        "candidate_runtime_matches": "Laufzeit {minutes} min passt zur Datei",   // wire-compat for app build 18, remove after 2.0.0
        "candidate_runtime_different": "Laufzeit {minutes} min, die Datei hat {file_minutes} min",   // wire-compat for app build 18, remove after 2.0.0
        "candidate_tmdb_id": "Mit TMDB-Kennung",   // wire-compat for app build 18, remove after 2.0.0
        "candidate_is_series": "Eine Serie, gesucht ist ein Film",   // wire-compat for app build 18, remove after 2.0.0
        "candidate_is_movie": "Ein Film, gesucht ist eine Serie",   // wire-compat for app build 18, remove after 2.0.0
        "candidate_search_text": "Gefunden ueber den kuerzeren Suchtext {search_text}",   // wire-compat for app build 18, remove after 2.0.0
        "candidate_only_match": "Als einziger gleich benannt; {count} weitere heissen nur aehnlich",   // wire-compat for app build 18, remove after 2.0.0
        // Belege (`wert_code`)
        "episodes_ambiguous": "{count} Folgen in einer Datei, Aufteilung nach Disc-Stuecken nicht eindeutig",   // wire-compat for app build 18, remove after 2.0.0
        "whole_season": "ganze Staffel in einer Datei, Folgen offen",   // wire-compat for app build 18, remove after 2.0.0
        "disc_part": "Stueck {number}, {playlist}",   // wire-compat for app build 18, remove after 2.0.0
        // Hinweise an Belegen (`hinweis_code`)
        "runtime_other_variant": "Andere Fassung moeglich: die Datei laeuft {minutes} min ({percent} %) laenger",   // wire-compat for app build 18, remove after 2.0.0
        "runtime_parts": "Teil einer Fassung: {parts} Teile laufen zusammen {minutes} min",   // wire-compat for app build 18, remove after 2.0.0
        // Auftraege (`meldung_code`)
        "waiting_on_converter": "Wartet auf einen Umwandler",   // wire-compat for app build 18, remove after 2.0.0
        "waiting_on_night_window": "Wartet auf das Nachtfenster ({from} bis {to})",   // wire-compat for app build 18, remove after 2.0.0
        "convert_video_only_dvd": "video_umwandeln gibt es nur fuer DVD-Titel in einem Abbild",   // wire-compat for app build 18, remove after 2.0.0
        "video_already": "Das Video ist schon {codec}",   // wire-compat for app build 18, remove after 2.0.0
        "companion_audio_not_possible": "Kein Begleitton moeglich: {reason}",   // wire-compat for app build 18, remove after 2.0.0
        "companion_audio_of_companion_audio": "Eine Tondatei bekommt keinen Begleitton",   // wire-compat for app build 18, remove after 2.0.0
        "companion_audio_only_eac3": "Begleitton gibt es nur als E-AC-3",   // wire-compat for app build 18, remove after 2.0.0
        "companion_audio_already_present": "Begleitton gibt es schon ({file_id})",   // wire-compat for app build 18, remove after 2.0.0
        "target_not_writable": "Der Server darf in {path} nicht schreiben; dort soll das Ergebnis hin (Rechte der Quelle pruefen, cinevia-server diagnose)",   // wire-compat for app build 18, remove after 2.0.0
        "companion_audio_result": "Tondatei passt nicht zum Auftrag: {actual} statt {nominal} E-AC-3-Spuren ohne Bild",   // wire-compat for app build 18, remove after 2.0.0
        "thumbnail_only_dvd": "vorschaubild gibt es nur fuer DVD-Titel in einem Abbild",   // wire-compat for app build 18, remove after 2.0.0
        "image_only_thumbnail": "Ein Bild als Ergebnis nimmt nur ein Auftrag vorschaubild oder hintergrundbild an ({job_id})",   // wire-compat for app build 18, remove after 2.0.0
        "backdrop_not_possible": "Kein Standbild aus dieser Fassung moeglich: {reason}",   // wire-compat for app build 18, remove after 2.0.0
        "image_not_landscape": "Ein Hintergrund muss quer sein ({width}x{height})",   // wire-compat for app build 18, remove after 2.0.0
        "still_unknown": "Zu {title_id} gibt es kein Standbild",   // wire-compat for app build 18, remove after 2.0.0
        "image_invalid": "Kein JPEG oder zu gross (hoechstens {bytes} Bytes, {width} Pixel)",   // wire-compat for app build 18, remove after 2.0.0
        "recognize_subtitles_only_file": "untertitel_erkennen gibt es nur fuer Dateien, nicht fuer Fassungen in einem Abbild",   // wire-compat for app build 18, remove after 2.0.0
        "track_no_image": "Spur {track} ist {format}, kein Bilduntertitel (pgs, vobsub)",   // wire-compat for app build 18, remove after 2.0.0
        "language_code": "Sprachcode wie ger, de oder de-DE",   // wire-compat for app build 18, remove after 2.0.0
        "subtitles_recognize_only": "Eine Untertiteldatei als Ergebnis nimmt nur ein Auftrag untertitel_erkennen an ({job_id})",   // wire-compat for app build 18, remove after 2.0.0
        "subtitles_recognized": "Untertitel erkannt: {file}",   // wire-compat for app build 18, remove after 2.0.0
        "subtitle_invalid": "Kein gueltiges WebVTT: {reason}",   // wire-compat for app build 18, remove after 2.0.0
        "subtitle_store": "Untertiteldatei nicht abgelegt: {reason}",   // wire-compat for app build 18, remove after 2.0.0
        "dvd_unreadable": "DVD nicht lesbar: {reason}",   // wire-compat for app build 18, remove after 2.0.0
        "dvd_title_missing": "DVD-Titel {title} gibt es im Abbild nicht",   // wire-compat for app build 18, remove after 2.0.0
        "dvd_title_stream": "Titelstrom nicht moeglich: {reason}",   // wire-compat for app build 18, remove after 2.0.0
        "enqueue_result": "{new} Auftraege video_umwandeln angelegt ({movies} Filme, {episodes} Folgen, {hours} h Film), {remaining} DVD-Titel bleiben",   // wire-compat for app build 18, remove after 2.0.0
        "enqueue_dry_run": "{new} Auftraege video_umwandeln wuerden angelegt ({movies} Filme, {episodes} Folgen, {hours} h Film), {remaining} DVD-Titel blieben",   // wire-compat for app build 18, remove after 2.0.0
        "skipped_job_open": "Auftrag {job_id} ist offen ({status})",   // wire-compat for app build 18, remove after 2.0.0
        "skipped_same_file": "Gleiche Datei wie {path} ({title_id}), dort gezaehlt",   // wire-compat for app build 18, remove after 2.0.0
        "skipped_not_read": "Abbild ohne Fassung im Katalog (Kopf oder Technik nicht gelesen, oder wird noch geschrieben)",   // wire-compat for app build 18, remove after 2.0.0
        "skipped_tech_missing": "Technik des Abbilds nicht gelesen, Video unbekannt",   // wire-compat for app build 18, remove after 2.0.0
        "skipped_disc_image_missing": "Abbild fehlt, nur die Sidecar ist da (verschoben oder geloescht)",   // wire-compat for app build 18, remove after 2.0.0
        "cleanup": "{moved} verwaiste Sidecars nach {target} verschoben, {title} Titel entfernt, {remains} bleiben",   // wire-compat for app build 18, remove after 2.0.0
        "cleanup_dry_run": "{moved} verwaiste Sidecars kaemen nach {target}, {title} Titel fielen weg, {remains} blieben",   // wire-compat for app build 18, remove after 2.0.0
        "cleanup_attached": "Bleibt: an {title_ids} haengt {attached}",   // wire-compat for app build 18, remove after 2.0.0
        // GET /quellen/{id}/befunde (Server-Sitzung 34): Vorschlag je verwaiste Sidecar
        "finding_move": "{candidate} hat Namen und Groesse der fehlenden Datei: an {path} zurueckverschieben",   // wire-compat for app build 18, remove after 2.0.0
        "finding_recompute": "{candidate} passt nur nach {matches}: Pruefsumme vergleichen, dann verschieben oder aufraeumen",   // wire-compat for app build 18, remove after 2.0.0
        "finding_keep": "Keine passende Datei in den Quellen; an {title_ids} haengt {attached}: Datei zurueckbringen oder bewusst aufgeben",   // wire-compat for app build 18, remove after 2.0.0
        "finding_sidecar_orphan": "Keine Datei gleichen Namens oder gleicher Groesse in den Quellen: Sidecar nach {target} (aufraeumen)",   // wire-compat for app build 18, remove after 2.0.0
        "finding_companion_audio_orphaned": "Tondatei passt nicht mehr zu {file_id} ({reason}); sie bleibt liegen, von Hand loeschen",   // wire-compat for app build 18, remove after 2.0.0
        "waiting_on_concurrent": "Wartet, bis ein Umwandler frei ist (hoechstens {concurrent} gleichzeitig)",   // wire-compat for app build 18, remove after 2.0.0
        "waiting_on_day_limit": "Wartet auf den naechsten Tag (hoechstens {per_day} je Tag)",   // wire-compat for app build 18, remove after 2.0.0
        "waiting_on_file": "Wartet: Datei {file_id} fehlt, wird verschoben oder ihre Quelle ist nicht erreichbar; beginnt, sobald sie wieder da ist",   // wire-compat for app build 18, remove after 2.0.0
        "jobs_overview": "{waiting} warten ({hours} h Film), {running} laufen, {done} fertig",   // wire-compat for app build 18, remove after 2.0.0
        "jobs_overview_time": "{waiting} warten ({hours} h Film), {running} laufen, {done} fertig; bei {speed}-facher Echtzeit {compute_hours} h Rechenzeit",   // wire-compat for app build 18, remove after 2.0.0
        // Server-Sitzung 48: dazu offene Auftraege anderer Arten (der Teil fuer Video bleibt wortgleich)
        "jobs_overview_other": "{waiting} warten ({hours} h Film), {running} laufen, {done} fertig; andere Arten: {other_waiting} warten, {other_running} laufen ({kinds})",   // wire-compat for app build 18, remove after 2.0.0
        "jobs_overview_time_other": "{waiting} warten ({hours} h Film), {running} laufen, {done} fertig; bei {speed}-facher Echtzeit {compute_hours} h Rechenzeit; andere Arten: {other_waiting} warten, {other_running} laufen ({kinds})",   // wire-compat for app build 18, remove after 2.0.0
        "scan_already_running": "Fuer Quelle {source_id} laeuft schon ein Scan ({job_id}).",   // wire-compat for app build 18, remove after 2.0.0
        "folder_unknown": "Ordner {path} gibt es in Quelle {source_id} nicht.",   // wire-compat for app build 18, remove after 2.0.0
        "subfolder": "Ein Ordner der Quelle, relativ, ohne . und .. und ohne Links",   // wire-compat for app build 18, remove after 2.0.0
        "scan_waiting": "Wartet auf das laufende Einlesen",   // wire-compat for app build 18, remove after 2.0.0
        "scan_reading": "Liest {source_id} ein{subfolder}",   // wire-compat for app build 18, remove after 2.0.0
        "scan_done": "{total} Dateien gelesen, {new} neu, {changed} geaendert, {removed} entfernt; {title_new} Titel neu, {title_removed} entfernt",   // wire-compat for app build 18, remove after 2.0.0
        "scan_checksums": "SHA-256: {done} von {total} Dateien ({gb_done} von {gb_total} GB)",   // wire-compat for app build 18, remove after 2.0.0
        "scan_checksums_waiting": "SHA-256 wartet auf das Nachtfenster {night_window} ({done} von {total} Dateien fertig)",   // wire-compat for app build 18, remove after 2.0.0
        "scan_done_with_checksums": "{total} Dateien gelesen, {new} neu, {changed} geaendert, {removed} entfernt; {title_new} Titel neu, {title_removed} entfernt. SHA-256 fuer {checksums} Dateien, {skipped} uebersprungen",   // wire-compat for app build 18, remove after 2.0.0
        "scan_error": "Einlesen fehlgeschlagen: {error}",   // wire-compat for app build 18, remove after 2.0.0
        "scan_restart": "Der Server wurde waehrend des Einlesens beendet",   // wire-compat for app build 18, remove after 2.0.0
        // Vom Umwandler (`meldung_code` bei `fehler`, Werte dazu `einzelheiten`)
        "result_inconsistent": "Selbstpruefung des Ergebnisses: {count} Befunde: {findings}",   // wire-compat for app build 18, remove after 2.0.0
        "space_low": "Platz knapp in {folder}: {free_gb} GB frei, mindestens {at_least_gb} GB",   // wire-compat for app build 18, remove after 2.0.0
        "companion_audio_check": "Selbstpruefung des Begleittons nicht bestanden ({count} Befunde): {reason}",   // wire-compat for app build 18, remove after 2.0.0
        "companion_audio_checked": "Begleitton fertig, Selbstpruefung bestanden",   // wire-compat for app build 18, remove after 2.0.0
    ]

    /// German style: "ja"/"nein", decimal comma ("12,5 GB").
    static let germanStyle = MessageCatalog.Style(yes: "ja", no: "nein", decimalSeparator: ",")   // wire-compat for app build 18, remove after 2.0.0
}

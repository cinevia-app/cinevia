// Generated from the schema before 2.0.0 (German names) and the current one. Do not edit by hand.

extension LegacyV1 {
    /// Old table name -> current.
    static let tables: [String: String] = [
        "abgleich": "lookup",   // wire-compat for app build 18, remove after 2.0.0
        "abruf": "fetch",   // wire-compat for app build 18, remove after 2.0.0
        "auftrag": "job",   // wire-compat for app build 18, remove after 2.0.0
        "begleitton": "companion_audio",   // wire-compat for app build 18, remove after 2.0.0
        "datei": "file",   // wire-compat for app build 18, remove after 2.0.0
        "fassung": "variant",   // wire-compat for app build 18, remove after 2.0.0
        "fortschritt": "progress",   // wire-compat for app build 18, remove after 2.0.0
        "fortschritt_ablage": "progress_store",   // wire-compat for app build 18, remove after 2.0.0
        "geraet": "device",   // wire-compat for app build 18, remove after 2.0.0
        "getrennt": "separated",   // wire-compat for app build 18, remove after 2.0.0
        "hintergrund_verworfen": "background_discarded",   // wire-compat for app build 18, remove after 2.0.0
        "hintergrundbild": "backdrop_image",   // wire-compat for app build 18, remove after 2.0.0
        "liste_ablage": "list_store",   // wire-compat for app build 18, remove after 2.0.0
        "liste_eintrag": "list_item",   // wire-compat for app build 18, remove after 2.0.0
        "metadaten": "metadata",   // wire-compat for app build 18, remove after 2.0.0
        "profil": "profile",   // wire-compat for app build 18, remove after 2.0.0
        "pruefbericht": "check_report",   // wire-compat for app build 18, remove after 2.0.0
        "serienabgleich": "series_lookup",   // wire-compat for app build 18, remove after 2.0.0
        "titel": "title",   // wire-compat for app build 18, remove after 2.0.0
        "titel_ablage": "title_store",   // wire-compat for app build 18, remove after 2.0.0
        "versatz": "offset",   // wire-compat for app build 18, remove after 2.0.0
        "vorschaubild": "thumbnail",   // wire-compat for app build 18, remove after 2.0.0
    ]

    /// Current table -> (old column -> current column).
    static let columns: [String: [String: String]] = [
        "backdrop_image": [
            "angelegt": "created",   // wire-compat for app build 18, remove after 2.0.0
            "auftrag": "job",   // wire-compat for app build 18, remove after 2.0.0
            "bild": "image",   // wire-compat for app build 18, remove after 2.0.0
            "breite": "width",   // wire-compat for app build 18, remove after 2.0.0
            "fassung": "variant",   // wire-compat for app build 18, remove after 2.0.0
            "freigabe": "approval",   // wire-compat for app build 18, remove after 2.0.0
            "geprueft": "checked",   // wire-compat for app build 18, remove after 2.0.0
            "hoehe": "height",   // wire-compat for app build 18, remove after 2.0.0
            "sekunde": "second",   // wire-compat for app build 18, remove after 2.0.0
            "titel": "title",   // wire-compat for app build 18, remove after 2.0.0
        ],
        "background_discarded": [
            "auftrag": "job",   // wire-compat for app build 18, remove after 2.0.0
            "sekunde": "second",   // wire-compat for app build 18, remove after 2.0.0
            "titel": "title",   // wire-compat for app build 18, remove after 2.0.0
            "verworfen": "discarded",   // wire-compat for app build 18, remove after 2.0.0
        ],
        "check_report": [
            "bericht": "report",   // wire-compat for app build 18, remove after 2.0.0
            "geprueft_am": "checked_at",   // wire-compat for app build 18, remove after 2.0.0
            "schluessel": "key",   // wire-compat for app build 18, remove after 2.0.0
            "titel": "title",   // wire-compat for app build 18, remove after 2.0.0
        ],
        "companion_audio": [
            "angelegt": "created",   // wire-compat for app build 18, remove after 2.0.0
            "auftrag": "job",   // wire-compat for app build 18, remove after 2.0.0
            "fassung": "variant",   // wire-compat for app build 18, remove after 2.0.0
            "geaendert": "changed",   // wire-compat for app build 18, remove after 2.0.0
            "groesse": "size",   // wire-compat for app build 18, remove after 2.0.0
            "pfad": "path",   // wire-compat for app build 18, remove after 2.0.0
            "pruefung": "check_result",   // wire-compat for app build 18, remove after 2.0.0
            "quelle": "source",   // wire-compat for app build 18, remove after 2.0.0
            "stand": "snapshot",   // wire-compat for app build 18, remove after 2.0.0
            "technik": "tech",   // wire-compat for app build 18, remove after 2.0.0
        ],
        "device": [
            "angelegt": "created",   // wire-compat for app build 18, remove after 2.0.0
            "art": "kind",   // wire-compat for app build 18, remove after 2.0.0
            "plattform": "platform",   // wire-compat for app build 18, remove after 2.0.0
        ],
        "fetch": [
            "datei": "file",   // wire-compat for app build 18, remove after 2.0.0
            "geholt": "fetched",   // wire-compat for app build 18, remove after 2.0.0
            "inhalt": "content",   // wire-compat for app build 18, remove after 2.0.0
            "schluessel": "key",   // wire-compat for app build 18, remove after 2.0.0
            "typ": "type",   // wire-compat for app build 18, remove after 2.0.0
        ],
        "file": [
            "doppel_von": "double_from",   // wire-compat for app build 18, remove after 2.0.0
            "erstmals": "first_time",   // wire-compat for app build 18, remove after 2.0.0
            "fehlt": "missing",   // wire-compat for app build 18, remove after 2.0.0
            "geaendert": "changed",   // wire-compat for app build 18, remove after 2.0.0
            "gesehen": "watched",   // wire-compat for app build 18, remove after 2.0.0
            "groesse": "size",   // wire-compat for app build 18, remove after 2.0.0
            "knoten": "node",   // wire-compat for app build 18, remove after 2.0.0
            "kopf": "header",   // wire-compat for app build 18, remove after 2.0.0
            "pfad": "path",   // wire-compat for app build 18, remove after 2.0.0
            "quelle": "source",   // wire-compat for app build 18, remove after 2.0.0
            "technik_stand": "tech_status",   // wire-compat for app build 18, remove after 2.0.0
        ],
        "job": [
            "angelegt": "created",   // wire-compat for app build 18, remove after 2.0.0
            "anlage": "creation",   // wire-compat for app build 18, remove after 2.0.0
            "art": "kind",   // wire-compat for app build 18, remove after 2.0.0
            "bearbeiter": "editor",   // wire-compat for app build 18, remove after 2.0.0
            "bearbeiter_token": "editor_token",   // wire-compat for app build 18, remove after 2.0.0
            "beendet": "finished",   // wire-compat for app build 18, remove after 2.0.0
            "begonnen": "started",   // wire-compat for app build 18, remove after 2.0.0
            "ergebnis": "result",   // wire-compat for app build 18, remove after 2.0.0
            "ergebnis_info": "result_info",   // wire-compat for app build 18, remove after 2.0.0
            "ergebnis_ziel": "result_target",   // wire-compat for app build 18, remove after 2.0.0
            "fassung": "variant",   // wire-compat for app build 18, remove after 2.0.0
            "fortschritt": "progress",   // wire-compat for app build 18, remove after 2.0.0
            "frist": "deadline",   // wire-compat for app build 18, remove after 2.0.0
            "frist_bis": "deadline_to",   // wire-compat for app build 18, remove after 2.0.0
            "meldung": "message",   // wire-compat for app build 18, remove after 2.0.0
            "meldung_code": "message_code",   // wire-compat for app build 18, remove after 2.0.0
            "meldung_werte": "message_values",   // wire-compat for app build 18, remove after 2.0.0
            "restzeit": "remaining_time",   // wire-compat for app build 18, remove after 2.0.0
            "titel": "title",   // wire-compat for app build 18, remove after 2.0.0
        ],
        "list_item": [
            "hinzugefuegt": "added",   // wire-compat for app build 18, remove after 2.0.0
            "konto": "account",   // wire-compat for app build 18, remove after 2.0.0
            "liste": "list",   // wire-compat for app build 18, remove after 2.0.0
            "titel": "title",   // wire-compat for app build 18, remove after 2.0.0
        ],
        "list_store": [
            "hinzugefuegt": "added",   // wire-compat for app build 18, remove after 2.0.0
            "konto": "account",   // wire-compat for app build 18, remove after 2.0.0
            "liste": "list",   // wire-compat for app build 18, remove after 2.0.0
            "titel": "title",   // wire-compat for app build 18, remove after 2.0.0
        ],
        "logo": [
            "adresse": "address",   // wire-compat for app build 18, remove after 2.0.0
            "art": "kind",   // wire-compat for app build 18, remove after 2.0.0
            "geprueft": "checked",   // wire-compat for app build 18, remove after 2.0.0
            "sprache": "language",   // wire-compat for app build 18, remove after 2.0.0
        ],
        "lookup": [
            "geprueft": "checked",   // wire-compat for app build 18, remove after 2.0.0
            "hintergrund": "backdrop",   // wire-compat for app build 18, remove after 2.0.0
            "kandidaten": "candidates",   // wire-compat for app build 18, remove after 2.0.0
            "stand": "snapshot",   // wire-compat for app build 18, remove after 2.0.0
            "titel": "title",   // wire-compat for app build 18, remove after 2.0.0
        ],
        "metadata": [
            "daten": "data",   // wire-compat for app build 18, remove after 2.0.0
            "geholt": "fetched",   // wire-compat for app build 18, remove after 2.0.0
            "stand": "snapshot",   // wire-compat for app build 18, remove after 2.0.0
            "titel": "title",   // wire-compat for app build 18, remove after 2.0.0
        ],
        "offset": [
            "fassung": "variant",   // wire-compat for app build 18, remove after 2.0.0
            "geaendert": "changed",   // wire-compat for app build 18, remove after 2.0.0
            "geraet": "device",   // wire-compat for app build 18, remove after 2.0.0
            "ton_ms": "audio_ms",   // wire-compat for app build 18, remove after 2.0.0
            "untertitel_ms": "subtitle_ms",   // wire-compat for app build 18, remove after 2.0.0
        ],
        "profile": [
            "angelegt": "created",   // wire-compat for app build 18, remove after 2.0.0
            "farbe": "color",   // wire-compat for app build 18, remove after 2.0.0
            "geaendert": "changed",   // wire-compat for app build 18, remove after 2.0.0
            "ohne_fsk_zeigen": "show_without_fsk",   // wire-compat for app build 18, remove after 2.0.0
        ],
        "progress": [
            "dauer": "duration",   // wire-compat for app build 18, remove after 2.0.0
            "fassung": "variant",   // wire-compat for app build 18, remove after 2.0.0
            "geaendert": "changed",   // wire-compat for app build 18, remove after 2.0.0
            "geraet": "device",   // wire-compat for app build 18, remove after 2.0.0
            "gesehen": "watched",   // wire-compat for app build 18, remove after 2.0.0
            "titel": "title",   // wire-compat for app build 18, remove after 2.0.0
        ],
        "progress_store": [
            "dauer": "duration",   // wire-compat for app build 18, remove after 2.0.0
            "geaendert": "changed",   // wire-compat for app build 18, remove after 2.0.0
            "geraet": "device",   // wire-compat for app build 18, remove after 2.0.0
            "gesehen": "watched",   // wire-compat for app build 18, remove after 2.0.0
            "profil": "profile",   // wire-compat for app build 18, remove after 2.0.0
            "titel": "title",   // wire-compat for app build 18, remove after 2.0.0
        ],
        "series_lookup": [
            "geprueft": "checked",   // wire-compat for app build 18, remove after 2.0.0
            "hintergrund": "backdrop",   // wire-compat for app build 18, remove after 2.0.0
            "kandidat": "candidate",   // wire-compat for app build 18, remove after 2.0.0
            "serie": "series",   // wire-compat for app build 18, remove after 2.0.0
            "stand": "snapshot",   // wire-compat for app build 18, remove after 2.0.0
        ],
        "thumbnail": [
            "angelegt": "created",   // wire-compat for app build 18, remove after 2.0.0
            "auftrag": "job",   // wire-compat for app build 18, remove after 2.0.0
            "bild": "image",   // wire-compat for app build 18, remove after 2.0.0
            "breite": "width",   // wire-compat for app build 18, remove after 2.0.0
            "hoehe": "height",   // wire-compat for app build 18, remove after 2.0.0
            "sekunde": "second",   // wire-compat for app build 18, remove after 2.0.0
            "titel": "title",   // wire-compat for app build 18, remove after 2.0.0
        ],
        "title": [
            "angelegt": "created",   // wire-compat for app build 18, remove after 2.0.0
            "art": "kind",   // wire-compat for app build 18, remove after 2.0.0
            "geaendert": "changed",   // wire-compat for app build 18, remove after 2.0.0
            "identitaet": "identity",   // wire-compat for app build 18, remove after 2.0.0
        ],
        "title_store": [
            "angelegt": "created",   // wire-compat for app build 18, remove after 2.0.0
            "entfernt": "removed",   // wire-compat for app build 18, remove after 2.0.0
            "titel": "title",   // wire-compat for app build 18, remove after 2.0.0
        ],
        "token": [
            "angelegt": "created",   // wire-compat for app build 18, remove after 2.0.0
            "geraet": "device",   // wire-compat for app build 18, remove after 2.0.0
            "gueltig_bis": "valid_until",   // wire-compat for app build 18, remove after 2.0.0
            "nachfolger": "successor",   // wire-compat for app build 18, remove after 2.0.0
            "profil": "profile",   // wire-compat for app build 18, remove after 2.0.0
            "rechte": "permissions",   // wire-compat for app build 18, remove after 2.0.0
            "zuletzt_benutzt": "last_used",   // wire-compat for app build 18, remove after 2.0.0
        ],
        "variant": [
            "abgeleitet_von": "derived_from",   // wire-compat for app build 18, remove after 2.0.0
            "art": "kind",   // wire-compat for app build 18, remove after 2.0.0
            "bezeichnung": "label",   // wire-compat for app build 18, remove after 2.0.0
            "ort": "place",   // wire-compat for app build 18, remove after 2.0.0
            "rolle": "role",   // wire-compat for app build 18, remove after 2.0.0
            "technik": "tech",   // wire-compat for app build 18, remove after 2.0.0
            "titel": "title",   // wire-compat for app build 18, remove after 2.0.0
        ],
    ]

    /// Keys of the `meta` table.
    static let metaKeys: [String: String] = [
        "anzeige": "display",   // wire-compat for app build 18, remove after 2.0.0
        "anzeige_ts": "display_ts",   // wire-compat for app build 18, remove after 2.0.0
        "bd_kanaele": "bd_channels",   // wire-compat for app build 18, remove after 2.0.0
        "hauptplaylist": "main_playlist",   // wire-compat for app build 18, remove after 2.0.0
        "medien_schluessel": "media_key",   // wire-compat for app build 18, remove after 2.0.0
        "sidecar_doppel": "sidecar_double",   // wire-compat for app build 18, remove after 2.0.0
        "sprachcodes": "language_codes",   // wire-compat for app build 18, remove after 2.0.0
        "strom_technik": "stream_tech",   // wire-compat for app build 18, remove after 2.0.0
        "winkel_anzahl": "angle_count",   // wire-compat for app build 18, remove after 2.0.0
        "zuordnung_stand": "match_status",   // wire-compat for app build 18, remove after 2.0.0
    ]

    /// Message codes stored with jobs (`job.message_code`).
    static let messageCodes: [String: String] = [
        "aktualisierung_kanal_aus": "update_channel_off",   // wire-compat for app build 18, remove after 2.0.0
        "aktualisierung_laeuft": "update_running",   // wire-compat for app build 18, remove after 2.0.0
        "aktualisierung_neustart_noetig": "update_restart_needed",   // wire-compat for app build 18, remove after 2.0.0
        "aktualisierung_stream_laeuft": "update_stream_running",   // wire-compat for app build 18, remove after 2.0.0
        "aktualisierung_von_hand": "update_manual",   // wire-compat for app build 18, remove after 2.0.0
        "altersfreigabe": "age_rating",   // wire-compat for app build 18, remove after 2.0.0
        "altersfreigabe_titel": "age_rating_title",   // wire-compat for app build 18, remove after 2.0.0
        "anfrage_zu_gross": "request_too_large",   // wire-compat for app build 18, remove after 2.0.0
        "anfragegrenze": "request_limit",   // wire-compat for app build 18, remove after 2.0.0
        "aufloesung_zu_hoch": "resolution_too_high",   // wire-compat for app build 18, remove after 2.0.0
        "aufraeumen": "cleanup",   // wire-compat for app build 18, remove after 2.0.0
        "aufraeumen_haengt": "cleanup_attached",   // wire-compat for app build 18, remove after 2.0.0
        "aufraeumen_probe": "cleanup_dry_run",   // wire-compat for app build 18, remove after 2.0.0
        "auftraege_uebersicht": "jobs_overview",   // wire-compat for app build 18, remove after 2.0.0
        "auftraege_uebersicht_andere": "jobs_overview_other",   // wire-compat for app build 18, remove after 2.0.0
        "auftraege_uebersicht_zeit": "jobs_overview_time",   // wire-compat for app build 18, remove after 2.0.0
        "auftraege_uebersicht_zeit_andere": "jobs_overview_time_other",   // wire-compat for app build 18, remove after 2.0.0
        "auftrag_art_server": "job_kind_server",   // wire-compat for app build 18, remove after 2.0.0
        "auftrag_neu_vergeben": "job_reassigned",   // wire-compat for app build 18, remove after 2.0.0
        "auftrag_nicht_wiederholbar": "job_not_retryable",   // wire-compat for app build 18, remove after 2.0.0
        "auftrag_nicht_zugeteilt": "job_not_assigned",   // wire-compat for app build 18, remove after 2.0.0
        "auftrag_schon_beendet": "job_already_finished",   // wire-compat for app build 18, remove after 2.0.0
        "auftrag_unbekannt": "job_unknown",   // wire-compat for app build 18, remove after 2.0.0
        "befund_begleitton_verwaist": "finding_companion_audio_orphaned",   // wire-compat for app build 18, remove after 2.0.0
        "befund_behalten": "finding_keep",   // wire-compat for app build 18, remove after 2.0.0
        "befund_neu_rechnen": "finding_recompute",   // wire-compat for app build 18, remove after 2.0.0
        "befund_sidecar_verwaisen": "finding_sidecar_orphan",   // wire-compat for app build 18, remove after 2.0.0
        "befund_verschieben": "finding_move",   // wire-compat for app build 18, remove after 2.0.0
        "begleitton_ergebnis": "companion_audio_result",   // wire-compat for app build 18, remove after 2.0.0
        "begleitton_geprueft": "companion_audio_checked",   // wire-compat for app build 18, remove after 2.0.0
        "begleitton_nicht_moeglich": "companion_audio_not_possible",   // wire-compat for app build 18, remove after 2.0.0
        "begleitton_nur_eac3": "companion_audio_only_eac3",   // wire-compat for app build 18, remove after 2.0.0
        "begleitton_pruefung": "companion_audio_check",   // wire-compat for app build 18, remove after 2.0.0
        "begleitton_schon_da": "companion_audio_already_present",   // wire-compat for app build 18, remove after 2.0.0
        "begleitton_von_begleitton": "companion_audio_of_companion_audio",   // wire-compat for app build 18, remove after 2.0.0
        "bereich": "range_between",   // wire-compat for app build 18, remove after 2.0.0
        "bereich_sekunden": "range_seconds",   // wire-compat for app build 18, remove after 2.0.0
        "bild_nicht_quer": "image_not_landscape",   // wire-compat for app build 18, remove after 2.0.0
        "bild_nur_vorschaubild": "image_only_thumbnail",   // wire-compat for app build 18, remove after 2.0.0
        "bild_ungueltig": "image_invalid",   // wire-compat for app build 18, remove after 2.0.0
        "bildrate_schon": "frame_rate_already",   // wire-compat for app build 18, remove after 2.0.0
        "bildrate_zu_hoch": "frame_rate_too_high",   // wire-compat for app build 18, remove after 2.0.0
        "bitrate_zu_hoch": "bitrate_too_high",   // wire-compat for app build 18, remove after 2.0.0
        "braucht": "needs",   // wire-compat for app build 18, remove after 2.0.0
        "code_falsch": "code_wrong",   // wire-compat for app build 18, remove after 2.0.0
        "container_nicht_lesbar": "container_unreadable",   // wire-compat for app build 18, remove after 2.0.0
        "cursor_heisst_nach": "cursor_param_is_after",   // wire-compat for app build 18, remove after 2.0.0
        "datei_fehlt": "file_missing",   // wire-compat for app build 18, remove after 2.0.0
        "datei_in_bewegung": "file_moving",   // wire-compat for app build 18, remove after 2.0.0
        "datei_nicht_lesbar": "file_unreadable",   // wire-compat for app build 18, remove after 2.0.0
        "datei_nicht_lesbar_grund": "file_unreadable_reason",   // wire-compat for app build 18, remove after 2.0.0
        "datei_nicht_vom_titel": "file_not_from_title",   // wire-compat for app build 18, remove after 2.0.0
        "datei_oder_titel": "file_or_title",   // wire-compat for app build 18, remove after 2.0.0
        "datei_unbekannt": "file_unknown",   // wire-compat for app build 18, remove after 2.0.0
        "disc_stueck": "disc_part",   // wire-compat for app build 18, remove after 2.0.0
        "dv_nur_im_original": "dv_only_in_original",   // wire-compat for app build 18, remove after 2.0.0
        "dvd_titel_fehlt": "dvd_title_missing",   // wire-compat for app build 18, remove after 2.0.0
        "dvd_titel_unbekannt": "dvd_title_unknown",   // wire-compat for app build 18, remove after 2.0.0
        "dvd_titelstrom": "dvd_title_stream",   // wire-compat for app build 18, remove after 2.0.0
        "dvd_unlesbar": "dvd_unreadable",   // wire-compat for app build 18, remove after 2.0.0
        "einreihung": "enqueue_result",   // wire-compat for app build 18, remove after 2.0.0
        "einreihung_probe": "enqueue_dry_run",   // wire-compat for app build 18, remove after 2.0.0
        "eins_von": "one_of",   // wire-compat for app build 18, remove after 2.0.0
        "eins_von_nicht": "not_one_of",   // wire-compat for app build 18, remove after 2.0.0
        "einspielen_fehlgeschlagen": "install_failed",   // wire-compat for app build 18, remove after 2.0.0
        "einspielen_nicht_moeglich": "install_not_possible",   // wire-compat for app build 18, remove after 2.0.0
        "ergebnis_bildrate": "result_frame_rate",   // wire-compat for app build 18, remove after 2.0.0
        "ergebnis_fehlt": "result_missing",   // wire-compat for app build 18, remove after 2.0.0
        "ergebnis_ist": "result_is",   // wire-compat for app build 18, remove after 2.0.0
        "ergebnis_nicht_geschrieben": "result_not_written",   // wire-compat for app build 18, remove after 2.0.0
        "ergebnis_ohne_bildrate": "result_without_frame_rate",   // wire-compat for app build 18, remove after 2.0.0
        "ergebnis_ohne_codec": "result_without_codec",   // wire-compat for app build 18, remove after 2.0.0
        "ergebnis_schon_da": "result_already_present",   // wire-compat for app build 18, remove after 2.0.0
        "ergebnis_unstimmig": "result_inconsistent",   // wire-compat for app build 18, remove after 2.0.0
        "etag_veraltet": "etag_stale",   // wire-compat for app build 18, remove after 2.0.0
        "feld_ungueltig": "field_invalid",   // wire-compat for app build 18, remove after 2.0.0
        "fingerabdruck_format": "fingerprint_format",   // wire-compat for app build 18, remove after 2.0.0
        "folgen_nicht_eindeutig": "episodes_ambiguous",   // wire-compat for app build 18, remove after 2.0.0
        "format_nicht_verfuegbar": "format_not_available",   // wire-compat for app build 18, remove after 2.0.0
        "freigabe_ungueltig": "approval_invalid",   // wire-compat for app build 18, remove after 2.0.0
        "fsk_stufe": "fsk_level",   // wire-compat for app build 18, remove after 2.0.0
        "ganze_staffel": "whole_season",   // wire-compat for app build 18, remove after 2.0.0
        "ganzzahl": "integer",   // wire-compat for app build 18, remove after 2.0.0
        "ganzzahl_ab": "integer_from",   // wire-compat for app build 18, remove after 2.0.0
        "geraet_unbekannt": "device_unknown",   // wire-compat for app build 18, remove after 2.0.0
        "gibt_es_nicht": "does_not_exist",   // wire-compat for app build 18, remove after 2.0.0
        "gleiche_id_anderer_name": "same_id_other_name",   // wire-compat for app build 18, remove after 2.0.0
        "hdr_nicht_darstellbar": "hdr_not_displayable",   // wire-compat for app build 18, remove after 2.0.0
        "hdr_rueckfall": "hdr_fallback",   // wire-compat for app build 18, remove after 2.0.0
        "hintergrundbild_nicht_moeglich": "backdrop_not_possible",   // wire-compat for app build 18, remove after 2.0.0
        "hls_kein_anfang": "hls_no_start",   // wire-compat for app build 18, remove after 2.0.0
        "hls_kein_bluray": "hls_no_bluray",   // wire-compat for app build 18, remove after 2.0.0
        "hls_kein_ton": "hls_no_audio",   // wire-compat for app build 18, remove after 2.0.0
        "hls_kein_ts": "hls_no_ts",   // wire-compat for app build 18, remove after 2.0.0
        "hls_keine_cues": "hls_no_cues",   // wire-compat for app build 18, remove after 2.0.0
        "hls_keine_einstiege": "hls_no_entries",   // wire-compat for app build 18, remove after 2.0.0
        "hls_keine_schluesselbilder": "hls_no_keyframes",   // wire-compat for app build 18, remove after 2.0.0
        "hls_ohne_ep_map": "hls_without_ep_map",   // wire-compat for app build 18, remove after 2.0.0
        "hls_playlist_leer": "hls_playlist_empty",   // wire-compat for app build 18, remove after 2.0.0
        "hls_teil_unbekannt": "hls_part_unknown",   // wire-compat for app build 18, remove after 2.0.0
        "hls_winkel": "hls_angle",   // wire-compat for app build 18, remove after 2.0.0
        "im_abbild_unbekannt": "in_disc_image_unknown",   // wire-compat for app build 18, remove after 2.0.0
        "intern": "internal",   // wire-compat for app build 18, remove after 2.0.0
        "intern_kodieren": "internal_encoding",   // wire-compat for app build 18, remove after 2.0.0
        "jahr_reihenfolge": "year_order",   // wire-compat for app build 18, remove after 2.0.0
        "jahr_zahl": "year_number",   // wire-compat for app build 18, remove after 2.0.0
        "json_falscher_typ": "json_wrong_type",   // wire-compat for app build 18, remove after 2.0.0
        "json_fehlt": "json_missing",   // wire-compat for app build 18, remove after 2.0.0
        "json_feld_fehlt": "json_field_missing",   // wire-compat for app build 18, remove after 2.0.0
        "json_ungueltig": "json_invalid",   // wire-compat for app build 18, remove after 2.0.0
        "json_wert_ungueltig": "json_value_invalid",   // wire-compat for app build 18, remove after 2.0.0
        "kanal_ca_datei_fehlt": "channel_ca_file_missing",   // wire-compat for app build 18, remove after 2.0.0
        "kanal_ca_passt_nicht": "channel_ca_mismatch",   // wire-compat for app build 18, remove after 2.0.0
        "kanal_fingerabdruck_passt_nicht": "channel_fingerprint_mismatch",   // wire-compat for app build 18, remove after 2.0.0
        "kanal_nicht_erreichbar": "channel_unreachable",   // wire-compat for app build 18, remove after 2.0.0
        "kanal_ohne_tls": "channel_without_tls",   // wire-compat for app build 18, remove after 2.0.0
        "kanal_tls_fehlgeschlagen": "channel_tls_failed",   // wire-compat for app build 18, remove after 2.0.0
        "kanal_vertrauen_konfiguration": "channel_trust_configuration",   // wire-compat for app build 18, remove after 2.0.0
        "kanal_zertifikat_gewechselt": "channel_certificate_switched",   // wire-compat for app build 18, remove after 2.0.0
        "kanal_zertifikat_unbekannt": "channel_certificate_unknown",   // wire-compat for app build 18, remove after 2.0.0
        "kandidat_einziger_gleicher": "candidate_only_match",   // wire-compat for app build 18, remove after 2.0.0
        "kandidat_ist_film": "candidate_is_movie",   // wire-compat for app build 18, remove after 2.0.0
        "kandidat_ist_serie": "candidate_is_series",   // wire-compat for app build 18, remove after 2.0.0
        "kandidat_jahr_anders": "candidate_year_different",   // wire-compat for app build 18, remove after 2.0.0
        "kandidat_jahr_gleich": "candidate_year_equal",   // wire-compat for app build 18, remove after 2.0.0
        "kandidat_jahr_nah": "candidate_year_near",   // wire-compat for app build 18, remove after 2.0.0
        "kandidat_laufzeit_anders": "candidate_runtime_different",   // wire-compat for app build 18, remove after 2.0.0
        "kandidat_laufzeit_passt": "candidate_runtime_matches",   // wire-compat for app build 18, remove after 2.0.0
        "kandidat_suchtext": "candidate_search_text",   // wire-compat for app build 18, remove after 2.0.0
        "kandidat_titel_aehnlich": "candidate_title_similar",   // wire-compat for app build 18, remove after 2.0.0
        "kandidat_titel_gleich": "candidate_title_equal",   // wire-compat for app build 18, remove after 2.0.0
        "kandidat_tmdb_kennung": "candidate_tmdb_id",   // wire-compat for app build 18, remove after 2.0.0
        "kandidat_ueber_kennung": "candidate_via_id",   // wire-compat for app build 18, remove after 2.0.0
        "kandidat_unbekannt": "candidate_unknown",   // wire-compat for app build 18, remove after 2.0.0
        "kein_abbild": "no_disc_image",   // wire-compat for app build 18, remove after 2.0.0
        "kein_abbild_format": "no_disc_image_format",   // wire-compat for app build 18, remove after 2.0.0
        "kein_bild": "no_image",   // wire-compat for app build 18, remove after 2.0.0
        "kein_film_ohne_serie": "no_movie_without_series",   // wire-compat for app build 18, remove after 2.0.0
        "kein_ordner": "no_folder",   // wire-compat for app build 18, remove after 2.0.0
        "kein_ordner_im_abbild": "no_folder_in_disc_image",   // wire-compat for app build 18, remove after 2.0.0
        "kein_poster": "no_poster",   // wire-compat for app build 18, remove after 2.0.0
        "kein_speicherort": "no_location",   // wire-compat for app build 18, remove after 2.0.0
        "kein_ton_abspielbar": "no_audio_playable",   // wire-compat for app build 18, remove after 2.0.0
        "kein_video": "no_video",   // wire-compat for app build 18, remove after 2.0.0
        "kein_web_client": "no_web_client",   // wire-compat for app build 18, remove after 2.0.0
        "kein_ziel": "no_target",   // wire-compat for app build 18, remove after 2.0.0
        "kein_zufall": "no_random_source",   // wire-compat for app build 18, remove after 2.0.0
        "keine_abbild_fassung": "no_disc_image_variant",   // wire-compat for app build 18, remove after 2.0.0
        "keine_aktualisierung": "no_update",   // wire-compat for app build 18, remove after 2.0.0
        "keine_identitaet": "no_identity",   // wire-compat for app build 18, remove after 2.0.0
        "keine_spur_umwandeln": "no_track_convert",   // wire-compat for app build 18, remove after 2.0.0
        "keine_wunschsprache": "no_preferred_language",   // wire-compat for app build 18, remove after 2.0.0
        "kopf_nicht_lesbar": "header_unreadable",   // wire-compat for app build 18, remove after 2.0.0
        "kopplung_abgelaufen": "pairing_timed_out",   // wire-compat for app build 18, remove after 2.0.0
        "kopplung_abgeschlossen": "pairing_completed",   // wire-compat for app build 18, remove after 2.0.0
        "kopplung_aus": "pairing_off",   // wire-compat for app build 18, remove after 2.0.0
        "kopplung_unbekannt": "pairing_unknown",   // wire-compat for app build 18, remove after 2.0.0
        "kopplung_verworfen": "pairing_discarded",   // wire-compat for app build 18, remove after 2.0.0
        "laden_abgebrochen": "load_canceled",   // wire-compat for app build 18, remove after 2.0.0
        "laenge": "length",   // wire-compat for app build 18, remove after 2.0.0
        "laufzeit_andere_fassung": "runtime_other_variant",   // wire-compat for app build 18, remove after 2.0.0
        "laufzeit_teile": "runtime_parts",   // wire-compat for app build 18, remove after 2.0.0
        "liste_unbekannt": "list_unknown",   // wire-compat for app build 18, remove after 2.0.0
        "mcp_aus": "mcp_off",   // wire-compat for app build 18, remove after 2.0.0
        "mehr_als_laenge": "more_than_length",   // wire-compat for app build 18, remove after 2.0.0
        "methode_nicht_erlaubt": "method_not_allowed",   // wire-compat for app build 18, remove after 2.0.0
        "mindestens_ein_recht": "at_least_one_permission",   // wire-compat for app build 18, remove after 2.0.0
        "mindestens_zwei_titel": "at_least_two_titles",   // wire-compat for app build 18, remove after 2.0.0
        "nachtfenster_format": "night_window_format",   // wire-compat for app build 18, remove after 2.0.0
        "name_oder_faehigkeiten": "name_or_capabilities",   // wire-compat for app build 18, remove after 2.0.0
        "neue_fassung_startet_nicht": "new_version_fails_to_start",   // wire-compat for app build 18, remove after 2.0.0
        "nicht_auf_liste": "not_on_list",   // wire-compat for app build 18, remove after 2.0.0
        "nicht_lesbar": "unreadable",   // wire-compat for app build 18, remove after 2.0.0
        "nicht_negativ": "not_negative",   // wire-compat for app build 18, remove after 2.0.0
        "nie_abgespielt": "never_played",   // wire-compat for app build 18, remove after 2.0.0
        "nur_dateiname": "only_filename",   // wire-compat for app build 18, remove after 2.0.0
        "nur_dateiname_ohne_jahr": "only_filename_without_year",   // wire-compat for app build 18, remove after 2.0.0
        "nur_geraet_oder_verwalten": "only_device_or_manage",   // wire-compat for app build 18, remove after 2.0.0
        "nur_geraet_selbst": "only_device_self",   // wire-compat for app build 18, remove after 2.0.0
        "nur_idx": "only_idx",   // wire-compat for app build 18, remove after 2.0.0
        "nur_lokales_netz": "only_local_network",   // wire-compat for app build 18, remove after 2.0.0
        "nur_methode": "only_method",   // wire-compat for app build 18, remove after 2.0.0
        "nur_mit_status": "only_with_status",   // wire-compat for app build 18, remove after 2.0.0
        "ordner_unbekannt": "folder_unknown",   // wire-compat for app build 18, remove after 2.0.0
        "original_weg": "original_gone",   // wire-compat for app build 18, remove after 2.0.0
        "pfad_absolut": "path_absolute",   // wire-compat for app build 18, remove after 2.0.0
        "pfad_endung": "path_suffix",   // wire-compat for app build 18, remove after 2.0.0
        "pfad_ordner": "path_folder",   // wire-compat for app build 18, remove after 2.0.0
        "pfad_relativ": "path_relative",   // wire-compat for app build 18, remove after 2.0.0
        "pfad_unbekannt": "path_unknown",   // wire-compat for app build 18, remove after 2.0.0
        "pfad_vorhanden": "path_present",   // wire-compat for app build 18, remove after 2.0.0
        "pin_falsch": "pin_wrong",   // wire-compat for app build 18, remove after 2.0.0
        "pin_gesperrt": "pin_locked",   // wire-compat for app build 18, remove after 2.0.0
        "platz_knapp": "space_low",   // wire-compat for app build 18, remove after 2.0.0
        "playlist_unbekannt": "playlist_unknown",   // wire-compat for app build 18, remove after 2.0.0
        "positive_zahl": "positive_number",   // wire-compat for app build 18, remove after 2.0.0
        "poster_nicht_abrufbar": "poster_not_fetchable",   // wire-compat for app build 18, remove after 2.0.0
        "profil_farbe": "profile_color",   // wire-compat for app build 18, remove after 2.0.0
        "profil_name": "profile_name",   // wire-compat for app build 18, remove after 2.0.0
        "profil_pin": "profile_pin",   // wire-compat for app build 18, remove after 2.0.0
        "profil_standard": "profile_default",   // wire-compat for app build 18, remove after 2.0.0
        "profil_standard_wechseln": "profile_default_switch",   // wire-compat for app build 18, remove after 2.0.0
        "profil_symbol": "profile_symbol",   // wire-compat for app build 18, remove after 2.0.0
        "profil_unbekannt": "profile_unknown",   // wire-compat for app build 18, remove after 2.0.0
        "pruefbericht_bestanden_mit_abweichungen": "check_report_passed_with_deviations",   // wire-compat for app build 18, remove after 2.0.0
        "pruefbericht_menues": "check_report_menus",   // wire-compat for app build 18, remove after 2.0.0
        "pruefbericht_ohne_abweichung": "check_report_without_deviation",   // wire-compat for app build 18, remove after 2.0.0
        "pruefsumme_falsch": "checksum_wrong",   // wire-compat for app build 18, remove after 2.0.0
        "quelle_fest": "source_fixed",   // wire-compat for app build 18, remove after 2.0.0
        "quelle_gesperrt": "source_locked",   // wire-compat for app build 18, remove after 2.0.0
        "quelle_nicht_erreichbar": "source_unreachable",   // wire-compat for app build 18, remove after 2.0.0
        "quelle_ueberschneidung": "source_overlap",   // wire-compat for app build 18, remove after 2.0.0
        "quelle_unbekannt": "source_unknown",   // wire-compat for app build 18, remove after 2.0.0
        "recht_noetig": "permission_needed",   // wire-compat for app build 18, remove after 2.0.0
        "recht_unbekannt": "permission_unknown",   // wire-compat for app build 18, remove after 2.0.0
        "scan_fehler": "scan_error",   // wire-compat for app build 18, remove after 2.0.0
        "scan_fertig": "scan_done",   // wire-compat for app build 18, remove after 2.0.0
        "scan_fertig_mit_pruefsummen": "scan_done_with_checksums",   // wire-compat for app build 18, remove after 2.0.0
        "scan_laeuft_schon": "scan_already_running",   // wire-compat for app build 18, remove after 2.0.0
        "scan_liest": "scan_reading",   // wire-compat for app build 18, remove after 2.0.0
        "scan_neustart": "scan_restart",   // wire-compat for app build 18, remove after 2.0.0
        "scan_pruefsummen": "scan_checksums",   // wire-compat for app build 18, remove after 2.0.0
        "scan_pruefsummen_wartet": "scan_checksums_waiting",   // wire-compat for app build 18, remove after 2.0.0
        "scan_wartet": "scan_waiting",   // wire-compat for app build 18, remove after 2.0.0
        "schluesselbild_fehlt": "keyframe_missing",   // wire-compat for app build 18, remove after 2.0.0
        "schluesselbilder_zu_weit": "keyframes_too_far",   // wire-compat for app build 18, remove after 2.0.0
        "schon_eingerichtet": "already_set_up",   // wire-compat for app build 18, remove after 2.0.0
        "schon_umgewandelt": "already_converted",   // wire-compat for app build 18, remove after 2.0.0
        "sechs_ziffern": "six_digits",   // wire-compat for app build 18, remove after 2.0.0
        "segment_unbekannt": "segment_unknown",   // wire-compat for app build 18, remove after 2.0.0
        "sekunden_ab_null": "seconds_from_zero",   // wire-compat for app build 18, remove after 2.0.0
        "serie_kennung": "series_id",   // wire-compat for app build 18, remove after 2.0.0
        "serie_unbekannt": "series_unknown",   // wire-compat for app build 18, remove after 2.0.0
        "sicherung_ordner_fehlt": "backup_folder_missing",   // wire-compat for app build 18, remove after 2.0.0
        "sicherung_ordner_nur_lesbar": "backup_folder_read_only",   // wire-compat for app build 18, remove after 2.0.0
        "sicherung_ordner_ort": "backup_folder_location",   // wire-compat for app build 18, remove after 2.0.0
        "sicherung_ordner_schreiben": "backup_folder_write",   // wire-compat for app build 18, remove after 2.0.0
        "signatur_falsch": "signature_wrong",   // wire-compat for app build 18, remove after 2.0.0
        "sortierung_wert": "sort_value",   // wire-compat for app build 18, remove after 2.0.0
        "speicherort_unbekannt": "location_unknown",   // wire-compat for app build 18, remove after 2.0.0
        "sprachcode": "language_code",   // wire-compat for app build 18, remove after 2.0.0
        "spur_kein_bild": "track_no_image",   // wire-compat for app build 18, remove after 2.0.0
        "spur_unbekannt": "track_unknown",   // wire-compat for app build 18, remove after 2.0.0
        "spurliste": "track_list",   // wire-compat for app build 18, remove after 2.0.0
        "staffel_nummer": "season_number",   // wire-compat for app build 18, remove after 2.0.0
        "staffel_ohne_serie": "season_without_series",   // wire-compat for app build 18, remove after 2.0.0
        "standbild_unbekannt": "still_unknown",   // wire-compat for app build 18, remove after 2.0.0
        "stapel_titel_oder_serie": "batch_title_or_series",   // wire-compat for app build 18, remove after 2.0.0
        "stream_laeuft": "stream_running",   // wire-compat for app build 18, remove after 2.0.0
        "teil_nicht_in_quelle": "part_not_in_source",   // wire-compat for app build 18, remove after 2.0.0
        "textsprache": "text_language",   // wire-compat for app build 18, remove after 2.0.0
        "titel_gesperrt": "title_locked",   // wire-compat for app build 18, remove after 2.0.0
        "titel_gesperrt_am": "title_locked_at",   // wire-compat for app build 18, remove after 2.0.0
        "titel_gesperrt_am_von": "title_locked_at_by",   // wire-compat for app build 18, remove after 2.0.0
        "titel_gesperrt_von": "title_locked_by",   // wire-compat for app build 18, remove after 2.0.0
        "titel_unbekannt": "title_unknown",   // wire-compat for app build 18, remove after 2.0.0
        "titelstrom_ohne_zellen": "title_stream_without_cells",   // wire-compat for app build 18, remove after 2.0.0
        "titelstrom_playlist_leer": "title_stream_playlist_empty",   // wire-compat for app build 18, remove after 2.0.0
        "titelstrom_verschachtelt": "title_stream_nested",   // wire-compat for app build 18, remove after 2.0.0
        "titelstrom_winkel": "title_stream_angle",   // wire-compat for app build 18, remove after 2.0.0
        "tmdb_schluessel_format": "tmdb_key_format",   // wire-compat for app build 18, remove after 2.0.0
        "token_erneuert": "token_renewed",   // wire-compat for app build 18, remove after 2.0.0
        "token_fehlt": "token_missing",   // wire-compat for app build 18, remove after 2.0.0
        "token_unbekannt": "token_unknown",   // wire-compat for app build 18, remove after 2.0.0
        "token_ungueltig": "token_invalid",   // wire-compat for app build 18, remove after 2.0.0
        "ton_eingeschraenkt": "audio_limited",   // wire-compat for app build 18, remove after 2.0.0
        "ton_fehlt_hls": "audio_missing_hls",   // wire-compat for app build 18, remove after 2.0.0
        "ton_nicht_abspielbar": "audio_not_playable",   // wire-compat for app build 18, remove after 2.0.0
        "ton_nur_kern": "audio_core_only",   // wire-compat for app build 18, remove after 2.0.0
        "uebersprungen_abbild_fehlt": "skipped_disc_image_missing",   // wire-compat for app build 18, remove after 2.0.0
        "uebersprungen_auftrag_offen": "skipped_job_open",   // wire-compat for app build 18, remove after 2.0.0
        "uebersprungen_gleiche_datei": "skipped_same_file",   // wire-compat for app build 18, remove after 2.0.0
        "uebersprungen_nicht_gelesen": "skipped_not_read",   // wire-compat for app build 18, remove after 2.0.0
        "uebersprungen_technik_fehlt": "skipped_tech_missing",   // wire-compat for app build 18, remove after 2.0.0
        "uhrzeit_format": "time_format",   // wire-compat for app build 18, remove after 2.0.0
        "unterordner": "subfolder",   // wire-compat for app build 18, remove after 2.0.0
        "untertitel_ablegen": "subtitle_store",   // wire-compat for app build 18, remove after 2.0.0
        "untertitel_erkannt": "subtitles_recognized",   // wire-compat for app build 18, remove after 2.0.0
        "untertitel_erkennen_nur_datei": "recognize_subtitles_only_file",   // wire-compat for app build 18, remove after 2.0.0
        "untertitel_nicht_darstellbar": "subtitle_not_displayable",   // wire-compat for app build 18, remove after 2.0.0
        "untertitel_nicht_im_remux": "subtitle_not_in_remux",   // wire-compat for app build 18, remove after 2.0.0
        "untertitel_nur_erkennen": "subtitles_recognize_only",   // wire-compat for app build 18, remove after 2.0.0
        "untertitel_ungueltig": "subtitle_invalid",   // wire-compat for app build 18, remove after 2.0.0
        "untertitel_wird_gelesen": "subtitle_being_read",   // wire-compat for app build 18, remove after 2.0.0
        "untertitelbild_unbekannt": "subtitle_image_unknown",   // wire-compat for app build 18, remove after 2.0.0
        "untertitelspur_unbekannt": "subtitle_track_unknown",   // wire-compat for app build 18, remove after 2.0.0
        "vergangen": "in_past",   // wire-compat for app build 18, remove after 2.0.0
        "verschiedene_jahre": "different_years",   // wire-compat for app build 18, remove after 2.0.0
        "verschiedene_tmdb": "different_tmdb",   // wire-compat for app build 18, remove after 2.0.0
        "verschiedene_wikidata": "different_wikidata",   // wire-compat for app build 18, remove after 2.0.0
        "video_nicht_dekodierbar": "video_not_decodable",   // wire-compat for app build 18, remove after 2.0.0
        "video_schon": "video_already",   // wire-compat for app build 18, remove after 2.0.0
        "video_umwandeln_nur_dvd": "convert_video_only_dvd",   // wire-compat for app build 18, remove after 2.0.0
        "vorschaubild_nur_dvd": "thumbnail_only_dvd",   // wire-compat for app build 18, remove after 2.0.0
        "vorschlag_glaetten": "suggestion_smooth",   // wire-compat for app build 18, remove after 2.0.0
        "vorschlag_quelle_pruefen": "suggestion_check_source",   // wire-compat for app build 18, remove after 2.0.0
        "vorschlag_ton_umwandeln": "suggestion_convert_audio",   // wire-compat for app build 18, remove after 2.0.0
        "vorschlag_unbestaetigt": "suggestion_unconfirmed",   // wire-compat for app build 18, remove after 2.0.0
        "vorschlag_unpassend": "suggestion_mismatched",   // wire-compat for app build 18, remove after 2.0.0
        "vorschlag_video_umwandeln": "suggestion_convert_video",   // wire-compat for app build 18, remove after 2.0.0
        "wahrheitswert": "boolean",   // wire-compat for app build 18, remove after 2.0.0
        "wartet_auf_datei": "waiting_on_file",   // wire-compat for app build 18, remove after 2.0.0
        "wartet_auf_gleichzeitig": "waiting_on_concurrent",   // wire-compat for app build 18, remove after 2.0.0
        "wartet_auf_nachtfenster": "waiting_on_night_window",   // wire-compat for app build 18, remove after 2.0.0
        "wartet_auf_tagesgrenze": "waiting_on_day_limit",   // wire-compat for app build 18, remove after 2.0.0
        "wartet_auf_umwandler": "waiting_on_converter",   // wire-compat for app build 18, remove after 2.0.0
        "web_datei_fehlt": "web_file_missing",   // wire-compat for app build 18, remove after 2.0.0
        "weniger_als_laenge": "less_than_length",   // wire-compat for app build 18, remove after 2.0.0
        "wert_unbekannt": "value_unknown",   // wire-compat for app build 18, remove after 2.0.0
        "wert_unbekannt_bekannt": "value_unknown_known",   // wire-compat for app build 18, remove after 2.0.0
        "wikidata_kennung": "wikidata_id",   // wire-compat for app build 18, remove after 2.0.0
        "zeitpunkt": "timestamp",   // wire-compat for app build 18, remove after 2.0.0
        "ziel_codec_fehlt": "target_codec_missing",   // wire-compat for app build 18, remove after 2.0.0
        "ziel_nicht_beschreibbar": "target_not_writable",   // wire-compat for app build 18, remove after 2.0.0
        "zugang_ungueltig": "access_invalid",   // wire-compat for app build 18, remove after 2.0.0
        "zugang_widerrufen": "access_revoked",   // wire-compat for app build 18, remove after 2.0.0
    ]

    /// JSON keys of stored files and columns that never were on the wire (camelCase Codable keys).
    static let storedKeys: [String: String] = [
        "bildGrund": "imageReason",   // wire-compat for app build 18, remove after 2.0.0
        "bildNachweis": "imageAttribution",   // wire-compat for app build 18, remove after 2.0.0
    ]
}

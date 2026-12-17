# Gemeinsame Teile von installieren.sh und aktualisieren.sh (wird mit `source` geladen).
# shellcheck shell=bash disable=SC2034
#
# Zwei Probelaeufe, beide ohne root und auch auf macOS:
#   --probe        zeigt jeden Schritt, aendert nichts
#   --wurzel DIR   schreibt alle Dateien unter DIR (DIR/usr/local/bin/...), ueberspringt Benutzer,
#                  Rechte und systemctl; damit prueft scripts/pruefe-betrieb.sh das Ergebnis

KENNUNG=cinevia
# Name bis Server-Sitzung 77; alte_installation_umziehen holt eine solche Installation herueber
ALTE_KENNUNG=filmhort
SERVER_BIN=$KENNUNG-server
UMWANDLER_BIN=$KENNUNG-umwandler
DIENST_NUTZER=$KENNUNG
UMWANDLER_NUTZER=$KENNUNG-umwandler

BIN_ORDNER=/usr/local/bin
TEILEN_ORDNER=/usr/local/share/$KENNUNG
KONF_ORDNER=/etc/$KENNUNG
DATEN_ORDNER=/var/lib/$KENNUNG
UMWANDLER_DATEN=/var/lib/$KENNUNG-umwandler
UNIT_ORDNER=/etc/systemd/system

PROBE=0
WURZEL=""

meldung() { printf '%s\n' "$*"; }
warnung() { printf 'Warnung: %s\n' "$*" >&2; }
abbruch() { printf 'Fehler: %s\n' "$*" >&2; exit 1; }

# Pfad am Ziel (mit --wurzel darunter)
ziel() { printf '%s%s' "$WURZEL" "$1"; }

# Befehl ausfuehren oder (--probe) nur zeigen
tu() {
    if [ "$PROBE" = 1 ]; then printf '+ %s\n' "$*"; return 0; fi
    "$@"
}

# Befehl am System (Benutzer, Rechte, systemd): mit --wurzel uebersprungen
system_tu() {
    if [ -n "$WURZEL" ]; then printf '  (uebersprungen mit --wurzel: %s)\n' "$*"; return 0; fi
    tu "$@"
}

# stdin in eine Datei schreiben: schreibe ZIEL MODUS [EIGNER:GRUPPE]
schreibe() {
    local ziel=$1 modus=$2 eigner=${3:-}
    if [ "$PROBE" = 1 ]; then
        printf '+ schreibe %s (Modus %s%s):\n' "$ziel" "$modus" "${eigner:+, $eigner}"
        sed 's/^/|   /'
        return 0
    fi
    local tmp
    tmp=$(mktemp "$(dirname "$ziel")/.neu.XXXXXX")
    cat > "$tmp"
    chmod "$modus" "$tmp"
    [ -n "$eigner" ] && [ -z "$WURZEL" ] && chown "$eigner" "$tmp"
    mv -f "$tmp" "$ziel"
}

# install -m MODUS QUELLE ZIEL (atomar ueber eine Kopie daneben)
lege_ab() {
    local quelle=$1 ziel=$2 modus=$3
    if [ "$PROBE" = 1 ]; then printf '+ install -m %s %s %s\n' "$modus" "$quelle" "$ziel"; return 0; fi
    cp "$quelle" "$ziel.neu"
    chmod "$modus" "$ziel.neu"
    mv -f "$ziel.neu" "$ziel"
}

ordner() { # ordner PFAD MODUS [EIGNER:GRUPPE]
    tu mkdir -p "$1"
    tu chmod "$2" "$1"
    [ -n "${3:-}" ] && system_tu chown "$3" "$1"
    return 0
}

architektur() {
    case "$(uname -m)" in
        aarch64|arm64) echo aarch64 ;;
        x86_64|amd64) echo x86_64 ;;
        *) abbruch "Architektur $(uname -m) wird nicht unterstuetzt (nur aarch64 und x86_64)" ;;
    esac
}

sha256() {
    if command -v sha256sum >/dev/null; then sha256sum "$1" | cut -d' ' -f1
    else shasum -a 256 "$1" | cut -d' ' -f1; fi
}

# pruefsumme DATEI [ERWARTET]: gegen ERWARTET oder DATEI.sha256 (Format von sha256sum/shasum)
pruefsumme() {
    local datei=$1 soll=${2:-}
    [ -f "$datei" ] || abbruch "$datei fehlt"
    if [ -z "$soll" ]; then
        [ -f "$datei.sha256" ] || abbruch "$datei.sha256 fehlt (oder --sha256 angeben)"
        soll=$(cut -d' ' -f1 < "$datei.sha256")
    fi
    local ist
    ist=$(sha256 "$datei")
    [ "$ist" = "$soll" ] || abbruch "Pruefsumme von $datei falsch: $ist statt $soll"
    meldung "Pruefsumme ok: $(basename "$datei") $ist"
}

# Ordner mit Liste (web.sha256: "hash  web/pfad") pruefen
pruefe_liste() {
    local basis=$1 liste=$2 zeile soll pfad
    [ -f "$liste" ] || abbruch "$liste fehlt"
    while IFS= read -r zeile; do
        soll=${zeile%% *}; pfad=${zeile#*  }
        [ "$(sha256 "$basis/$pfad")" = "$soll" ] || abbruch "Pruefsumme falsch: $pfad"
    done < "$liste"
    meldung "Pruefsummen ok: $(wc -l < "$liste" | tr -d ' ') Dateien aus $(basename "$liste")"
}

braucht_root() {
    [ "$PROBE" = 1 ] && return 0
    [ -n "$WURZEL" ] && return 0
    [ "$(id -u)" = 0 ] || abbruch "bitte mit sudo aufrufen (oder --probe / --wurzel DIR zum Probelauf)"
    [ "$(uname -s)" = Linux ] || abbruch "nur unter Linux (Probelauf: --probe)"
    command -v systemctl >/dev/null || abbruch "systemctl fehlt; ohne systemd siehe docs/betrieb.md (Docker)"
}

# Port aus konfiguration.json (ohne jq: erste Zeile mit "port")
port_aus() {
    local p=""
    [ -f "$1" ] && p=$(sed -n 's/.*"port"[[:space:]]*:[[:space:]]*\([0-9][0-9]*\).*/\1/p' "$1" | head -1)
    echo "${p:-8443}"
}

tls_aus() {
    if [ -f "$1" ] && grep -q '"tls"[[:space:]]*:[[:space:]]*false' "$1"; then echo http; else echo https; fi
}

# JSON-Zeichenkette (Anfuehrungszeichen und Backslash maskiert)
json_text() { local s=${1//\\/\\\\}; s=${s//\"/\\\"}; printf '"%s"' "$s"; }

# Watchdog nur fuer ein Server-Binary, das sich bei systemd meldet (sd_notify, ab Server-Sitzung 31):
# ein aelteres liefe mit Type=notify nie an. Deshalb ein eigenes Drop-in, das installieren.sh und
# aktualisieren.sh (auch mit --zurueck) zum eingesetzten Binary passend schreiben oder entfernen.
# Danach daemon-reload.
watchdog_einrichten() {
    local p=$1 bin d
    [ "$p" = "$SERVER_BIN" ] || return 0
    [ -f "$(ziel "$UNIT_ORDNER/$p.service")" ] || [ "$PROBE" = 1 ] || return 0
    bin=$(ziel "$BIN_ORDNER/$p") d=$UNIT_ORDNER/$p.service.d
    # Text aus Systemd.bereit (Selbstschutz.swift); kurze Zeichenketten stehen nicht lesbar im Binary
    if [ -f "$bin" ] && grep -aq 'meldet sich beim Watchdog (sd_notify)' "$bin"; then
        ordner "$(ziel "$d")" 0755
        printf '%s\n' "# Von installieren.sh/aktualisieren.sh: das Binary meldet sich bei systemd (sd_notify)," \
            "# haengt es, startet systemd es nach WatchdogSec neu (docs/betrieb.md, Selbstschutz)." \
            "[Service]" "Type=notify" "NotifyAccess=main" "WatchdogSec=60" "TimeoutStartSec=300" \
            | schreibe "$(ziel "$d/watchdog.conf")" 0644
    else
        tu rm -f "$(ziel "$d/watchdog.conf")"
    fi
}

# Schreibrecht im Sicherungsordner (Server-Sitzung 59): die Unit erlaubt Schreiben nur unter /srv, /mnt, /media,
# /run/media und im Datenverzeichnis (ProtectSystem=strict). Liegt sicherungOrdner aus konfiguration.json woanders
# (etwa /data/sicherung oder unter /home), schreibt diese Funktion das Drop-in sicherung.conf mit ReadWritePaths,
# sonst entfernt sie ein altes. Danach daemon-reload. Der Ordner muss beim Start des Dienstes da sein, sonst
# bleibt er fuer den Dienst nur lesbar (installieren.sh --sicherung-nach legt ihn an).
sicherung_freigeben() {
    local konf d o
    konf=$(ziel "$KONF_ORDNER/konfiguration.json") d=$UNIT_ORDNER/$SERVER_BIN.service.d
    [ -f "$(ziel "$UNIT_ORDNER/$SERVER_BIN.service")" ] || [ "$PROBE" = 1 ] || return 0
    o=$(sed -n 's/.*"sicherungOrdner"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$konf" 2>/dev/null | head -1 || true)
    case "$o" in
        ""|/srv/*|/mnt/*|/media/*|/run/media/*|"$DATEN_ORDNER"|"$DATEN_ORDNER"/*)
            if [ -f "$(ziel "$d/sicherung.conf")" ]; then tu rm -f "$(ziel "$d/sicherung.conf")"; fi
            return 0 ;;
        /*) ;;
        *) warnung "sicherungOrdner $o ist kein absoluter Pfad"; return 0 ;;
    esac
    ordner "$(ziel "$d")" 0755
    printf '%s\n' "# Von installieren.sh/aktualisieren.sh: Schreibrecht im Sicherungsordner (sicherungOrdner in" \
        "# konfiguration.json); er liegt nicht unter den Orten der Unit. docs/betrieb.md, Sicherung." \
        "[Service]" "ReadWritePaths=\"-$o\"" \
        | schreibe "$(ziel "$d/sicherung.conf")" 0644
    meldung "Sicherung nach $o: Schreibrecht im Drop-in sicherung.conf"
}

# Helfer der Selbstaktualisierung (cinevia-aktualisieren.path/.service): Units und eine root-eigene Kopie
# von aktualisieren.sh mit gemeinsam.sh unter $TEILEN_ORDNER/werkzeug. Quelle: Ordner mit aktualisieren.sh
# und linux/. Ohne die Units im Ordner (aeltere Archive) nichts.
HELFER=$KENNUNG-aktualisieren
helfer_einrichten() {
    local quelle=$1 w=$TEILEN_ORDNER/werkzeug
    [ -f "$quelle/linux/$HELFER.path" ] && [ -f "$quelle/linux/$HELFER.service" ] && [ -f "$quelle/aktualisieren.sh" ] || return 0
    ordner "$(ziel "$w")" 0755
    ordner "$(ziel "$w/linux")" 0755
    lege_ab "$quelle/aktualisieren.sh" "$(ziel "$w/aktualisieren.sh")" 0755
    lege_ab "$quelle/linux/gemeinsam.sh" "$(ziel "$w/linux/gemeinsam.sh")" 0644
    lege_ab "$quelle/linux/$HELFER.path" "$(ziel "$UNIT_ORDNER/$HELFER.path")" 0644
    lege_ab "$quelle/linux/$HELFER.service" "$(ziel "$UNIT_ORDNER/$HELFER.service")" 0644
    system_tu systemctl daemon-reload
    system_tu systemctl enable --now "$HELFER.path"
    meldung "Selbstaktualisierung: $HELFER.path eingerichtet"
}

# Umbenennung Filmhort -> Cinevia (Server-Sitzung 77): eine Installation unter dem alten Namen wird herueber geholt,
# bevor die neue eingerichtet wird. Als root, einmal; danach ist nichts mehr zu tun (der alte Datenordner ist ein Link).
#   - Dienste filmhort-* stoppen und abmelden, ihre Units und Binaries entfernen (Links filmhort-server -> cinevia-server
#     bleiben fuer eigene Skripte)
#   - Nutzer filmhort/filmhort-umwandler in cinevia/cinevia-umwandler umbenennen (gleiche Kennung: die Dateien gehoeren
#     ihnen weiter, auch auf den Platten)
#   - /var/lib/filmhort, /var/lib/filmhort-umwandler und /etc/filmhort verschieben (rename, nichts kopiert), alter Ort
#     als Link auf den neuen; Pfade in konfiguration.json und umwandler.env nachziehen
#   - Drop-ins (quellen.conf, sicherung.conf, mounts.conf) zu den neuen Units mitnehmen
# Platten unter /srv/filmhort/<Name> und Sicherungen in .filmhort-sicherung bleiben, wo sie sind (fstab, Quellen).
alte_installation_umziehen() {
    local alt_daten=/var/lib/$ALTE_KENNUNG alt_konf=/etc/$ALTE_KENNUNG alt_teilen=/usr/local/share/$ALTE_KENNUNG
    local alt_umw=/var/lib/$ALTE_KENNUNG-umwandler u n neu d
    if [ ! -f "$(ziel $UNIT_ORDNER/$ALTE_KENNUNG-server.service)" ] && [ ! -f "$(ziel $UNIT_ORDNER/$ALTE_KENNUNG-umwandler.service)" ] \
        && { [ ! -d "$(ziel $alt_daten)" ] || [ -L "$(ziel $alt_daten)" ]; }; then
        return 0
    fi
    meldung "== Umzug der Installation $ALTE_KENNUNG -> $KENNUNG"
    for u in $ALTE_KENNUNG-aktualisieren.path $ALTE_KENNUNG-umwandler.service $ALTE_KENNUNG-server.service; do
        [ -f "$(ziel $UNIT_ORDNER/$u)" ] || continue
        system_tu systemctl disable --now "$u" 2>/dev/null || true
    done
    # Nutzer und Gruppen: umbenennen statt neu anlegen, damit Dateien und Rechte auf den Platten passen
    for n in "" -umwandler; do
        if [ -z "$WURZEL" ] && id "$ALTE_KENNUNG$n" >/dev/null 2>&1 && ! id "$KENNUNG$n" >/dev/null 2>&1; then
            system_tu usermod -l "$KENNUNG$n" -d "/var/lib/$KENNUNG$n" "$ALTE_KENNUNG$n"
            if getent group "$ALTE_KENNUNG$n" >/dev/null 2>&1 && ! getent group "$KENNUNG$n" >/dev/null 2>&1; then
                system_tu groupmod -n "$KENNUNG$n" "$ALTE_KENNUNG$n"
            fi
            meldung "Nutzer $ALTE_KENNUNG$n heisst jetzt $KENNUNG$n (Kennung $(id -u "$KENNUNG$n" 2>/dev/null || echo ?))"
        fi
    done
    # Ordner: verschieben, wenn das Ziel fehlt oder leer ist; der alte Pfad zeigt danach auf den neuen
    for paar in "$alt_daten:$DATEN_ORDNER" "$alt_umw:$UMWANDLER_DATEN" "$alt_konf:$KONF_ORDNER"; do
        d=${paar%%:*} neu=${paar#*:}
        [ -d "$(ziel "$d")" ] && [ ! -L "$(ziel "$d")" ] || continue
        if [ -d "$(ziel "$neu")" ] && [ -n "$(ls -A "$(ziel "$neu")" 2>/dev/null)" ]; then
            warnung "$neu ist nicht leer; $d bleibt, wo es ist (von Hand zusammenfuehren, docs/installation.md)"
            continue
        fi
        [ -d "$(ziel "$neu")" ] && tu rmdir "$(ziel "$neu")"
        tu mv "$(ziel "$d")" "$(ziel "$neu")"
        tu ln -s "$neu" "$(ziel "$d")"
        meldung "$d -> $neu (alter Pfad bleibt als Link)"
    done
    # Pfade in den Dateien, die installieren.sh geschrieben hat
    for d in "$KONF_ORDNER/konfiguration.json" "$KONF_ORDNER/umwandler.env"; do
        [ -f "$(ziel "$d")" ] || continue
        if grep -q -e "$alt_teilen" -e "$alt_daten" "$(ziel "$d")"; then
            tu sed -i.vor-$KENNUNG -e "s|$alt_teilen/|$TEILEN_ORDNER/|g" -e "s|$alt_daten\([/\"]\)|$DATEN_ORDNER\1|g" "$(ziel "$d")"
            meldung "Pfade in $d nachgezogen (vorher: $d.vor-$KENNUNG)"
        fi
    done
    # Eigene Drop-ins mitnehmen (watchdog.conf schreibt die Einrichtung neu)
    for u in server umwandler; do
        d=$(ziel "$UNIT_ORDNER/$ALTE_KENNUNG-$u.service.d")
        [ -d "$d" ] || continue
        ordner "$(ziel "$UNIT_ORDNER/$KENNUNG-$u.service.d")" 0755
        for f in "$d"/*.conf; do
            [ -f "$f" ] || continue
            case "$(basename "$f")" in watchdog.conf) continue ;; esac
            [ -e "$(ziel "$UNIT_ORDNER/$KENNUNG-$u.service.d")/$(basename "$f")" ] && continue
            sed -e "s/$ALTE_KENNUNG-$u/$KENNUNG-$u/g" "$f" | schreibe "$(ziel "$UNIT_ORDNER/$KENNUNG-$u.service.d")/$(basename "$f")" 0644
            meldung "Drop-in $(basename "$f") nach $KENNUNG-$u.service.d"
        done
        tu rm -rf "$d"
    done
    for u in $ALTE_KENNUNG-server.service $ALTE_KENNUNG-umwandler.service $ALTE_KENNUNG-aktualisieren.path $ALTE_KENNUNG-aktualisieren.service; do
        [ -f "$(ziel $UNIT_ORDNER/$u)" ] && tu rm -f "$(ziel $UNIT_ORDNER/$u)"
    done
    for n in server umwandler; do
        tu rm -f "$(ziel $BIN_ORDNER/$ALTE_KENNUNG-$n.alt)"
        if [ -f "$(ziel $BIN_ORDNER/$ALTE_KENNUNG-$n)" ] && [ ! -L "$(ziel $BIN_ORDNER/$ALTE_KENNUNG-$n)" ]; then
            tu rm -f "$(ziel $BIN_ORDNER/$ALTE_KENNUNG-$n)"
            tu ln -s "$KENNUNG-$n" "$(ziel $BIN_ORDNER/$ALTE_KENNUNG-$n)"
        fi
    done
    [ -d "$(ziel "$alt_teilen")" ] && tu rm -rf "$(ziel "$alt_teilen")"
    system_tu systemctl daemon-reload
    meldung "Umzug fertig; weiter mit der Einrichtung unter dem neuen Namen"
}

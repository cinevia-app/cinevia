# Migration of installations under older names, run by install-server.sh and update.sh (through
# migrate_old_installation in linux/common.sh) before anything is installed. As root, once; afterwards there is
# nothing left to do. Uses the helpers of linux/common.sh (target, run, run_system, write_file, make_dir, say, warn).
#
# 1. Filmhort -> Cinevia (server session 77): services filmhort-*, user filmhort, /var/lib/filmhort, /etc/filmhort.
# 2. German names -> English names (2.0.0), everything outside the data folder (the server renames the files in its
#    data folder itself at startup, LegacyV1+DataFolder.swift):
#      units      cinevia-umwandler.service -> cinevia-converter.service,
#                 cinevia-aktualisieren.path/.service -> cinevia-update.path/.service
#      drop-ins   cinevia-server.service.d/quellen.conf -> sources.conf, sicherung.conf -> backup.conf;
#                 cinevia-umwandler.service.d/* -> cinevia-converter.service.d/
#      /etc       konfiguration.json -> configuration.json, konfiguration.handstart.json -> configuration.manual-start.json,
#                 umwandler.env -> converter.env (OPTIONEN= -> OPTIONS=, old option names translated),
#                 umwandler.token -> converter.token
#      user       cinevia-umwandler -> cinevia-converter (same UID, files on the disks stay theirs)
#      folders    /var/lib/cinevia-umwandler -> /var/lib/cinevia-converter (old path stays as a link),
#                 /usr/local/share/cinevia/werkzeug -> tools (written again by setup_helper), betrieb.md -> operations.md
#      binaries   cinevia-umwandler -> cinevia-converter (link under the old name), <program>.alt -> <program>.previous
#    A file is only renamed when the new name does not exist yet; nothing is copied or deleted that holds data.
#    The units are written again by the calling script (new unit files from the same archive).
#
# Sets LEGACY_V1_CONVERTER_UNIT=1 when an old converter unit was replaced (the caller installs the new one) and
# LEGACY_V1_CONVERTER_ACTIVE=1 when it was enabled (the caller enables and starts the new one).
# shellcheck shell=bash disable=SC2034

LEGACY_V1_OLD_ID=filmhort   # wire-compat for app build 18, remove after 2.0.0
LEGACY_V1_CONVERTER=umwandler   # wire-compat for app build 18, remove after 2.0.0
LEGACY_V1_HELPER=aktualisieren   # wire-compat for app build 18, remove after 2.0.0
LEGACY_V1_BACKUP_KEY=sicherungOrdner   # wire-compat for app build 18, remove after 2.0.0
LEGACY_V1_BACKUP_DIR=sicherung   # wire-compat for app build 18, remove after 2.0.0: /srv/cinevia/<disk>/.cinevia-sicherung
# Names in data folders of older versions, for install-server.sh --data-from and --restore (the server itself
# renames them at startup)
LEGACY_V1_CATALOG=katalog.sqlite   # wire-compat for app build 18, remove after 2.0.0
LEGACY_V1_CONFIGURATION=konfiguration.json   # wire-compat for app build 18, remove after 2.0.0
LEGACY_V1_SOURCES=quellen.json   # wire-compat for app build 18, remove after 2.0.0
LEGACY_V1_RUNNING_FILE=laeuft   # wire-compat for app build 18, remove after 2.0.0
LEGACY_V1_SNAPSHOT=stand.json   # wire-compat for app build 18, remove after 2.0.0
LEGACY_V1_SNAPSHOT_PREFIX=sicherung-   # wire-compat for app build 18, remove after 2.0.0: snapshot folders of older servers
LEGACY_V1_PART=teil   # wire-compat for app build 18, remove after 2.0.0: unfinished snapshot sicherung-<time>.teil
LEGACY_V1_DATA_FILES=(katalog.sqlite katalog.sqlite-wal zugang.sqlite zugang.sqlite-wal abgleich.sqlite abgleich.sqlite-wal
    einstellungen.json quellen.json aktualisierung/kanal-vertrauen.json bilder untertitel)   # wire-compat for app build 18, remove after 2.0.0
LEGACY_V1_CONVERTER_UNIT=0
LEGACY_V1_CONVERTER_ACTIVE=0

# Old -> new file names below /etc/cinevia, and old -> new drop-in names of the server unit
LEGACY_V1_ETC_FILES=(
    "konfiguration.json:configuration.json"   # wire-compat for app build 18, remove after 2.0.0
    "konfiguration.handstart.json:configuration.manual-start.json"   # wire-compat for app build 18, remove after 2.0.0
    "umwandler.env:converter.env"   # wire-compat for app build 18, remove after 2.0.0
    "umwandler.token:converter.token"   # wire-compat for app build 18, remove after 2.0.0
)
LEGACY_V1_DROP_INS=(
    "quellen.conf:sources.conf"   # wire-compat for app build 18, remove after 2.0.0
    "sicherung.conf:backup.conf"   # wire-compat for app build 18, remove after 2.0.0
)

# legacy_v1_migrate [names]: both steps (install-server.sh), or with "names" only step 2 (update.sh: an installation
# under the former product name needs install-server.sh, which sets up the units)
legacy_v1_migrate() {
    [ "${1:-}" = names ] || legacy_v1_migrate_filmhort
    legacy_v1_migrate_names
}

# mv OLD NEW below --root, if OLD exists and NEW does not; the old path stays as a link (folders only)
legacy_v1_move_folder() {
    local old=$1 new=$2
    [ -d "$(target "$old")" ] && [ ! -L "$(target "$old")" ] || return 0
    if [ -d "$(target "$new")" ] && [ -n "$(ls -A "$(target "$new")" 2>/dev/null)" ]; then
        warn "$new is not empty; $old stays where it is (merge by hand, docs/installation.md)"
        return 0
    fi
    [ -d "$(target "$new")" ] && run rmdir "$(target "$new")"
    run mv "$(target "$old")" "$(target "$new")"
    run ln -s "$new" "$(target "$old")"
    say "$old -> $new (the old path stays as a link)"
}

# Rename user and group OLD to NEW (same UID: files and permissions on the disks stay correct)
legacy_v1_rename_user() {
    local old=$1 new=$2 home=$3
    [ -z "$ROOT_DIR" ] && id "$old" >/dev/null 2>&1 && ! id "$new" >/dev/null 2>&1 || return 0
    run_system usermod -l "$new" -d "$home" "$old"
    if getent group "$old" >/dev/null 2>&1 && ! getent group "$new" >/dev/null 2>&1; then
        run_system groupmod -n "$new" "$old"
    fi
    say "User $old is now $new (UID $(id -u "$new" 2>/dev/null || echo ?))"
}

# Drop-ins of OLD.service.d to NEW.service.d (watchdog.conf is written again by the setup)
legacy_v1_move_drop_ins() {
    local old=$1 new=$2 d f
    d=$(target "$UNIT_DIR/$old.service.d")
    [ -d "$d" ] || return 0
    make_dir "$(target "$UNIT_DIR/$new.service.d")" 0755
    for f in "$d"/*.conf; do
        [ -f "$f" ] || continue
        case "$(basename "$f")" in watchdog.conf) continue ;; esac
        [ -e "$(target "$UNIT_DIR/$new.service.d")/$(basename "$f")" ] && continue
        sed -e "s/$old/$new/g" "$f" | write_file "$(target "$UNIT_DIR/$new.service.d")/$(basename "$f")" 0644
        say "Drop-in $(basename "$f") moved to $new.service.d"
    done
    run rm -rf "$d"
}

# Filmhort -> Cinevia (server session 77). Disks below /srv/filmhort/<name> and backups in .filmhort-sicherung stay
# where they are (fstab, sources).
legacy_v1_migrate_filmhort() {
    local f=$LEGACY_V1_OLD_ID c=$LEGACY_V1_CONVERTER u d n
    local old_data=/var/lib/$f old_conf=/etc/$f old_share=/usr/local/share/$f
    if [ ! -f "$(target "$UNIT_DIR/$f-server.service")" ] && [ ! -f "$(target "$UNIT_DIR/$f-$c.service")" ] \
        && { [ ! -d "$(target "$old_data")" ] || [ -L "$(target "$old_data")" ]; }; then
        return 0
    fi
    say "== Moving the installation $f -> $ID"
    for u in $f-$LEGACY_V1_HELPER.path $f-$c.service $f-server.service; do
        [ -f "$(target "$UNIT_DIR/$u")" ] || continue
        run_system systemctl disable --now "$u" 2>/dev/null || true
    done
    legacy_v1_rename_user "$f" "$SERVICE_USER" "$DATA_DIR"
    legacy_v1_rename_user "$f-$c" "$CONVERTER_USER" "$CONVERTER_DATA"
    legacy_v1_move_folder "$old_data" "$DATA_DIR"
    legacy_v1_move_folder "/var/lib/$f-$c" "$CONVERTER_DATA"
    legacy_v1_move_folder "$old_conf" "$CONF_DIR"
    # Paths in the files that the installer wrote (still under their old names; step 2 renames them)
    for d in "$CONF_DIR/konfiguration.json" "$CONF_DIR/$c.env"; do   # language-check: german-data
        [ -f "$(target "$d")" ] || continue
        if grep -q -e "$old_share" -e "$old_data" "$(target "$d")"; then
            run sed -i.before-$ID -e "s|$old_share/|$SHARE_DIR/|g" -e "s|$old_data\([/\"]\)|$DATA_DIR\1|g" "$(target "$d")"
            say "Paths in $d updated (before: $d.before-$ID)"
        fi
    done
    legacy_v1_move_drop_ins "$f-server" "$SERVER_BIN"
    legacy_v1_move_drop_ins "$f-$c" "$CONVERTER_BIN"
    for u in $f-server.service $f-$c.service $f-$LEGACY_V1_HELPER.path $f-$LEGACY_V1_HELPER.service; do
        [ -f "$(target "$UNIT_DIR/$u")" ] && run rm -f "$(target "$UNIT_DIR/$u")"
    done
    for n in server $c; do
        run rm -f "$(target "$BIN_DIR/$f-$n.alt")"   # language-check: german-data
        if [ -f "$(target "$BIN_DIR/$f-$n")" ] && [ ! -L "$(target "$BIN_DIR/$f-$n")" ]; then
            run rm -f "$(target "$BIN_DIR/$f-$n")"
            [ "$n" = server ] && run ln -s "$SERVER_BIN" "$(target "$BIN_DIR/$f-$n")"
            [ "$n" = server ] || run ln -s "$CONVERTER_BIN" "$(target "$BIN_DIR/$f-$n")"
        fi
    done
    [ -d "$(target "$old_share")" ] && run rm -rf "$(target "$old_share")"
    # The converter unit was a Filmhort unit: the caller installs the new one
    [ -f "$(target "$CONF_DIR/$c.env")" ] || [ -f "$(target "$CONF_DIR/converter.env")" ] && LEGACY_V1_CONVERTER_UNIT=1
    run_system systemctl daemon-reload
    say "Move done; the German file names follow in the next step"
}

# German -> English names outside the data folder (2.0.0)
legacy_v1_migrate_names() {
    local c=$LEGACY_V1_CONVERTER h=$LEGACY_V1_HELPER old_unit pair old new d e changed=0
    old_unit=$ID-$c
    # Nothing under an old name: nothing to do
    for d in "$UNIT_DIR/$old_unit.service" "$UNIT_DIR/$ID-$h.path" "$BIN_DIR/$old_unit" "/var/lib/$old_unit" "$SHARE_DIR/werkzeug"; do   # language-check: german-data
        [ -e "$(target "$d")" ] && [ ! -L "$(target "$d")" ] && changed=1
    done
    for pair in "${LEGACY_V1_ETC_FILES[@]}"; do [ -e "$(target "$CONF_DIR/${pair%%:*}")" ] && changed=1; done
    for pair in "${LEGACY_V1_DROP_INS[@]}"; do [ -e "$(target "$UNIT_DIR/$SERVER_BIN.service.d/${pair%%:*}")" ] && changed=1; done
    for e in "$BIN_DIR/$SERVER_BIN.alt" "$SHARE_DIR/betrieb.md"; do [ -e "$(target "$e")" ] && changed=1; done   # language-check: german-data
    [ "$changed" = 1 ] || return 0
    say "== Moving files and units to the English names (2.0.0)"

    # Units. The old helper's service may be the process that runs this script (self-update from 1.x): only its
    # .path is stopped; removing the unit files of a running service is fine, it runs to its end.
    if [ -f "$(target "$UNIT_DIR/$ID-$h.path")" ]; then
        run_system systemctl disable --now "$ID-$h.path" 2>/dev/null || true
    fi
    for u in "$ID-$h.path" "$ID-$h.service"; do
        [ -f "$(target "$UNIT_DIR/$u")" ] && run rm -f "$(target "$UNIT_DIR/$u")"
    done
    if [ -f "$(target "$UNIT_DIR/$old_unit.service")" ]; then
        LEGACY_V1_CONVERTER_UNIT=1
        if [ -z "$ROOT_DIR" ] && [ "$DRY_RUN" = 0 ] && systemctl is-enabled --quiet "$old_unit.service" 2>/dev/null; then
            LEGACY_V1_CONVERTER_ACTIVE=1
        fi
        run_system systemctl disable --now "$old_unit.service" 2>/dev/null || true
        legacy_v1_move_drop_ins "$old_unit" "$CONVERTER_BIN"
        run rm -f "$(target "$UNIT_DIR/$old_unit.service")"
    fi
    for pair in "${LEGACY_V1_DROP_INS[@]}"; do
        old=$UNIT_DIR/$SERVER_BIN.service.d/${pair%%:*} new=$UNIT_DIR/$SERVER_BIN.service.d/${pair#*:}
        [ -f "$(target "$old")" ] || continue
        if [ -e "$(target "$new")" ]; then warn "$new exists; $old stays (merge by hand)"; continue; fi
        run mv "$(target "$old")" "$(target "$new")"
        say "Drop-in $old -> $(basename "$new")"
    done

    # User and folders of the converter
    legacy_v1_rename_user "$old_unit" "$CONVERTER_USER" "$CONVERTER_DATA"
    legacy_v1_move_folder "/var/lib/$old_unit" "$CONVERTER_DATA"

    # Files in /etc/cinevia
    for pair in "${LEGACY_V1_ETC_FILES[@]}"; do
        old=$CONF_DIR/${pair%%:*} new=$CONF_DIR/${pair#*:}
        [ -f "$(target "$old")" ] && [ ! -L "$(target "$old")" ] || continue
        if [ -e "$(target "$new")" ]; then warn "$new exists; $old stays (no longer read)"; continue; fi
        run mv "$(target "$old")" "$(target "$new")"
        say "$old -> $new"
    done
    # converter.env: variable OPTIONEN -> OPTIONS, old option names of the converter -> new ones
    e=$(target "$CONVERTER_ENV")
    if [ -f "$e" ] && grep -q -e '^OPTIONEN=' -e '--schluessel' -e '--quelle-mount' "$e"; then   # language-check: german-data
        run sed -i.before-2.0 -e 's/^OPTIONEN=/OPTIONS=/' -e 's/--schluessel /--key /g' -e 's/--quelle-mount /--source-mount /g' \
            -e 's/^# Umwandler: .*/# Converter: server address and further options of cinevia-converter serve./' \
            -e 's/^# --schluessel: .*/# --key: key_fingerprint from GET \/api\/v2\/server (pinning; without it the system CA applies)./' "$e"   # language-check: german-data
        say "$CONVERTER_ENV: OPTIONS and option names updated (before: $CONVERTER_ENV.before-2.0)"
    fi

    # Binaries, tools and documentation
    if [ -f "$(target "$BIN_DIR/$old_unit")" ] && [ ! -L "$(target "$BIN_DIR/$old_unit")" ]; then
        if [ ! -e "$(target "$BIN_DIR/$CONVERTER_BIN")" ]; then
            run mv "$(target "$BIN_DIR/$old_unit")" "$(target "$BIN_DIR/$CONVERTER_BIN")"
        else
            run rm -f "$(target "$BIN_DIR/$old_unit")"
        fi
        run ln -s "$CONVERTER_BIN" "$(target "$BIN_DIR/$old_unit")"
        say "$BIN_DIR/$old_unit -> $CONVERTER_BIN (the old name stays as a link)"
    fi
    for n in "$SERVER_BIN:$SERVER_BIN" "$old_unit:$CONVERTER_BIN"; do
        old=$BIN_DIR/${n%%:*}.alt new=$BIN_DIR/${n#*:}.previous   # language-check: german-data
        [ -f "$(target "$old")" ] || continue
        if [ -e "$(target "$new")" ]; then run rm -f "$(target "$old")"; else run mv "$(target "$old")" "$(target "$new")"; fi
    done
    [ -d "$(target "$SHARE_DIR/werkzeug")" ] && run rm -rf "$(target "$SHARE_DIR/werkzeug")"   # language-check: german-data
    [ -f "$(target "$SHARE_DIR/betrieb.md")" ] && run rm -f "$(target "$SHARE_DIR/betrieb.md")"   # language-check: german-data
    run_system systemctl daemon-reload
    say "English names in place; the server renames the files in its data folder at its next start"
}

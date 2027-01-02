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
# The installation as it was before update.sh moved it from 1.x to 2.x (legacy_v1_save), for the way back
LEGACY_V1_SAVED=/var/lib/${ID:-cinevia}-before-2.0
LEGACY_V1_SAVED_NOW=0
LEGACY_V1_SERVER_ACTIVE=0
LEGACY_V1_UNITS=("${ID:-cinevia}-server.service" "${ID:-cinevia}-$LEGACY_V1_CONVERTER.service" "${ID:-cinevia}-$LEGACY_V1_HELPER.path")
# Folders in the data folder that the server only renames (new:old); they stay in place and are not copied
LEGACY_V1_DATA_FOLDERS=("images:bilder" "subtitles:untertitel" "backups:sicherungen")   # wire-compat for app build 18, remove after 2.0.0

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

# Is there an installation under the German names of 1.x (outside the data folder)?
legacy_v1_old_names() {
    local c=$LEGACY_V1_CONVERTER h=$LEGACY_V1_HELPER old_unit pair d e
    old_unit=$ID-$c
    for d in "$UNIT_DIR/$old_unit.service" "$UNIT_DIR/$ID-$h.path" "$BIN_DIR/$old_unit" "/var/lib/$old_unit" "$SHARE_DIR/werkzeug"; do   # language-check: german-data
        [ -e "$(target "$d")" ] && [ ! -L "$(target "$d")" ] && return 0
    done
    for pair in "${LEGACY_V1_ETC_FILES[@]}"; do [ -e "$(target "$CONF_DIR/${pair%%:*}")" ] && return 0; done
    for pair in "${LEGACY_V1_DROP_INS[@]}"; do [ -e "$(target "$UNIT_DIR/$SERVER_BIN.service.d/${pair%%:*}")" ] && return 0; done
    for e in "$BIN_DIR/$SERVER_BIN.alt" "$SHARE_DIR/betrieb.md"; do [ -e "$(target "$e")" ] && return 0; done   # language-check: german-data
    return 1
}

# Is the converter of 1.x installed under its old name?
legacy_v1_old_converter() {
    local b; b=$(target "$BIN_DIR/$ID-$LEGACY_V1_CONVERTER")
    [ -f "$b" ] && [ ! -L "$b" ]
}

# What legacy_v1_save copies and legacy_v1_put_back replaces outside the data folder: old and new names
legacy_v1_program_paths() {
    local n
    printf '%s\n' "$CONF_DIR" "$SHARE_DIR"
    for n in "$SERVER_BIN.service" "$CONVERTER_BIN.service" "$ID-$LEGACY_V1_CONVERTER.service"; do
        printf '%s\n' "$UNIT_DIR/$n" "$UNIT_DIR/$n.d" "$UNIT_DIR/$n.previous"
    done
    printf '%s\n' "$UNIT_DIR/$ID-update.path" "$UNIT_DIR/$ID-update.service" "$UNIT_DIR/$ID-$LEGACY_V1_HELPER.path" "$UNIT_DIR/$ID-$LEGACY_V1_HELPER.service"
    for n in "$SERVER_BIN" "$CONVERTER_BIN" "$ID-$LEGACY_V1_CONVERTER"; do
        printf '%s\n' "$BIN_DIR/$n" "$BIN_DIR/$n.previous" "$BIN_DIR/$n.alt"   # language-check: german-data
    done
}

# Files of the data folder that the 2.x server renames or converts (databases, settings, keys, update state). Not: the audit
# log (same name, only grows), lock files, folders that are only renamed, the update job and its archive.
legacy_v1_data_paths() {
    local d f; d=$(target "$DATA_DIR")
    for f in "$d"/* "$d"/tls "$d"/aktualisierung; do   # language-check: german-data
        case "$(basename "$f")" in audit.jsonl*|server.lock|server.sperre) continue ;; esac   # language-check: german-data
        if [ -f "$f" ] && [ ! -L "$f" ]; then printf '%s\n' "$DATA_DIR/$(basename "$f")"; continue; fi
        case "$(basename "$f")" in tls|aktualisierung) [ -d "$f" ] && printf '%s\n' "$DATA_DIR/$(basename "$f")" ;; esac   # language-check: german-data
    done | sort -u
}

# Before update.sh moves a 1.x installation: stop its server (its databases are copied, and nothing is renamed under a
# running server) and copy everything the way back needs. Aborts before any change if the space is missing.
legacy_v1_save() {
    local saved p need=0 have u
    legacy_v1_old_names || return 0
    saved=$(target "$LEGACY_V1_SAVED")
    if [ "$DRY_RUN" = 1 ]; then printf '+ stop %s, copy the 1.x installation to %s\n' "$SERVER_BIN" "$saved"; return 0; fi
    while IFS= read -r p; do
        [ -e "$(target "$p")" ] && need=$((need + $(du -sk "$(target "$p")" | cut -f1)))
    done < <(legacy_v1_program_paths; legacy_v1_data_paths)
    have=$(df -Pk "$(dirname "$saved")" | awk 'NR == 2 { print $4 }')
    [ "$have" -gt $((need + 51200)) ] || die "not enough space for a copy of the 1.x installation in $(dirname "$saved") ($((need / 1024 + 50)) MB needed, $((have / 1024)) MB free); nothing changed"
    rm -rf "$saved"
    mkdir -p "$saved/files" && chmod 0700 "$saved"
    if [ -z "$ROOT_DIR" ]; then
        for u in "${LEGACY_V1_UNITS[@]}"; do
            printf '%s %s %s\n' "$u" "$(systemctl is-enabled "$u" 2>/dev/null || true)" "$(systemctl is-active "$u" 2>/dev/null || true)"
        done > "$saved/units"
        if systemctl is-active --quiet "$SERVER_BIN.service"; then LEGACY_V1_SERVER_ACTIVE=1; fi
    fi
    # From here on a failure starts the old server again (legacy_v1_put_back)
    LEGACY_V1_SAVED_NOW=1
    run_system systemctl stop "$SERVER_BIN.service"
    while IFS= read -r p; do
        [ -e "$(target "$p")" ] || [ -L "$(target "$p")" ] || continue
        mkdir -p "$saved/files$(dirname "$p")"
        cp -a "$(target "$p")" "$saved/files$p"
    done < <(legacy_v1_program_paths; legacy_v1_data_paths)
    rm -f "$saved/files$DATA_DIR"/aktualisierung/auftrag.json "$saved/files$DATA_DIR"/aktualisierung/*.tar.gz   # language-check: german-data
    : > "$saved/complete"
    say "Copy of the 1.x installation for the way back: $LEGACY_V1_SAVED"
}

# Is $1 (a binary) the server that legacy_v1_save copied?
legacy_v1_is_saved_server() {
    local saved; saved=$(target "$LEGACY_V1_SAVED")
    [ -f "$saved/complete" ] && [ -f "$1" ] && cmp -s "$saved/files$BIN_DIR/$SERVER_BIN" "$1"
}

# Back to the 1.x installation from legacy_v1_save: programs, units, configuration under their old names, data as they were
# before the update. What the 2.x server wrote since then moves to a folder in the data folder; nothing is deleted.
legacy_v1_put_back() {
    local saved data aside p f pair old new u enabled active bad=0; saved=$(target "$LEGACY_V1_SAVED") data=$(target "$DATA_DIR")
    LEGACY_V1_SAVED_NOW=0
    if [ "$DRY_RUN" = 1 ]; then printf '+ put the 1.x installation back from %s\n' "$saved"; return 0; fi
    if [ ! -f "$saved/complete" ]; then
        # the copy itself failed: nothing was moved yet
        [ "$LEGACY_V1_SERVER_ACTIVE" = 1 ] && run_system systemctl start "$SERVER_BIN.service"
        rm -rf "$saved"; return 0
    fi
    for u in "$ID-update.path" "$CONVERTER_BIN.service"; do
        [ -f "$(target "$UNIT_DIR/$u")" ] && { run_system systemctl disable --now "$u" 2>/dev/null || true; }
    done
    run_system systemctl stop "$SERVER_BIN.service" || true
    while IFS= read -r p; do
        rm -rf "$(target "$p")"
        [ -e "$saved/files$p" ] || [ -L "$saved/files$p" ] || continue
        cp -a "$saved/files$p" "$(target "$p")" || bad=1
    done < <(legacy_v1_program_paths)
    legacy_v1_rename_user "$CONVERTER_USER" "$ID-$LEGACY_V1_CONVERTER" "/var/lib/$ID-$LEGACY_V1_CONVERTER"
    if [ -L "$(target "/var/lib/$ID-$LEGACY_V1_CONVERTER")" ] && [ -d "$(target "$CONVERTER_DATA")" ]; then
        rm -f "$(target "/var/lib/$ID-$LEGACY_V1_CONVERTER")"
        mv "$(target "$CONVERTER_DATA")" "$(target "/var/lib/$ID-$LEGACY_V1_CONVERTER")"
    fi

    # Data: the 2.x server has renamed and converted the files if it came that far
    if [ -e "$data/catalog.sqlite" ] || [ -e "$data/access.sqlite" ] || [ -e "$data/update" ] || [ -e "$data/tls/key.pem" ]; then
        aside=$data/from-2.x-$(date -u +%Y-%m-%dT%H%M%SZ)
        mkdir -p "$aside" && chmod 0700 "$aside"
        for f in "$data"/{catalog,access,lookup}.sqlite{,-wal,-shm} "$data"/{settings,configuration,sources,restored,backup-checked,away}.json \
            "$data"/running "$data"/update "$data"/tls; do
            if [ -e "$f" ]; then mv "$f" "$aside/"; fi
        done
        run_system chown -h "$SERVICE_USER:$SERVICE_USER" "$aside"
        say "What the 2.x server wrote (progress, pairings and settings since the update) is in $DATA_DIR/$(basename "$aside")"
    fi
    rm -f "$data/server.lock"
    for pair in "${LEGACY_V1_DATA_FOLDERS[@]}"; do
        new=$data/${pair%%:*} old=$data/${pair#*:}
        if [ -d "$new" ] && [ ! -e "$old" ]; then mv "$new" "$old"; fi
    done
    if [ -d "$saved/files$DATA_DIR" ]; then
        for f in "$saved/files$DATA_DIR"/*; do
            if [ -e "$f" ] && [ ! -e "$data/$(basename "$f")" ]; then cp -a "$f" "$data/" || bad=1; fi
        done
    fi

    if [ -z "$ROOT_DIR" ]; then
        systemctl daemon-reload
        while read -r u enabled active; do
            [ "$enabled" = enabled ] && { systemctl enable "$u" 2>/dev/null || true; }
            [ "$active" = active ] && { systemctl start "$u" || warn "$u does not start (journalctl -u $u -n 50)"; }
        done < "$saved/units"
    fi
    [ "$bad" = 0 ] || return 1   # the copy stays
    rm -rf "$saved"
    say "The 1.x installation is back (programs, units, configuration and data as before the update)"
}

# German -> English names outside the data folder (2.0.0)
legacy_v1_migrate_names() {
    local c=$LEGACY_V1_CONVERTER h=$LEGACY_V1_HELPER old_unit pair old new e
    old_unit=$ID-$c
    legacy_v1_old_names || return 0   # nothing under an old name: nothing to do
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

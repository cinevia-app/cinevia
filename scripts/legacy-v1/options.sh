# Old German option names of install.sh, install-server.sh and update.sh (before 2.0.0), kept as hidden aliases
# for callers written against them (setup tools, the 1.x self-update helper, own scripts). Sourced by the three
# scripts; build-linux.sh also inlines this file into the published install.sh (marker @legacy-v1-options@),
# which runs on its own (curl ... | sudo bash). Remove this folder after 2.0.0.
# shellcheck shell=bash

# legacy_v1_option ARG: the current name of an old option, otherwise ARG unchanged.
legacy_v1_option() {
    case "$1" in
        --quelle) printf '%s' --source ;;   # wire-compat for app build 18, remove after 2.0.0
        --archiv) printf '%s' --archive ;;   # wire-compat for app build 18, remove after 2.0.0
        --von) printf '%s' --from ;;   # wire-compat for app build 18, remove after 2.0.0
        --ohne-fragen) printf '%s' --non-interactive ;;   # wire-compat for app build 18, remove after 2.0.0
        --kopplung) printf '%s' --pairing-wait ;;   # wire-compat for app build 18, remove after 2.0.0
        --probe) printf '%s' --dry-run ;;   # wire-compat for app build 18, remove after 2.0.0
        --deinstallieren) printf '%s' --uninstall ;;   # wire-compat for app build 18, remove after 2.0.0
        --hilfe) printf '%s' --help ;;   # wire-compat for app build 18, remove after 2.0.0
        --wurzel) printf '%s' --root ;;   # wire-compat for app build 18, remove after 2.0.0
        --ohne-server) printf '%s' --without-server ;;   # wire-compat for app build 18, remove after 2.0.0
        --umwandler) printf '%s' --converter ;;   # wire-compat for app build 18, remove after 2.0.0
        --ohne-umwandler) printf '%s' --without-converter ;;   # wire-compat for app build 18, remove after 2.0.0
        --ohne-platten) printf '%s' --without-disks ;;   # wire-compat for app build 18, remove after 2.0.0
        --lsblk-datei) printf '%s' --lsblk-file ;;   # wire-compat for app build 18, remove after 2.0.0
        --schluessel) printf '%s' --key ;;   # wire-compat for app build 18, remove after 2.0.0
        --quelle-mount) printf '%s' --source-mount ;;   # wire-compat for app build 18, remove after 2.0.0
        --ohne-start) printf '%s' --without-start ;;   # wire-compat for app build 18, remove after 2.0.0
        --daten-loeschen) printf '%s' --delete-data ;;   # wire-compat for app build 18, remove after 2.0.0
        --wiederherstellen) printf '%s' --restore ;;   # wire-compat for app build 18, remove after 2.0.0
        --sicherung) printf '%s' --backup ;;   # wire-compat for app build 18, remove after 2.0.0
        --sicherung-nach) printf '%s' --backup-to ;;   # wire-compat for app build 18, remove after 2.0.0
        --staende) printf '%s' --snapshots ;;   # wire-compat for app build 18, remove after 2.0.0
        --daten-von) printf '%s' --data-from ;;   # wire-compat for app build 18, remove after 2.0.0
        --umwandler-token-von) printf '%s' --converter-token-from ;;   # wire-compat for app build 18, remove after 2.0.0
        --nur) printf '%s' --only ;;   # wire-compat for app build 18, remove after 2.0.0
        --zurueck) printf '%s' --rollback ;;   # wire-compat for app build 18, remove after 2.0.0
        --auftrag) printf '%s' --job ;;   # wire-compat for app build 18, remove after 2.0.0
        *) printf '%s' "$1" ;;
    esac
}

# legacy_v1_value VALUE: old option values (update.sh --only umwandler).
legacy_v1_value() {
    case "$1" in
        umwandler) printf '%s' converter ;;   # wire-compat for app build 18, remove after 2.0.0
        *) printf '%s' "$1" ;;
    esac
}

# Message codes

Texts that the server generates carry a stable code next to the English text and, if the
text contains values, the values as an object: `detail` with `detail_code` and `detail_values` (errors),
`text` with `text_code` and `text_values` (reasons and suggestion in negotiation), `reason` with
`reason_code` and `reason_values` (review list, duplicates), `value` with `value_code` and `value_values`
(evidence whose value is a server text), `message` with `message_code` and `message_values`
(jobs: messages of the server and codes that the converter sends with `PUT /jobs/{id}/progress`)
and `fields[].message_code`.

Rules for clients: translate by the code and replace `{name}` with the value (join lists with
", "); an unknown code means: show the English text. Codes keep their
meaning, new ones are added. If `detail_code` equals `code` in an error, there is no finer
message (yet). `reason_values` of the review list also carry `trust` (percent),
which the text appends as ", trust n %". A `hint` of a capability rule is
only in `text` (in parentheses), not in the values. Numbers are JSON numbers in the values;
clients format them for their language.

Partial messages: if the values contain `name_code` (and `name_values`) next to `name`, the value
is itself a message; clients translate it first and insert its text for `{name}`. This way
`field_invalid` carries the reason as `message` with `message_code` (e.g. `range_between` with `from`, `to`).
Values named `reason` in `poster_not_fetchable`, `header_unreadable`, `file_unreadable_reason`
and `result_not_written` are error texts of the system and stay untranslated.

`CineviaProtocol/scripts/messages.py` writes this page from `MessageCatalog+English.swift`.


## Errors (`detail_code`)

| Code | English | Values |
|---|---|---|
| `title_unknown` | Title {title_id} does not exist. | `title_id` |
| `candidate_unknown` | Title {title_id} has no candidate {candidate}. | `title_id`, `candidate` |
| `file_unknown` | File {file_id} does not exist. | `file_id` |
| `series_unknown` | Series {series_id} does not exist. | `series_id` |
| `source_unknown` | Source {source_id} does not exist. | `source_id` |
| `device_unknown` | Device {device_id} does not exist. | `device_id` |
| `token_unknown` | Token {token_id} does not exist. | `token_id` |
| `pairing_unknown` | Pairing {pairing_id} does not exist. | `pairing_id` |
| `invitation_unknown` | Invitation {invitation_id} does not exist. | `invitation_id` |
| `invitation_invalid` | This invitation does not work: wrong, expired or already used. Ask for a new one. |  |
| `invitations_full` | At most {count} invitations from this device can be open at once. Withdraw one or wait until one is used. | `count` |
| `invitation_not_waiting` | No device is waiting for approval under invitation {invitation_id}. | `invitation_id` |
| `approval_pending` | This device still has to be approved by the owner of the server. |  |
| `device_not_released` | The owner has not allowed this device to be used away from home. |  |
| `device_not_home` | Only a device paired at home can do that. This one came with an invitation or is no longer paired. |  |
| `away_off` | Access from the internet is not set up on this server. Switch it on in the web interface under Pairing and enter an address. |  |
| `away_check_off` | The check from outside is not set up on this server (awayCheck). |  |
| `performance_busy` | A performance check is already running on another device. Try again in a minute. |  |
| `performance_playing` | Somebody is watching right now. The check would disturb the film and measure wrong; start it when nothing is playing. |  |
| `performance_run_unknown` | This performance check has ended. Start a new one. |  |
| `performance_no_film` | The library has no film file that could be read for the check. |  |
| `away_no_tls` | Access from the internet needs TLS, and this server runs without it. |  |
| `away_port_busy` | Port {port} could not be opened, probably another program uses it. Choose another one. | `port` |
| `away_port_range` | The port must be between 1024 and 65535 and must not be {port}, the normal port of this server. | `port` |
| `away_address` | This is not a name or address. Enter it without https:// and without a path, such as home.example.org; at most four. |  |
| `away_address_local` | This address only works in the home network. Needed is the one of your line on the internet, or its DynDNS name. |  |
| `job_unknown` | Job {job_id} does not exist. | `job_id` |
| `location_unknown` | File {file_id} has no location {location_id}. | `file_id`, `location_id` |
| `path_unknown` | Unknown path {path} | `path` |
| `source_unreachable` | Source {source_id} is not reachable. | `source_id` |
| `file_unreadable` | File {file_id} is not readable. | `file_id` |
| `file_missing` | File {file_id} is missing (moved or deleted); its sidecar is still there. | `file_id` |
| `file_moving` | File {file_id} is no longer at its path; the scan will find out within {seconds} s whether it was only moved. | `file_id`, `seconds` |
| `field_invalid` | Field {field}: {message} | `field`, `message` |
| `json_missing` | JSON body missing |  |
| `request_too_large` | Request larger than {bytes} bytes | `bytes` |
| `method_not_allowed` | {method} is not allowed here | `method` |
| `token_missing` | Token missing (Authorization: Bearer ...) |  |
| `permission_needed` | This action requires the permission '{permission}'. | `permission` |
| `code_wrong` | Wrong code, {attempts} attempts left. | `attempts` |
| `pairing_completed` | Pairing {pairing_id} is already completed. Request a new one. | `pairing_id` |
| `pairing_discarded` | Pairing {pairing_id} was discarded after too many wrong codes. Request a new one. | `pairing_id` |
| `pairing_timed_out` | Pairing {pairing_id} has expired. Request a new one. | `pairing_id` |
| `subtitle_track_unknown` | Subtitle track {track} does not exist in {file_id}. | `track`, `file_id` |
| `subtitle_image_unknown` | Image {number} does not exist in subtitle track {track} of {file_id}. | `number`, `track`, `file_id` |
| `subtitle_being_read` | The image subtitles of {file_id} are being read ({percent} %, {before} ahead); please ask again after Retry-After. | `file_id`, `percent`, `before` |
| `never_played` | Title {title_id} has never been played. | `title_id` |
| `list_unknown` | List {list} does not exist (known: watchlist). | `list` |
| `not_on_list` | Title {title_id} is not on the list {list}. | `title_id`, `list` |
| `no_disc_image` | File {file_id} is not a disc image. | `file_id` |
| `no_disc_image_variant` | File {file_id} is not a variant in a disc image. | `file_id` |
| `in_disc_image_unknown` | {path} does not exist in the disc image. | `path` |
| `no_image` | No {kind} image for {title_id}. | `kind`, `title_id` |
| `no_poster` | No poster for {title_id}. | `title_id` |
| `pairing_off` | Pairing is turned off on this server (pairingOpen). |  |
| `token_renewed` | This token has already been renewed; it is only valid until it expires. |  |
| `profile_unknown` | Profile {profile_id} does not exist. | `profile_id` |
| `profile_name` | Name: 1 to 40 characters. |  |
| `profile_color` | Color as #RRGGBB. |  |
| `profile_symbol` | Symbol: 1 to 32 characters from a-z, 0-9, _ and -. |  |
| `profile_pin` | PIN: 4 to 8 digits. |  |
| `profile_default` | The default profile cannot be deleted; make another profile the default first. |  |
| `profile_default_switch` | To give up the default, make another profile the default. |  |
| `child_not_default` | A child profile cannot be the default profile. |  |
| `child_hours` | The hours need the form HH:MM, and the end has to be later than the start. |  |
| `kids_over_amount` | That is all for today. It goes on tomorrow. |  |
| `kids_over_film` | A film is too much for today. An episode still fits. |  |
| `kids_over_hours` | Watching is allowed from {from} to {to}. | `from`, `to` |
| `kids_times_off` | No time rules are on for this child. |  |
| `time_zone_unknown` | Unknown time zone: {value} | `value` |
| `kids_area_off` | The kids area is switched off; it starts with a parent PIN. |  |
| `parent_pin_needed` | This needs the parent PIN. |  |
| `parent_pin_wrong` | Wrong parent PIN. |  |
| `release_rule` | rule: released, hidden or null. |  |
| `pin_wrong` | Wrong PIN for the profile {profile}. | `profile` |
| `pin_locked` | Too many wrong PINs; try again in {seconds} seconds. | `seconds` |
| `already_set_up` | The server is already set up; further access via pairing or POST /tokens. |  |
| `only_local_network` | Setup only works from the local network (request from {address}). | `address` |
| `no_update` | Version {version} is not offered in the update channel. | `version` |
| `update_running` | An update is already running ({step}). | `step` |
| `update_channel_off` | No update channel configured (updateChannel). |  |
| `channel_certificate_unknown` | The channel {computer} presents a certificate this server does not trust (fingerprint {fingerprint}). Ask the channel's operator for the fingerprint and confirm it in the web client under Server, Update, Channel certificate, or set updateChannelFingerprint or updateChannelCA in the configuration. | `computer`, `fingerprint` |
| `channel_certificate_switched` | The channel {computer} presents a different key than confirmed (now {fingerprint}, confirmed {expected}). If its operator renewed the certificate, check and confirm the new fingerprint; otherwise do nothing, someone could be impersonating the channel. | `computer`, `fingerprint`, `expected` |
| `channel_ca_mismatch` | The certificate of the channel {computer} does not validate against the CA file {path} (fingerprint {fingerprint}). Check the CA file and the name in the channel's address, or set updateChannelFingerprint instead. | `computer`, `path`, `fingerprint` |
| `channel_ca_file_missing` | The channel's CA file is not readable: {path}. Check the path in updateChannelCA (the server reads it as its own user). | `path` |
| `channel_tls_failed` | Encrypted connection to the channel failed: {error}. Check the address in updateChannel. | `error` |
| `channel_without_tls` | The channel has no TLS (http://); there is no certificate to confirm. |  |
| `channel_trust_configuration` | Trust in the channel is set in the configuration (updateChannelFingerprint or updateChannelCA) and can only be changed there. |  |
| `channel_fingerprint_mismatch` | The channel now presents the fingerprint {now}, not {fingerprint}. Nothing saved; review the certificate again. | `now`, `fingerprint` |
| `update_stream_running` | Not installed: a stream was still running after waiting {minutes} minutes. Try again later or install with despite_stream (viewers will be notified of the restart). | `minutes` |
| `stream_running` | A stream is still running, and {minutes} minutes have already been waited. Try again later or install with despite_stream (viewers will be notified of the restart). | `minutes` |
| `channel_unreachable` | Release list not readable: {reason} | `reason` |
| `approval_invalid` | Release list invalid: {reason} | `reason` |
| `load_canceled` | Downloading the archive was canceled: {reason} | `reason` |
| `checksum_wrong` | SHA-256 of the archive does not match (expected {expected}, received {received}). | `expected`, `received` |
| `signature_wrong` | The archive's signature matches none of this server's keys. |  |
| `install_not_possible` | The server cannot update itself here: {reason} | `reason` |
| `install_failed` | Installation failed, the previous version stays: {reason} | `reason` |
| `new_version_fails_to_start` | The new version {version} does not start; reverting to the previous one. | `version` |
| `update_restart_needed` | Version {version} is installed and runs after a server restart. | `version` |
| `update_manual` | Archive checked at {path}; install with: {command} | `path`, `command` |
| `source_overlap` | {path} overlaps with the source {source_id}. | `path`, `source_id` |
| `source_fixed` | Source {source_id} is set in the configuration and stays (configuration.json or --source). | `source_id` |
| `request_limit` | Too many requests (at most {per_second} per second); try again in {seconds} seconds. | `per_second`, `seconds` |
| `age_rating` | Blocked for the profile {profile} (age rating). | `profile` |
| `age_rating_title` | Title {title_id} is blocked for this profile (age rating). | `title_id` |
| `only_device_or_manage` | Only the device itself or a token with 'manage' may do this. |  |
| `only_device_self` | Only the device itself reports its state (with its device token). |  |
| `mcp_off` | MCP is turned off on this server. |  |
| `no_web_client` | No web client set up (configuration webFolder). |  |
| `job_already_finished` | {job_id} is already {status}. | `job_id`, `status` |
| `job_not_retryable` | {job_id} is {status}; retrying is only possible after error or canceled. | `job_id`, `status` |
| `file_not_from_title` | File {file_id} does not belong to {title_id}. | `file_id`, `title_id` |
| `internal` | Internal error |  |
| `internal_encoding` | {what} cannot be encoded | `what` |
| `no_random_source` | No randomness available |  |
| `only_method` | only {method} | `method` |
| `token_invalid` | Token unknown, revoked or expired |  |
| `access_invalid` | Access invalid, expired or for a different file |  |
| `access_revoked` | Access revoked (token no longer valid) |  |
| `etag_stale` | Title {title_id} was changed in the meantime (now {etag}). Read it again and resend. | `title_id`, `etag` |
| `title_locked` | Confirmed. To change it, send locked=false as well. |  |
| `title_locked_at` | Confirmed on {at}. To change it, send locked=false as well. | `at` |
| `title_locked_by` | Confirmed by {from}. To change it, send locked=false as well. | `from` |
| `title_locked_at_by` | Confirmed on {at} by {from}. To change it, send locked=false as well. | `at`, `from` |
| `format_not_available` | Format not available for this track (offered: {offered}). | `offered` |
| `web_file_missing` | File not found |  |
| `poster_not_fetchable` | Poster currently not available: {reason} | `reason` |
| `file_unreadable_reason` | File {file_id} is not readable: {reason} | `file_id`, `reason` |
| `job_not_assigned` | {job_id} is {status} or with another converter; claim a new one | `job_id`, `status` |
| `job_reassigned` | {job_id}: receipt not confirmed in time, the job is being reassigned; stop working on it | `job_id` |
| `no_movie_without_series` | {title_id} is not a movie without a series. | `title_id` |
| `different_tmdb` | {title_a} and {title_b} have different TMDB IDs ({value_a} and {value_b}). | `title_a`, `title_b`, `value_a`, `value_b` |
| `different_wikidata` | {title_a} and {title_b} have different Wikidata IDs ({value_a} and {value_b}). | `title_a`, `title_b`, `value_a`, `value_b` |
| `different_years` | {title_a} and {title_b} have different years ({value_a} and {value_b}). | `title_a`, `title_b`, `value_a`, `value_b` |
| `playlist_unknown` | Playlist {playlist} does not exist. | `playlist` |
| `dvd_title_unknown` | Title {title} does not exist in the disc image. | `title` |
| `segment_unknown` | Segment {number} does not exist. | `number` |
| `keyframe_missing` | No keyframe for segment {number}. | `number` |
| `keyframes_too_far` | Segment {number}: keyframes too far apart. | `number` |
| `no_folder_in_disc_image` | {path} is not a folder in the disc image. | `path` |
| `no_disc_image_format` | File {file_id} is not a disc image (neither UDF nor ISO 9660). | `file_id` |

## HLS (`detail_code` for `/hls/`)

| Code | English | Values |
|---|---|---|
| `hls_part_unknown` | {name} does not exist under /hls. | `name` |
| `hls_no_audio` | HLS not possible: no audio track that HLS carries ({codecs}); have the audio converted. | `codecs` |
| `hls_container_video` | HLS not possible: {container} with {video} | `container`, `video` |
| `hls_video_codec` | HLS not possible: no H.264 or HEVC video track |  |
| `hls_no_cues` | HLS not possible: file without cues (keyframe index); rewrite it with mkvmerge |  |
| `hls_no_ts` | HLS not possible: not a transport stream |  |
| `hls_no_start` | HLS not possible: no parameter sets or no keyframe at the start |  |
| `hls_no_keyframes` | HLS not possible: no keyframes |  |
| `hls_no_bluray` | HLS not possible: not a Blu-ray disc image |  |
| `hls_playlist_empty` | HLS not possible: playlist without PlayItems |  |
| `hls_angle` | HLS not possible: playlist with angles |  |
| `hls_without_ep_map` | HLS not possible: {clip}.clpi without an EP map of the video track | `clip` |
| `hls_no_entries` | HLS not possible: no entry points in the EP map |  |

## Title stream (`detail_code` for `/title-stream`)

| Code | English | Values |
|---|---|---|
| `title_stream_playlist_empty` | no title stream: playlist without PlayItems |  |
| `title_stream_angle` | no title stream: playlist with angles |  |
| `title_stream_nested` | no title stream: nested cells (angles or seamless branching) |  |
| `title_stream_without_cells` | no title stream: title without cells |  |

## Body (`detail_code` for 400)

| Code | English | Values |
|---|---|---|
| `json_invalid` | not valid JSON |  |
| `json_field_missing` | field {field} missing | `field` |
| `json_wrong_type` | field {field}: wrong type | `field` |
| `json_value_invalid` | field {field}: invalid value | `field` |

## Reasons for a field error (`detail_values.message_code` for `field_invalid`)

| Code | English | Values |
|---|---|---|
| `range_between` | {from} to {to} | `from`, `to` |
| `range_seconds` | {from} to {to} seconds | `from`, `to` |
| `length` | {from} to {to} characters | `from`, `to` |
| `integer` | integer expected |  |
| `integer_from` | integer from {from} expected | `from` |
| `positive_number` | positive number |  |
| `not_negative` | not negative |  |
| `seconds_from_zero` | seconds from 0 |  |
| `boolean` | true or false |  |
| `timestamp` | timestamp per RFC 3339 |  |
| `in_past` | is in the past |  |
| `one_of` | one of {values} | `values` |
| `path_absolute` | absolute path expected |  |
| `no_folder` | {path} is not a folder | `path` |
| `unreadable` | {path} is not readable for the server | `path` |
| `source_locked` | {path} cannot be a source (root, system folder or the server's data directory) | `path` |
| `backup_folder_location` | {path}: backups only on a drive under /srv, /mnt, /media, /run/media (macOS /Volumes) or in the data directory | `path` |
| `backup_folder_missing` | {path} is missing (disk mounted?) | `path` |
| `backup_folder_read_only` | {path} is read-only for the service (systemd: ReadWritePaths in the drop-in, docs/operations.md) | `path` |
| `backup_folder_write` | {path}: the server has no write permission ({reason}) | `path`, `reason` |
| `night_window_format` | time from-to, e.g. 23:00-06:30 |  |
| `time_format` | time HH:MM, e.g. 03:30 |  |
| `tmdb_key_format` | TMDB key: 16 to 1024 characters without spaces (API key or read access token) |  |
| `fingerprint_format` | SHA-256 of the key (SPKI) as Base64, 44 characters |  |
| `not_one_of` | {values}, not {value} | `values`, `value` |
| `value_unknown` | {value} unknown | `value` |
| `value_unknown_known` | {value} unknown ({known}) | `value`, `known` |
| `does_not_exist` | {id} does not exist | `id` |
| `needs` | {command} needs {field} | `command`, `field` |
| `cursor` | cursor from next |  |
| `batch_title_or_series` | specify title_ids or series_id, not both |  |
| `season_without_series` | season only with series_id |  |
| `already_converted` | Title {title_id} already has a converted variant. | `title_id` |
| `cursor_param_is_after` | the continuation is called after (value from next of the previous page) |  |
| `permission_unknown` | unknown permission {permission} | `permission` |
| `at_least_one_permission` | at least one permission |  |
| `at_least_two_titles` | at least two different titles |  |
| `only_idx` | only idx (VobSub) |  |
| `six_digits` | six digits |  |
| `only_with_status` | only with status {status} | `status` |
| `name_or_capabilities` | name or capabilities required |  |
| `series_id` | TMDB ID of the series or id from GET /series (ser-...) |  |
| `season_number` | season number |  |
| `year_number` | year (four digits) |  |
| `year_order` | year_from not after year_to |  |
| `fsk_level` | one of the tiers {tiers} | `tiers` |
| `sort_value` | one of {values}, prefixed with - for descending | `values` |
| `text_language` | de or en (also ger, eng, deu, de-DE ...) |  |
| `wikidata_id` | Q followed by digits |  |
| `file_or_title` | specify file_id or title_id |  |
| `job_kind_server` | the server accepts {kinds} | `kinds` |
| `no_video` | variant has no video |  |
| `frame_rate_already` | variant already has {frame_rate} fps | `frame_rate` |
| `target_codec_missing` | target codec missing, e.g. eac3, flac, pcm |  |
| `no_target` | {codec} is not a target | `codec` |
| `track_list` | list of track numbers |  |
| `track_unknown` | track {track} does not exist | `track` |
| `no_track_convert` | no track to convert (DTS, DTS-HD, TrueHD) |  |
| `result_missing` | result missing; first PUT /jobs/{job_id}/result | `job_id` |
| `result_is` | result is {result} | `result` |
| `result_already_present` | result already exists ({file_id}) | `file_id` |
| `original_gone` | original is no longer in the catalog |  |
| `result_without_frame_rate` | result has no video with a frame rate |  |
| `result_frame_rate` | result has {actual} instead of {nominal} fps | `actual`, `nominal` |
| `result_without_codec` | result has no {codec} track | `codec` |
| `header_unreadable` | header not readable ({reason}) | `reason` |
| `part_not_in_source` | {path}.part is not in the source | `path` |
| `path_relative` | relative to the source, without . and .. |  |
| `path_folder` | in the original's folder ({folder}) or in {conversions} | `folder`, `conversions` |
| `path_suffix` | extension .{suffix} like target.container | `suffix` |
| `path_present` | {path} already exists | `path` |
| `more_than_length` | More data than Content-Length |  |
| `less_than_length` | {actual} instead of {nominal} bytes | `actual`, `nominal` |
| `result_not_written` | result not written: {reason} | `reason` |

## Negotiation (`Reason.text_code`, `Suggestion.text_code`)

| Code | English | Values |
|---|---|---|
| `container_unreadable` | the device cannot read the container {container} | `container` |
| `disc_encrypted` | this disc image is encrypted |  |
| `video_not_decodable` | the device cannot decode {codec} | `codec` |
| `resolution_too_high` | {width}x{height} above {max_width}x{max_height} | `width`, `height`, `max_width`, `max_height` |
| `frame_rate_too_high` | {frame_rate} fps above {max} | `frame_rate`, `max` |
| `hdr_fallback` | {hdr} is shown as {as} | `hdr`, `as` |
| `hdr_not_displayable` | HDR format {hdr} cannot be displayed | `hdr` |
| `bitrate_too_high` | {mbit} Mbit/s above {max_mbit} Mbit/s | `mbit`, `max_mbit` |
| `audio_core_only` | track {track} ({codec}, {language}) only as {core} core | `track`, `codec`, `language`, `core` |
| `audio_not_playable` | track {track} ({codec}, {language}) not playable | `track`, `codec`, `language` |
| `audio_limited` | track {track} ({codec}, {language}) only partly playable (no companion audio) | `track`, `codec`, `language` |
| `audio_missing_hls` | language {language} missing in HLS (only {codecs}) | `language`, `codecs` |
| `no_audio_playable` | no audio track playable ({codecs}) | `codecs` |
| `no_preferred_language` | no playable audio track in {languages} | `languages` |
| `subtitle_not_in_remux` | {count} subtitle track(s) not in the HLS remux | `count` |
| `subtitle_not_displayable` | {count} subtitle track(s) cannot be displayed ({formats}) | `count`, `formats` |
| `no_location` | no location reachable |  |
| `dv_only_in_original` | Dolby Vision only in the original |  |
| `suggestion_convert_audio` | Have the audio of {file_id} converted to {codec} (job convert_audio). | `file_id`, `codec` |
| `suggestion_convert_video` | Have the video of {file_id} converted to {codec} (the device cannot play MPEG-2) | `file_id`, `codec` |
| `suggestion_check_source` | No variant reachable; is the source mounted? |  |
| `suggestion_smooth` | Have a variant with {frame_rate} fps computed from {file_id} (job smooth). | `frame_rate`, `file_id` |

## Check reports (`detail_code` for `PUT /titles/{id}/check-reports`)

| Code | English | Values |
|---|---|---|
| `check_report_menus` | menus must be not_checked: the server does not play disc menus. |  |
| `check_report_passed_with_deviations` | result passed, but {count} deviation(s). | `count` |
| `check_report_without_deviation` | result deviations, but no deviation given. |  |

## Review list (`reason_code`)

| Code | English | Values |
|---|---|---|
| `only_filename` | Only the file name is known |  |
| `only_filename_without_year` | Only the file name is known, without a year |  |
| `no_identity` | No reliable identity |  |
| `suggestion_mismatched` | Suggestion with {count} mismatched pieces of evidence | `count` |
| `suggestion_unconfirmed` | Suggestion (origin {origin}), confirmation missing | `origin` |
| `same_id_other_name` | Same {ids}, different file name | `ids` |

## Candidates of the review list (`candidates[].reasons[].text_code`)

| Code | English | Values |
|---|---|---|
| `candidate_via_id` | Found via the known ID |  |
| `candidate_title_equal` | Title matches |  |
| `candidate_title_similar` | Title similar |  |
| `candidate_year_equal` | Year {year} as expected | `year` |
| `candidate_year_near` | Year {year} instead of {expected}, off by one year | `year`, `expected` |
| `candidate_year_different` | Year {year} instead of {expected} | `year`, `expected` |
| `candidate_runtime_matches` | Runtime {minutes} min matches the file | `minutes` |
| `candidate_runtime_different` | Runtime {minutes} min, the file has {file_minutes} min | `minutes`, `file_minutes` |
| `candidate_tmdb_id` | With TMDB ID |  |
| `candidate_is_series` | A series, but a movie is wanted |  |
| `candidate_is_movie` | A movie, but a series is wanted |  |
| `candidate_search_text` | Found via the shorter search text {search_text} | `search_text` |
| `candidate_only_match` | The only one with the same name; {count} more are only similarly named | `count` |

## Evidence (`value_code`)

| Code | English | Values |
|---|---|---|
| `episodes_ambiguous` | {count} episodes in one file, split by disc parts ambiguous | `count` |
| `whole_season` | whole season in one file, episodes open |  |
| `disc_part` | part {number}, {playlist} | `number`, `playlist` |

## Hints on evidence (`hint_code`)

| Code | English | Values |
|---|---|---|
| `runtime_other_variant` | Different variant possible: the file runs {minutes} min ({percent} %) longer | `minutes`, `percent` |
| `runtime_parts` | Part of a variant: {parts} parts run {minutes} min together | `parts`, `minutes` |

## Jobs (`message_code`)

| Code | English | Values |
|---|---|---|
| `waiting_on_converter` | Waiting for a converter |  |
| `waiting_on_night_window` | Waiting for the night window ({from} to {to}) | `from`, `to` |
| `convert_video_only_dvd` | convert_video is only available for DVD titles in a disc image |  |
| `video_already` | The video is already {codec} | `codec` |
| `companion_audio_not_possible` | No companion audio possible: {reason} | `reason` |
| `companion_audio_of_companion_audio` | An audio file does not get companion audio |  |
| `companion_audio_only_eac3` | Companion audio is only available as E-AC-3 |  |
| `companion_audio_already_present` | Companion audio already exists ({file_id}) | `file_id` |
| `target_not_writable` | The server may not write to {path}; the result is meant to go there (check the source's permissions, cinevia-server diagnosis) | `path` |
| `companion_audio_result` | Audio file does not match the job: {actual} instead of {nominal} E-AC-3 tracks without picture | `actual`, `nominal` |
| `thumbnail_only_dvd` | thumbnail is only available for DVD titles in a disc image |  |
| `image_only_thumbnail` | Only a thumbnail or backdrop_image job accepts an image as result ({job_id}) | `job_id` |
| `backdrop_not_possible` | No still image possible from this variant: {reason} | `reason` |
| `image_not_landscape` | A backdrop must be landscape ({width}x{height}) | `width`, `height` |
| `still_unknown` | There is no still image for {title_id} | `title_id` |
| `image_invalid` | Not a JPEG or too large (at most {bytes} bytes, {width} pixels) | `bytes`, `width` |
| `recognize_subtitles_only_file` | recognize_subtitles is only available for files, not for variants in a disc image |  |
| `track_no_image` | Track {track} is {format}, not an image subtitle (pgs, vobsub) | `track`, `format` |
| `language_code` | Language code such as ger, de or de-DE |  |
| `subtitles_recognize_only` | Only a recognize_subtitles job accepts a subtitle file as result ({job_id}) | `job_id` |
| `subtitles_recognized` | Subtitles recognized: {file} | `file` |
| `subtitle_invalid` | Not valid WebVTT: {reason} | `reason` |
| `subtitle_store` | Subtitle file not stored: {reason} | `reason` |
| `dvd_unreadable` | DVD not readable: {reason} | `reason` |
| `dvd_title_missing` | DVD title {title} does not exist in the disc image | `title` |
| `dvd_title_stream` | Title stream not possible: {reason} | `reason` |
| `enqueue_result` | {new} convert_video jobs created ({movies} movies, {episodes} episodes, {hours} h of film), {remaining} DVD titles remain | `new`, `movies`, `episodes`, `hours`, `remaining` |
| `enqueue_dry_run` | {new} convert_video jobs would be created ({movies} movies, {episodes} episodes, {hours} h of film), {remaining} DVD titles would remain | `new`, `movies`, `episodes`, `hours`, `remaining` |
| `skipped_job_open` | Job {job_id} is open ({status}) | `job_id`, `status` |
| `skipped_same_file` | Same file as {path} ({title_id}), counted there | `path`, `title_id` |
| `skipped_not_read` | Disc image without a variant in the catalog (header or technical data not read, or still being written) |  |
| `skipped_tech_missing` | Technical data of the disc image not read, video unknown |  |
| `skipped_disc_image_missing` | Disc image missing, only the sidecar is there (moved or deleted) |  |
| `cleanup` | {moved} orphaned sidecars moved to {target}, {title} titles removed, {remains} remain | `moved`, `target`, `title`, `remains` |
| `cleanup_dry_run` | {moved} orphaned sidecars would go to {target}, {title} titles would be removed, {remains} would remain | `moved`, `target`, `title`, `remains` |
| `cleanup_attached` | Stays: {attached} attached to {title_ids} | `attached`, `title_ids` |

## GET /sources/{id}/findings (server session 34): suggestion per orphaned sidecar

| Code | English | Values |
|---|---|---|
| `finding_move` | {candidate} has the name and size of the missing file: move it back to {path} | `candidate`, `path` |
| `finding_recompute` | {candidate} only matches by {matches}: compare the checksum, then move or clean up | `candidate`, `matches` |
| `finding_keep` | No matching file in the sources; {attached} attached to {title_ids}: bring the file back or give it up deliberately | `attached`, `title_ids` |
| `finding_sidecar_orphan` | No file with the same name or size in the sources: sidecar to {target} (clean up) | `target` |
| `finding_companion_audio_orphaned` | Audio file no longer matches {file_id} ({reason}); it stays in place, delete it by hand | `file_id`, `reason` |
| `waiting_on_concurrent` | Waiting until a converter is free (at most {concurrent} at a time) | `concurrent` |
| `waiting_on_day_limit` | Waiting for the next day (at most {per_day} per day) | `per_day` |
| `waiting_on_file` | Waiting: file {file_id} is missing, being moved, or its source is unreachable; starts as soon as it is back | `file_id` |
| `jobs_overview` | {waiting} waiting ({hours} h of film), {running} running, {done} done | `waiting`, `hours`, `running`, `done` |
| `jobs_overview_time` | {waiting} waiting ({hours} h of film), {running} running, {done} done; at {speed}x real time {compute_hours} h of compute time | `waiting`, `hours`, `running`, `done`, `speed`, `compute_hours` |

## Server session 48: plus open jobs of other kinds (the video part stays word for word)

| Code | English | Values |
|---|---|---|
| `jobs_overview_other` | {waiting} waiting ({hours} h of film), {running} running, {done} done; other kinds: {other_waiting} waiting, {other_running} running ({kinds}) | `waiting`, `hours`, `running`, `done`, `other_waiting`, `other_running`, `kinds` |
| `jobs_overview_time_other` | {waiting} waiting ({hours} h of film), {running} running, {done} done; at {speed}x real time {compute_hours} h of compute time; other kinds: {other_waiting} waiting, {other_running} running ({kinds}) | `waiting`, `hours`, `running`, `done`, `speed`, `compute_hours`, `other_waiting`, `other_running`, `kinds` |
| `scan_already_running` | A scan is already running for source {source_id} ({job_id}). | `source_id`, `job_id` |
| `folder_unknown` | Folder {path} does not exist in source {source_id}. | `path`, `source_id` |
| `subfolder` | A folder of the source, relative, without . and .. and without links |  |
| `scan_waiting` | Waiting for the running scan |  |
| `scan_reading` | Scanning {source_id}{subfolder} | `source_id`, `subfolder` |
| `scan_done` | {total} files read, {new} new, {changed} changed, {removed} removed; {title_new} titles new, {title_removed} removed | `total`, `new`, `changed`, `removed`, `title_new`, `title_removed` |
| `scan_checksums` | SHA-256: {done} of {total} files ({gb_done} of {gb_total} GB) | `done`, `total`, `gb_done`, `gb_total` |
| `scan_checksums_waiting` | SHA-256 waiting for the night window {night_window} ({done} of {total} files done) | `night_window`, `done`, `total` |
| `scan_done_with_checksums` | {total} files read, {new} new, {changed} changed, {removed} removed; {title_new} titles new, {title_removed} removed. SHA-256 for {checksums} files, {skipped} skipped | `total`, `new`, `changed`, `removed`, `title_new`, `title_removed`, `checksums`, `skipped` |
| `scan_error` | Scan failed: {error} | `error` |
| `scan_restart` | The server was stopped during the scan |  |

## From the converter (`message_code` for `error`, values in `details`)

| Code | English | Values |
|---|---|---|
| `result_inconsistent` | Self-check of the result: {count} findings: {findings} | `count`, `findings` |
| `space_low` | Low on space in {folder}: {free_gb} GB free, at least {at_least_gb} GB needed | `folder`, `free_gb`, `at_least_gb` |
| `companion_audio_check` | Self-check of the companion audio failed ({count} findings): {reason} | `count`, `reason` |
| `companion_audio_checked` | Companion audio done, self-check passed |  |

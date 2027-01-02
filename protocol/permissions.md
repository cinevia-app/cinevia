# Permission matrix

Every operation from `openapi.yaml` with the login it requires and the expected response
without a token and with a token that has exactly one permission. "through" means: neither 401 nor 403 (the
status then depends on the example, e.g. 404 for an unknown object). For devices and tokens the example
paths name someone else's object. Permissions do not include each other: even `manage`
may only do what it names explicitly. openapi.yaml states the same per operation as `x-permission`.

Checks: `PermissionMatrixTests` (server, all rows with every permission, plus comparison with openapi.yaml)
and check point S50 (check CLI; sends only requests that must be rejected).
`PermissionMatrix.markdown()` (CineviaProtocol) writes this page; `CINEVIA_GOLDEN=write swift test
--filter PermissionMatrix` in CineviaProtocol renews it.

| Method | Path | Login | without token | read | play | control | maintain | convert | manage | measure | invite | Hint |
|---|---|---|---|---|---|---|---|---|---|---|---|---|
| GET | `/server` | without token | through | through | through | through | through | through | through | through | through |  |
| GET | `/health` | without token | through | through | through | through | through | through | through | through | through | for health checks; request limit applies |
| GET | `/metrics` | `measure` | 401 | 403 | 403 | 403 | 403 | 403 | 403 | through | 403 | Prometheus text format |
| POST | `/setup` | without token | through | through | through | through | through | through | through | through | through | only while no token with manage exists, only from the local network (otherwise 409 or 403) |
| GET | `/setup/drives` | `manage` | 401 | 403 | 403 | 403 | 403 | 403 | through | 403 | 403 | mounted drives with suggestions for sources |
| GET | `/update` | `manage` | 401 | 403 | 403 | 403 | 403 | 403 | through | 403 | 403 | channel, available version, last run |
| POST | `/update/check` | `manage` | 401 | 403 | 403 | 403 | 403 | 403 | through | 403 | 403 | read the release list now |
| POST | `/update/install` | `manage` | 401 | 403 | 403 | 403 | 403 | 403 | through | 403 | 403 | load, check (SHA-256, Ed25519), install; 409 without a matching version |
| GET | `/update/channel/certificate` | `manage` | 401 | 403 | 403 | 403 | 403 | 403 | through | 403 | 403 | certificate of the channel for comparing; 409 without a channel, 502 unreachable |
| PUT | `/update/channel/trust` | `manage` | 401 | 403 | 403 | 403 | 403 | 403 | through | 403 | 403 | trust the channel's key; 409 different key or configuration |
| DELETE | `/update/channel/trust` | `manage` | 401 | 403 | 403 | 403 | 403 | 403 | through | 403 | 403 | remove trust set by the web client |
| GET | `/pairing` | `manage` | 401 | 403 | 403 | 403 | 403 | 403 | through | 403 | 403 | waiting pairings with code, for the web interface |
| POST | `/pairing` | without token | through | through | through | through | through | through | through | through | through | request pairing; attempt limit per origin |
| GET | `/pairing/{pairing_id}` | without token | through | through | through | through | through | through | through | through | through |  |
| POST | `/pairing/{pairing_id}/confirm` | without token | through | through | through | through | through | through | through | through | through | code instead of token |
| POST | `/pairing/{pairing_id}/approve` | `manage` | 401 | 403 | 403 | 403 | 403 | 403 | through | 403 | 403 | approval on the server, the device confirms by itself |
| GET | `/invitations` | `invite` or `manage` | 401 | 403 | 403 | 403 | 403 | 403 | through | 403 | through | without link and code; with `invite` only the own ones |
| POST | `/invitations` | `invite` or `manage` | 401 | 403 | 403 | 403 | 403 | 403 | through | 403 | through | link and code appear only in this response |
| DELETE | `/invitations/{invitation_id}` | `invite` or `manage` | 401 | 403 | 403 | 403 | 403 | 403 | through | 403 | through | withdraw; with `invite` only the own ones |
| POST | `/invitations/{invitation_id}/approve` | `manage` | 401 | 403 | 403 | 403 | 403 | 403 | through | 403 | 403 | lets a waiting device in |
| POST | `/invitations/challenge` | without token | through | through | through | through | through | through | through | through | through | first step of redeeming |
| POST | `/invitations/redeem` | without token | through | through | through | through | through | through | through | through | through | proof instead of token; attempt limit per network |
| GET | `/away` | `manage` | 401 | 403 | 403 | 403 | 403 | 403 | through | 403 | 403 | access from the internet as configured |
| PATCH | `/away` | `manage` | 401 | 403 | 403 | 403 | 403 | 403 | through | 403 | 403 | opens or closes the away port, only at home |
| POST | `/away/check` | `manage` | 401 | 403 | 403 | 403 | 403 | 403 | through | 403 | 403 | asks the check service, only on request |
| GET | `/performance/machine` | `read` | 401 | through | 403 | 403 | 403 | 403 | 403 | 403 | 403 | state of the server's machine, only at home |
| POST | `/performance/runs` | `play` | 401 | 403 | through | 403 | 403 | 403 | 403 | 403 | 403 | start a performance check; 409 while another one or a film is running |
| GET | `/performance/runs/{run_id}` | `play` | 401 | 403 | through | 403 | 403 | 403 | 403 | 403 | 403 | small answer for measuring the response time; only the device that started it |
| DELETE | `/performance/runs/{run_id}` | `play` | 401 | 403 | through | 403 | 403 | 403 | 403 | 403 | 403 | check finished |
| POST | `/performance/runs/{run_id}/disks` | `play` | 401 | 403 | through | 403 | 403 | 403 | 403 | 403 | 403 | reads from every source, writes nothing |
| GET | `/performance/runs/{run_id}/memory` | `play` | 401 | 403 | through | 403 | 403 | 403 | 403 | 403 | 403 | random bytes from memory: network alone |
| GET | `/performance/runs/{run_id}/film` | `play` | 401 | 403 | through | 403 | 403 | 403 | 403 | 403 | 403 | a piece of a random film: disk, server and network |
| GET | `/performance/reports` | `read` | 401 | through | 403 | 403 | 403 | 403 | 403 | 403 | 403 | own device; with `manage` all devices |
| POST | `/performance/reports` | `play` | 401 | 403 | through | 403 | 403 | 403 | 403 | 403 | 403 | result of a check or summary of a playback |
| DELETE | `/performance/reports` | `play` | 401 | 403 | through | 403 | 403 | 403 | 403 | 403 | 403 | own device; with `manage` all devices |
| GET | `/me` | Token | 401 | through | through | through | through | through | through | through | through |  |
| POST | `/me/renew` | Token | 401 | through | through | through | through | through | through | through | through |  |
| POST | `/me/away` | `play` | 401 | 403 | through | 403 | 403 | 403 | 403 | 403 | 403 | second access for outside; only a paired device released for it, only at home |
| PATCH | `/me` | `control` | 401 | 403 | 403 | through | 403 | 403 | 403 | 403 | 403 | select the active profile |
| GET | `/profiles` | `read` | 401 | through | 403 | 403 | 403 | 403 | 403 | 403 | 403 |  |
| POST | `/profiles` | `maintain` | 401 | 403 | 403 | 403 | through | 403 | 403 | 403 | 403 |  |
| GET | `/profiles/{profile_id}` | `read` | 401 | through | 403 | 403 | 403 | 403 | 403 | 403 | 403 |  |
| PATCH | `/profiles/{profile_id}` | `maintain` | 401 | 403 | 403 | 403 | through | 403 | 403 | 403 | 403 |  |
| DELETE | `/profiles/{profile_id}` | `maintain` | 401 | 403 | 403 | 403 | through | 403 | 403 | 403 | 403 |  |
| GET | `/kids` | `read` | 401 | through | 403 | 403 | 403 | 403 | 403 | 403 | 403 |  |
| PATCH | `/kids` | `control` | 401 | 403 | 403 | through | 403 | 403 | 403 | 403 | 403 | first parent PIN free, later unlock or `manage` |
| POST | `/kids/unlock` | `control` | 401 | 403 | 403 | through | 403 | 403 | 403 | 403 | 403 |  |
| DELETE | `/kids/unlock` | `control` | 401 | 403 | 403 | through | 403 | 403 | 403 | 403 | 403 |  |
| GET | `/kids/unrated` | `control` | 401 | 403 | 403 | through | 403 | 403 | 403 | 403 | 403 | also needs the unlock with the parent PIN |
| POST | `/kids/profiles` | `control` | 401 | 403 | 403 | through | 403 | 403 | 403 | 403 | 403 | also needs the unlock with the parent PIN |
| PATCH | `/kids/profiles/{profile_id}` | `control` | 401 | 403 | 403 | through | 403 | 403 | 403 | 403 | 403 | also needs the unlock with the parent PIN |
| DELETE | `/kids/profiles/{profile_id}` | `control` | 401 | 403 | 403 | through | 403 | 403 | 403 | 403 | 403 | also needs the unlock with the parent PIN |
| GET | `/kids/today` | `read` | 401 | through | 403 | 403 | 403 | 403 | 403 | 403 | 403 |  |
| GET | `/kids/profiles/{profile_id}/today` | `control` | 401 | 403 | 403 | through | 403 | 403 | 403 | 403 | 403 | also needs the unlock with the parent PIN |
| PATCH | `/kids/profiles/{profile_id}/today` | `control` | 401 | 403 | 403 | through | 403 | 403 | 403 | 403 | 403 | also needs the unlock with the parent PIN |
| GET | `/kids/profiles/{profile_id}/releases` | `control` | 401 | 403 | 403 | through | 403 | 403 | 403 | 403 | 403 | also needs the unlock with the parent PIN |
| GET | `/kids/releases/titles/{title_id}` | `control` | 401 | 403 | 403 | through | 403 | 403 | 403 | 403 | 403 | also needs the unlock with the parent PIN |
| PUT | `/kids/releases/titles/{title_id}` | `control` | 401 | 403 | 403 | through | 403 | 403 | 403 | 403 | 403 | also needs the unlock with the parent PIN |
| GET | `/kids/releases/series/{series_id}` | `control` | 401 | 403 | 403 | through | 403 | 403 | 403 | 403 | 403 | also needs the unlock with the parent PIN |
| PUT | `/kids/releases/series/{series_id}` | `control` | 401 | 403 | 403 | through | 403 | 403 | 403 | 403 | 403 | also needs the unlock with the parent PIN |
| GET | `/audit` | `manage` | 401 | 403 | 403 | 403 | 403 | 403 | through | 403 | 403 |  |
| GET | `/tokens` | `manage` | 401 | 403 | 403 | 403 | 403 | 403 | through | 403 | 403 |  |
| POST | `/tokens` | `manage` | 401 | 403 | 403 | 403 | 403 | 403 | through | 403 | 403 |  |
| DELETE | `/tokens/{token_id}` | own or `manage` | 401 | 403 | 403 | 403 | 403 | 403 | through | 403 | 403 | own one always, others with `manage` |
| GET | `/titles` | `read` | 401 | through | 403 | 403 | 403 | 403 | 403 | 403 | 403 |  |
| GET | `/export` | `manage` | 401 | 403 | 403 | 403 | 403 | 403 | through | 403 | 403 |  |
| GET | `/settings` | `manage` | 401 | 403 | 403 | 403 | 403 | 403 | through | 403 | 403 |  |
| PATCH | `/settings` | `manage` | 401 | 403 | 403 | 403 | 403 | 403 | through | 403 | 403 | night window, order, limits of the converter |
| GET | `/genres` | `read` | 401 | through | 403 | 403 | 403 | 403 | 403 | 403 | 403 |  |
| GET | `/series` | `read` | 401 | through | 403 | 403 | 403 | 403 | 403 | 403 | 403 |  |
| GET | `/series/{series_id}/episodes` | `read` | 401 | through | 403 | 403 | 403 | 403 | 403 | 403 | 403 |  |
| GET | `/series/{series_id}/images/{image_kind}` | `read` | 401 | through | 403 | 403 | 403 | 403 | 403 | 403 | 403 |  |
| GET | `/titles/{title_id}` | `read` | 401 | through | 403 | 403 | 403 | 403 | 403 | 403 | 403 |  |
| GET | `/titles/{title_id}/identity` | `read` | 401 | through | 403 | 403 | 403 | 403 | 403 | 403 | 403 |  |
| PUT | `/titles/{title_id}/identity` | `maintain` | 401 | 403 | 403 | 403 | through | 403 | 403 | 403 | 403 |  |
| GET | `/titles/{title_id}/check-reports` | `read` | 401 | through | 403 | 403 | 403 | 403 | 403 | 403 | 403 |  |
| PUT | `/titles/{title_id}/check-reports` | `maintain` | 401 | 403 | 403 | 403 | through | 403 | 403 | 403 | 403 |  |
| GET | `/titles/{title_id}/variants` | `read` | 401 | through | 403 | 403 | 403 | 403 | 403 | 403 | 403 |  |
| GET | `/titles/{title_id}/images/{image_kind}` | `read` | 401 | through | 403 | 403 | 403 | 403 | 403 | 403 | 403 |  |
| GET | `/titles/{title_id}/candidates/{candidate}/image` | `read` | 401 | through | 403 | 403 | 403 | 403 | 403 | 403 | 403 | poster of a candidate of the review list |
| GET | `/review` | `read` | 401 | through | 403 | 403 | 403 | 403 | 403 | 403 | 403 |  |
| POST | `/review/duplicates` | `maintain` | 401 | 403 | 403 | 403 | through | 403 | 403 | 403 | 403 |  |
| GET | `/files/{file_id}` | `read` | 401 | through | 403 | 403 | 403 | 403 | 403 | 403 | 403 |  |
| GET | `/files/{file_id}/stream` | `play` | 401 | 403 | through | 403 | 403 | 403 | 403 | 403 | 403 | also with an access URL (`?access=`) |
| HEAD | `/files/{file_id}/stream` | `play` | 401 | 403 | through | 403 | 403 | 403 | 403 | 403 | 403 |  |
| GET | `/files/{file_id}/content/{inner_path}` | `play` | 401 | 403 | through | 403 | 403 | 403 | 403 | 403 | 403 |  |
| GET | `/files/{file_id}/title-stream` | `play` | 401 | 403 | through | 403 | 403 | 403 | 403 | 403 | 403 |  |
| GET | `/files/{file_id}/hls/{hls_path}` | `play` | 401 | 403 | through | 403 | 403 | 403 | 403 | 403 | 403 |  |
| GET | `/files/{file_id}/subtitles` | `play` | 401 | 403 | through | 403 | 403 | 403 | 403 | 403 | 403 |  |
| GET | `/files/{file_id}/subtitles/{track}` | `play` | 401 | 403 | through | 403 | 403 | 403 | 403 | 403 | 403 |  |
| GET | `/files/{file_id}/subtitles/{track}/images/{number}` | `play` | 401 | 403 | through | 403 | 403 | 403 | 403 | 403 | 403 | PGS and VobSub from MKV |
| GET | `/files/{file_id}/chapters` | `play` | 401 | 403 | through | 403 | 403 | 403 | 403 | 403 | 403 |  |
| GET | `/files/{file_id}/offset` | `read` | 401 | through | 403 | 403 | 403 | 403 | 403 | 403 | 403 |  |
| PUT | `/files/{file_id}/offset` | `play` | 401 | 403 | through | 403 | 403 | 403 | 403 | 403 | 403 |  |
| GET | `/sources` | `read` | 401 | through | 403 | 403 | 403 | 403 | 403 | 403 | 403 | sources come from the configuration; root only with maintain or manage |
| POST | `/sources` | `manage` | 401 | 403 | 403 | 403 | 403 | 403 | through | 403 | 403 | add a folder as a source, without a restart |
| GET | `/sources/{source_id}` | `read` | 401 | through | 403 | 403 | 403 | 403 | 403 | 403 | 403 |  |
| DELETE | `/sources/{source_id}` | `manage` | 401 | 403 | 403 | 403 | 403 | 403 | through | 403 | 403 | only those added with POST /sources (removable), otherwise 409 |
| GET | `/sources/{source_id}/content` | `manage` | 401 | 403 | 403 | 403 | 403 | 403 | through | 403 | 403 | files as on the storage medium, with sidecar state |
| GET | `/sources/{source_id}/findings` | `manage` | 401 | 403 | 403 | 403 | 403 | 403 | through | 403 | 403 | orphaned sidecars with candidate and suggestion, read-only |
| GET | `/stills` | `manage` | 401 | 403 | 403 | 403 | 403 | 403 | through | 403 | 403 | stills from the library's own files, by default only unchecked ones |
| GET | `/stills/{title_id}/image` | `manage` | 401 | 403 | 403 | 403 | 403 | 403 | through | 403 | 403 | still image also before approval |
| POST | `/stills/{title_id}/approve` | `manage` | 401 | 403 | 403 | 403 | 403 | 403 | through | 403 | 403 | show the still as backdrop |
| POST | `/stills/{title_id}/discard` | `manage` | 401 | 403 | 403 | 403 | 403 | 403 | through | 403 | 403 | delete the still, new job at another position |
| POST | `/sources/{source_id}/scan` | `maintain` | 401 | 403 | 403 | 403 | through | 403 | 403 | 403 | 403 | ingest now, 202 with a job of kind scan, 409 if one is already running |
| POST | `/sources/{source_id}/cleanup` | `maintain` | 401 | 403 | 403 | 403 | through | 403 | 403 | 403 | 403 | orphaned sidecars to .orphaned/, ?probe=1 only counts |
| POST | `/playback/negotiate` | `play` | 401 | 403 | through | 403 | 403 | 403 | 403 | 403 | 403 |  |
| GET | `/devices` | `read` | 401 | through | 403 | 403 | 403 | 403 | 403 | 403 | 403 |  |
| GET | `/devices/{device_id}` | `read` | 401 | through | 403 | 403 | 403 | 403 | 403 | 403 | 403 |  |
| PATCH | `/devices/{device_id}` | `read`, own or `manage` | 401 | 403 | 403 | 403 | 403 | 403 | 403 | 403 | 403 |  |
| DELETE | `/devices/{device_id}` | `read`, own or `manage` | 401 | 403 | 403 | 403 | 403 | 403 | 403 | 403 | 403 |  |
| POST | `/devices/{device_id}/playback` | `control` | 401 | 403 | 403 | through | 403 | 403 | 403 | 403 | 403 |  |
| POST | `/devices/{device_id}/commands` | `control` | 401 | 403 | 403 | through | 403 | 403 | 403 | 403 | 403 |  |
| PUT | `/devices/{device_id}/state` | only the device itself | 401 | 403 | 403 | 403 | 403 | 403 | 403 | 403 | 403 | reported by the device itself |
| GET | `/progress` | `read` | 401 | through | 403 | 403 | 403 | 403 | 403 | 403 | 403 |  |
| GET | `/progress/{title_id}` | `read` | 401 | through | 403 | 403 | 403 | 403 | 403 | 403 | 403 |  |
| PUT | `/progress/{title_id}` | `play` | 401 | 403 | through | 403 | 403 | 403 | 403 | 403 | 403 |  |
| DELETE | `/progress/{title_id}` | `play` | 401 | 403 | through | 403 | 403 | 403 | 403 | 403 | 403 |  |
| GET | `/lists/{list}` | `read` | 401 | through | 403 | 403 | 403 | 403 | 403 | 403 | 403 |  |
| GET | `/lists/{list}/{title_id}` | `read` | 401 | through | 403 | 403 | 403 | 403 | 403 | 403 | 403 |  |
| PUT | `/lists/{list}/{title_id}` | `play` | 401 | 403 | through | 403 | 403 | 403 | 403 | 403 | 403 |  |
| DELETE | `/lists/{list}/{title_id}` | `play` | 401 | 403 | through | 403 | 403 | 403 | 403 | 403 | 403 |  |
| GET | `/events` | `read` | 401 | through | 403 | 403 | 403 | 403 | 403 | 403 | 403 |  |
| GET | `/jobs` | `read` | 401 | through | 403 | 403 | 403 | 403 | 403 | 403 | 403 |  |
| POST | `/jobs` | `maintain` | 401 | 403 | 403 | 403 | through | 403 | 403 | 403 | 403 |  |
| GET | `/jobs/{job_id}` | `read` | 401 | through | 403 | 403 | 403 | 403 | 403 | 403 | 403 |  |
| DELETE | `/jobs/{job_id}` | `maintain` | 401 | 403 | 403 | 403 | through | 403 | 403 | 403 | 403 |  |
| POST | `/jobs/{job_id}/retry` | `maintain` | 401 | 403 | 403 | 403 | through | 403 | 403 | 403 | 403 | create again after error or canceled |
| POST | `/jobs/claim` | `convert` | 401 | 403 | 403 | 403 | 403 | through | 403 | 403 | 403 |  |
| POST | `/jobs/batch` | `maintain` | 401 | 403 | 403 | 403 | through | 403 | 403 | 403 | 403 | one job per title or episode of a season |
| POST | `/jobs/enqueue` | `maintain` | 401 | 403 | 403 | 403 | through | 403 | 403 | 403 | 403 | convert_video for all DVD titles, ?probe=1 only counts |
| GET | `/jobs/overview` | `read` | 401 | through | 403 | 403 | 403 | 403 | 403 | 403 | 403 | status, remaining time and queue position |
| PUT | `/jobs/{job_id}/progress` | `convert` | 401 | 403 | 403 | 403 | 403 | through | 403 | 403 | 403 |  |
| PUT | `/jobs/{job_id}/result` | `convert` | 401 | 403 | 403 | 403 | 403 | through | 403 | 403 | 403 |  |

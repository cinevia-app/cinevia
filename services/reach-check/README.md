# Reachability check

Small service on a machine **outside** the home. It answers one question: is a port of the line that asks open from the internet, and
which server key answers there? A Cinevia server uses it when somebody presses "Test access" (`awayCheck` in its configuration,
`POST /api/v2/away/check`). Movies, titles, tokens and invitations never pass through it, and access from outside works without it.

```
POST /v1/check   Content-Type: application/json   {"port": 48443}
200 {"address": "198.51.100.7", "port": 48443, "result": "answer", "key": "<Base64 SHA-256 of the public key>"}
```

`result`: `answer` (TLS completed), `no_tls` (something else answers), `refused`, `timeout`, `unreachable`. `429` with `Retry-After` after 6 checks
in 10 minutes from one network.

## What it does not do

- It connects **only to the address the request came from**. Nobody can name an address, so it cannot scan others.
- Only port 443 and ports from 1024. One connection, one TLS handshake, no data sent afterwards.
- No file, no log. The network of the asker stays in memory for the rate limit, at most about ten minutes.
- It does not judge the key. The asking server compares it with its own, so the service learns nothing about that server except
  address, port and the public key that everybody sees who connects there.

## Running it

Python 3.12, standard library only. It trusts the header `X-Real-IP` and therefore must be reachable only through the proxy, which has to
**overwrite** that header with the real address of the connection:

`PROXY_NETWORK=<network> docker compose up -d`

```nginx
server {
    listen 443 ssl;
    server_name <host>;                       # ssl_certificate ... as usual
    access_log off;                           # otherwise the proxy writes down the addresses
    error_log /dev/null emerg;
    client_max_body_size 1k;
    location = /v1/check {
        proxy_pass http://reach-check:8080;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_read_timeout 15s;
    }
    location / { return 404; }
}
```

- No CDN in front: the connection has to come directly from the line that is tested. If the proxy sits behind Docker's own forwarding, check that
  `$remote_addr` is the public address and not that of the Docker network; otherwise every request gets `400` (`address`).
- The machine must not be on the line that is tested.
- Without IPv6 on the machine, publish only an A record. The check then covers IPv4.
- Country blocks on the machine also apply to people who want to test.

Test (Python 3.11 or newer, openssl): `python3 services/reach-check/test/reach_check_test.py`

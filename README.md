# Mail forwarding

**Forward addresses on your domains to existing mail accounts.**

`mwaeckerlin/mailforward` receives mail for configured aliases and forwards it to their destination accounts. The Postfix queue keeps messages while a destination is temporarily unavailable.

## Administration

### Alias mappings

`MAPPINGS` defines virtual aliases as a semicolon-separated list. `MAILHOST` sets the server's fully qualified hostname. If it is unset, the image uses the first domain in `LOCAL_DOMAINS`, or the alphabetically first virtual alias domain from `MAPPINGS` when `LOCAL_DOMAINS` is empty.

This example forwards `info@example.com` and `info@example.net` to `info@mycompany.com`:

```bash
docker run -d --restart unless-stopped --name mailforward -p 25:25 -v mailforward-spool:/var/spool/postfix -e 'MAPPINGS=info@example.com info@mycompany.com; info@example.net info@mycompany.com' mwaeckerlin/mailforward
```

The named `mailforward-spool` volume keeps the mail queue: postfix answers `250 Ok` as soon as a mail is safely queued — the sender never retries after that — and a deferred forward can sit in the queue for hours. Without the volume, a container recreate or image update silently destroys accepted-but-unforwarded mail.

The mail host name is `example.com`: it sorts before `example.net`, and neither `MAILHOST` nor `LOCAL_DOMAINS` is set.

Point each receiving domain's DNS `MX` record at the host running the container. [mwaeckerlin/bind](https://hub.docker.com/r/mwaeckerlin/bind) can serve the DNS records.

The image derives `virtual_alias_domains` from the mappings. Its DNS blocklist and optional greylisting settings are described below.


### Runtime

The image is headless: a small compiled `init` binary configures postfix from the environment and execs the postfix `master` daemon in container mode — no shell, no busybox, no package manager in the shipped image. `init --healthcheck` TCP-probes the SMTP listener on 127.0.0.1:25 and can be wired as a Docker healthcheck:

```yaml
healthcheck:
  test: ["CMD", "/usr/bin/init", "--healthcheck"]
```

Trade-off: the container starts as root — the postfix master needs it to bind port 25 and manage the mail queue — and every postfix service then drops privileges to the unprivileged `postfix` user per master.cf.


### DNS blocklists

The smtpd restrictions include DNSBL/RHSBL lookups (manitu, spamhaus). Set **`DISABLE_DNSBL`** to any non-empty value to strip them — for test or offline stacks whose resolver cannot answer the blocklist zones (each lookup would stall the SMTP dialogue until the resolver timeout). Trade-off: without the blocklists, known-bad senders are no longer rejected at connect time; leave it unset in production.

The zones themselves are configurable, space separated; every check keeps its place in the restriction lists, and `DISABLE_DNSBL` wins over both:

- **`DNSBL_SERVERS`** (default `ix.dnsbl.manitu.net sbl.spamhaus.org xbl.spamhaus.org`): the `reject_rbl_client` zones, looked up with the client's IP address.
- **`RHSBL_SERVERS`** (default `dbl.spamhaus.org`): the `reject_rhsbl_sender`, `reject_rhsbl_client` and `reject_rhsbl_helo` zones, looked up with the sender domain, the client host name and the HELO name.


### Networks and upstream

- **`MYNETWORKS`** (default `127.0.0.1/32 192.168.0.0/16 172.16.0.0/12 10.0.0.0/8`): the client networks allowed to relay, in postfix `mynetworks` syntax.
- **`RELAYHOST`** (default empty: deliver directly to the target MX): `host` or `host:port` of an upstream SMTP server that takes all outbound mail, written to postfix as `relayhost = [host]:port`.

All four are pinned by `tests/env-config.sh` (`npm test`), which reads the effective `postconf` value with and without each variable.


### PROXY protocol

| Port | Service | Open |
|------|---------|------|
| 25 | MX, server-to-server mail, opportunistic STARTTLS | always |
| 10025 | port 25 behind a load balancer, PROXY header required | `PROXY_PROTOCOL=yes` |

The ingress of a docker swarm replaces the client's address with an address of the ingress network ([moby/moby#25526](https://github.com/moby/moby/issues/25526)). Postfix then checks the blocklists, `mynetworks` and its connection limits against that address instead of the client's. A TCP load balancer such as HAProxy can hand on the real address in a PROXY header ([PROXY protocol](https://www.haproxy.org/download/2.9/doc/proxy-protocol.txt), version 1 or 2).

**`PROXY_PROTOCOL`** (default `no`): `yes` opens one more port beside each SMTP listener of `master.cf`, at the port number plus 10000, so 10025 beside 25. Each is a copy of its service in `master.cf` with `smtpd_upstream_proxy_protocol = haproxy` (`postscreen_upstream_proxy_protocol` where postscreen serves the port). A connection to 10025 must start with a PROXY header of version 1 or 2; postfix closes a connection without one before it sends a greeting. Postfix logs and checks the client's address from the header. Port 25 stays as it is and accepts no PROXY header, because containers of a stack connect to it directly. Any other value than `yes` or `no` stops the start with `invalid PROXY_PROTOCOL`. The start-up log names the opened ports: `**** PROXY protocol listeners: 10025 (smtp)`.

HAProxy forwards to the PROXY port with `send-proxy-v2` (or `send-proxy` for version 1) on its `server` line:

```haproxy
backend smtp
    mode tcp
    server mailforward mailforward:10025 send-proxy-v2
```

**Security: the PROXY port must stay unpublished.** Postfix has no list of trusted load balancers, so it believes the header of every connection on 10025. Whoever reaches that port can claim any client address: `127.0.0.1` from `mynetworks`, which skips the sender checks and the client blocklists of the recipient check, or an address that no blocklist lists. Publish only port 25, or only the load balancer's port, and keep 10025 reachable in the overlay network alone, where only the load balancer connects to it. The image leaves 10025 out of `EXPOSE`, so `docker run -P` does not publish it.

Pinned by `tests/proxy-protocol.sh` (`npm test`): a header of version 1 and one of version 2 on 10025, each with a client address that differs from the real source, and the log shows that address in its `connect from` line; a connection without a header gets no greeting on 10025; port 25 still greets without a header; after a restart there is still exactly one PROXY listener; with the default `PROXY_PROTOCOL=no` the port is neither configured nor answers; `PROXY_PROTOCOL=on` stops the start.


### Delivery limits

Both limits are deliberately high by default and configurable — a legitimate mail must never bounce because of an artificial default:

- **`MESSAGE_SIZE_LIMIT`** (bytes, default `107374182400` = 100 GiB, `0` = unlimited): maximum accepted message size; `mailbox_size_limit` is pinned to the same value.
- **`SMTP_HARD_ERROR_LIMIT`** (default `20`, the postfix standard): hard SMTP protocol errors per session before the connection is dropped. The image previously hardcoded `1`, which turned a single rejected recipient into an abrupt disconnect for the sending server.


### TLS

Run a letsencrypt client, e.g. the one that comes with [mwaeckerlin/reverse-proxy](https://hub.docker.com/r/mwaeckerlin/reverse-proxy), to get the certificates. Then simply mount `/etc/letsencrypt` into `/etc/letsencrypt`. If there are certificates for the maildomain, TLS is configured.

For `example.com`, the required files are:
 - `/etc/letsencrypt/live/example.com/fullchain.pem`
 - `/etc/letsencrypt/live/example.com/privkey.pem`

Opportunistic inbound and outbound TLS disable SSLv2 and SSLv3 while allowing older TLS peers to negotiate encryption. The TLS 1.2 minimum applies to mandatory TLS paths. These settings are inherited from `mwaeckerlin/smtp-relay`.


### Input validation

Every environment value is whitelist-validated at start-up before it is rendered into the virtual alias map or fed to `postconf` — a malformed value (embedded newline, stray metacharacters, out-of-range number) aborts the start with a clear `invalid <VAR>` error instead of rendering a broken or unsafe configuration. Pinned by `tests/config-validation.sh` (`npm test`).


### Greylisting

[Greylisting](https://wikipedia.org/wiki/Greylisting) temporarily defers delivery from a new sender. A sending mail server must retry before the message is accepted. Messages from senders that never retry remain undelivered.

To enable greylisting, run a separate greylisting milter and use the environment variable `GREYLIST` to specify its host name and optional port (default 10025). The historical companion image [mwaeckerlin/postgrey](https://hub.docker.com/r/mwaeckerlin/postgrey/) (milter-greylist on port 10025) is **deprecated and unmaintained** — it stays on Docker Hub for existing setups, but for maintained, score-based greylisting use the full [mwaeckerlin/mailservice](https://github.com/mwaeckerlin/mailservice) stack (rspamd) instead:

```yaml
services:
  postgrey:
    image: mwaeckerlin/postgrey
    # no published ports: the milter is only for mailforward — reach it
    # over the shared compose network, never from the host or beyond
  mailforward:
    image: mwaeckerlin/mailforward
    ports:
      - 25:25
    volumes:
      # production persistence bind-mount onto shared storage
      - type: bind
        source: /srv/volumes/reverse-proxy/letsencrypt
        target: /etc/letsencrypt
    environment:
      - 'GREYLIST=postgrey'
      - 'MAPPINGS=…'
```


## Development

```bash
npm run build
npm test
```

The tests check the image, configuration validation, environment overrides and the PROXY port. The [MailService suite](https://github.com/mwaeckerlin/mailservice) exercises forwarding and queue persistence with the other components.

## Related images

See also:
 - [mwaeckerlin/smtp-relay](https://hub.docker.com/r/mwaeckerlin/smtp-relay) for a simple open mail relay
 - [mwaeckerlin/smtp-relay-tls](https://hub.docker.com/r/mwaeckerlin/smtp-relay-tls) for a simple open mail relay with tls
 - [mwaeckerlin/mailforward](https://hub.docker.com/r/mwaeckerlin/mailforward) for a simple mail forwarder without own inbox
 - [mwaeckerlin/postfix](https://hub.docker.com/r/mwaeckerlin/postfix) for a full featured postfix server

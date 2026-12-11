Docker Image With Postfix Configuration For Mail Forwarding
===========================================================

Do you own several domains? Do you want to simply forward mails to
your domains to another mail account? Then you found the solution!

This docker image just forwards all mails to predefined aliases to
other accounts.

In `MAPPINGS`, you can define a semicolon separated list of virtual aliases.

Optionally you can specify your mail servers full qualified host name
in `MAILHOST`. By default, it is set to the first vitual alias domain
in `MAPPINGS`.

Example given:

You own `example.com` and `example.net` and you want to setup these
two domains to receive mails for `info@example.com` and
`info@example.net`, and forward these mails to the corresponding
account in your company `info@mycompany.com`.

    docker run -d --restart unless-stopped --name mailforward \
               -p 25:25 \
               -e 'MAPPINGS=info@example.com info@mycompany.com; info@example.net info@mycompany.com' \
               mwaeckerlin/mailforward
              
Mail host name is set to `example.com`, because `info@example.com` is
the first virtual alias and `MAILHOST` is not set.

Of course, you must setup DNS to specify the host where this container
runs as mail `MX` record for the domains you want to receive
mails. For this task, I use
[mwaeckerlin/bind](https://hub.docker.com/r/mwaeckerlin/bind).

That's all. Everything else (i.e. the `virtual_alias_domains`) is
setup from this information. The image already does a decent SPAM
prevention.


TLS
---

Run a letsencrypt client, e.g. the one that comes with
[mwaeckerlin/reverse-proxy](https://hub.docker.com/r/mwaeckerlin/reverse-proxy),
to get the certificates. Then simply mount `/etc/letsencrypt` into
`/etc/letsencrypt`. If there are certificates for the maildomain, TLS
is configured.

The requires files are, e.g. for domain `example.com`:
 - `/etc/letsencrypt/live/example.com/fullchain.pem`
 - `/etc/letsencrypt/live/example.com/privkey.pem`


Greylisting
-----------

There is a SPAM prevention algorithmus named
[greylisting](https://wikipedia.org/wiki/Greylisting), which means
that any new sender of emails is blocked for some times. Only if the
sender retries the mail is delivered. The advantage of this mechanism
is, that most spammers only try to send an email once, while correctly
implemented mailers must retry. So a lot of spam never reaches your
mailbox.

To enable greylisting, run a separate greylisting container, using
e.g. [mwaeckerlin/postgrey](https://hub.docker.com/r/mwaeckerlin/postgrey/),
then either link it to this container or use teh environment variable
`GREYLIST` to specify the greylisting container's url and port:

   docker run -d --restart unless-stopped --name postgrey \
              mwaeckerlin/postgrey
   docker run -d --restart unless-stopped --name mailforward \
              -p 25:25 \
              -e 'MAPPINGS=…' \
              --link postgrey:postgrey \
              mwaeckerlin/mailforward

Alternatively, e.g. for docker swarm, specify a yaml file:

```
version: '3.3'
services:
  postgrey:
    image: mwaeckerlin/postgrey
    ports:
      - 10023:10023
  mailforward:
    image: mwaeckerlin/mailforward
    ports:
      - 25:25
    volumes:
      - type: bind
        source: /srv/volumes/reverse-proxy/letsencrypt
        target: /etc/letsencrypt
    environment:
      - 'GREYLIST=postgrey:10023'
      - 'MAPPINGS=…'
```


PROXY protocol
--------------

| Port | Service | Open |
|------|---------|------|
| 25 | MX, server-to-server mail | always |
| 10025 | port 25 behind a load balancer, PROXY header required | `PROXY_PROTOCOL=yes` |

The ingress of a docker swarm replaces the client's address with an
address of the ingress network
([moby/moby#25526](https://github.com/moby/moby/issues/25526)).
Postfix then checks the blocklists, `mynetworks` and its connection
limits against that address instead of the client's. A TCP load
balancer such as HAProxy can hand on the real address in a PROXY header
([PROXY protocol](https://www.haproxy.org/download/2.9/doc/proxy-protocol.txt),
version 1 or 2).

`PROXY_PROTOCOL` (default `no`): `yes` opens one more port beside each
SMTP listener of `master.cf`, at the port number plus 10000, so 10025
beside 25. Each is a copy of its service in `master.cf` with
`smtpd_upstream_proxy_protocol = haproxy`
(`postscreen_upstream_proxy_protocol` where postscreen serves the
port). A connection to 10025 must start with a PROXY header of version
1 or 2; postfix closes a connection without one before it sends a
greeting. Postfix logs and checks the client's address from the header.
Port 25 stays as it is and accepts no PROXY header, because containers
of a stack connect to it directly. Any other value than `yes` or `no`
stops the start with `invalid PROXY_PROTOCOL`.

HAProxy forwards to the PROXY port with `send-proxy-v2` (or
`send-proxy` for version 1) on its `server` line:

```haproxy
backend smtp
    mode tcp
    server mailforward mailforward:10025 send-proxy-v2
```

**Security: the PROXY port must stay unpublished.** Postfix has no
list of trusted load balancers, so it believes the header of every
connection on 10025. Whoever reaches that port can claim any client
address: `127.0.0.1` from `mynetworks`, which skips the sender checks
and the client blocklists of the recipient check, or an address that no
blocklist lists. Publish only port 25, or only the load balancer's
port, and keep 10025 reachable in the overlay network alone, where only
the load balancer connects to it. The image leaves 10025 out of
`EXPOSE`, so `docker run -P` does not publish it.

Pinned by `tests/proxy-protocol.sh` (`npm test`).


Related Mail Servers
--------------------

See also:
 - [mwaeckerlin/smtp-relay](https://hub.docker.com/r/mwaeckerlin/smtp-relay) for a simple open mail relay
 - [mwaeckerlin/smtp-relay-tls](https://hub.docker.com/r/mwaeckerlin/smtp-relay-tls) for a simple open mail relay with tls
 - [mwaeckerlin/mailforward](https://hub.docker.com/r/mwaeckerlin/mailforward) for a simple mail forwarder without own inbox
 - [mwaeckerlin/postfix](https://hub.docker.com/r/mwaeckerlin/postfix) for a full featured postfix server

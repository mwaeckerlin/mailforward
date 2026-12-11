- 2026-12-11 **3.5.5**
    - `PROXY_PROTOCOL=yes` (default `no`) opens 10025 beside 25 for a TCP load balancer such as HAProxy: it accepts only connections with a PROXY header of version 1 or 2, and postfix checks and logs the client address from the header instead of the address of the swarm ingress. The port must stay unpublished, because postfix believes the header of every connection on it. A value other than `yes` or `no` stops the start with `invalid PROXY_PROTOCOL`.

- 2026-12-10 **3.5.4**
    - The guide explains alias forwarding, DNS and TLS setup, persistence and development in separate sections.
    - The default mail hostname follows `LOCAL_DOMAINS`, then the sorted alias domains, when `MAILHOST` is unset.
    - The tests build and remove the image through one script, and a push cancels the running pipeline of an earlier commit of the same branch.

- 2026-10-23 **3.5.3**
    - The weekly run also rebuilds the version lines 1, 2 and 3, published as `mwaeckerlin/mailforward:1`, `:2` and `:3` from the branches `1`, `2` and `3`, so every line gets the security fixes of its base images

- 2026-10-22 **3.5.2**
    - The DNS blocklists are chosen with `DNSBL_SERVERS` (client address lists, default manitu and spamhaus SBL/XBL) and `RHSBL_SERVERS` (domain lists, default spamhaus DBL); every check keeps its place in the restrictions, and `DISABLE_DNSBL` still removes them all
    - The networks allowed to relay are set with `MYNETWORKS`, and `RELAYHOST` sends all outbound mail through one host; unset, both behave as before
    - A test starts the image and reads the effective postfix configuration for every new variable, unset and set

- 2026-09-26 **3.5.1**
    - The image builds on arm64 as well as on amd64 and is published for both under one tag, built and published automatically on every change and every week

- 2026-07-20 **opportunistic TLS floor relaxed**
    - The TLS 1.2 floor now applies only to the mandatory TLS paths (authenticated / enforced TLS). Opportunistic inbound and outbound TLS keep every protocol except the broken SSLv2/SSLv3, so a legacy peer's mail is still encrypted rather than forced back to plaintext by a hard floor (RFC 7435; delivery before filtering). This `main.cf` is inherited by mwaeckerlin/postfix.
    - README: the greylisting example now notes that the companion postgrey image is deprecated (use the full mailservice/rspamd stack instead).

- 2026-07-18 **security hardening**
    - Every configuration value from the environment is now validated before use; a malformed value (for example an embedded newline that could smuggle extra configuration directives into the alias map or the postfix configuration) refuses to start with a clear `invalid <VAR>` error. Covered by the new config-validation test suite (`npm test`).
    - TLS setup modernised: the deprecated `smtpd_use_tls` / `smtpd_tls_eecdh_grade` switches and the hand-rolled 2015-era cipher list are gone (postfix's maintained defaults are stronger); the protocol floor is now TLS 1.2. STARTTLS stays opportunistic, so a legacy sender without TLS 1.2 falls back to plaintext and the mail still arrives — delivery before filtering.
    - The greylisting example in the README no longer publishes the milter port on the host and uses the milter-greylist port (10025) instead of the retired postgrey policy port.
    - New standalone compose example (loopback only, with healthcheck and persistent queue volume).

- 2026-07-18 **headless image**
    - The image no longer contains a shell, busybox or a package manager: a compiled `init` binary configures postfix from the environment and starts the postfix master daemon directly. The behaviour (virtual-alias forwarding from `MAPPINGS`, optional `GREYLIST` milter, TLS when a certificate for the mail domain is mounted) is unchanged.
    - The old bash/telnet `health.sh` is replaced by the built-in `init --healthcheck` TCP probe.
    - Delivery-affecting limits are now configurable with high defaults: `MESSAGE_SIZE_LIMIT` (default 100 GiB) and `SMTP_HARD_ERROR_LIMIT` (default 20, the postfix standard — the previously hardcoded 1 turned a single rejected recipient into an abrupt disconnect for the sending server).
    - New `DISABLE_DNSBL` switch (default off) strips the DNS-blocklist lookups from the smtpd restrictions — for test/offline stacks whose resolver cannot answer the blocklist zones.
    - The virtual alias map works again on current Alpine: alpine builds postfix without Berkeley DB, so the historical `hash:` map type no longer exists — every alias recipient drew a 451 temporary failure. The map is now compiled and looked up as `lmdb:` (alpine's default type), pinned by a real end-to-end forward test.
    - The mail queue (`/var/spool/postfix`) is now a declared volume: an accepted mail (`250 Ok`) is the server's responsibility and the sender never retries — a deferred forward must survive container recreates and image updates. The run example maps it to a named volume.

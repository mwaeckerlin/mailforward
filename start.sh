#!/bin/sh -ex

# options
echo "$MAPPINGS" | sed 's/; */\n/g' >/etc/postfix/virtual
ALIAS_DOMAINS="$(sed 's, .*,,g;s,^[^@]*@,,g' /etc/postfix/virtual | sort | uniq | tr '\n' ' ')"
ALL_DOMAINS="${LOCAL_DOMAINS}${ALIAS_DOMAINS:+ ${ALIAS_DOMAINS}}"
DOMAIN=${MAILHOST:-$(echo "${ALL_DOMAINS}" | sed 's,^\([^ ]*\).*,\1,')}

# greylisting milter use GREYLIST=host:port or GREYLIST=host (default port)
if [ -n "${GREYLIST}" ] && [ "${GREYLIST}" = "${GREYLIST%:*}" ]; then
    GREYLIST="${GREYLIST}:10025"
fi
if [ -n "${GREYLIST}" ] && ! postconf smtpd_milters | grep -q "inet:${GREYLIST}"; then
    postconf -e "smtpd_milters=inet:${GREYLIST}"
    postconf -e "non_smtpd_milters=inet:${GREYLIST}"
    postconf -e "milter_default_action=accept"
    postconf -e "milter_protocol=6"
    echo "**** Greylisting milter configured to use ${GREYLIST}"
fi

# check if letsencrypt certificates exist
if test -e /etc/letsencrypt/live/${DOMAIN}/fullchain.pem \
    -a -e /etc/letsencrypt/live/${DOMAIN}/privkey.pem; then
    postconf -e smtpd_tls_cert_file=/etc/letsencrypt/live/${DOMAIN}/fullchain.pem
    postconf -e smtpd_tls_key_file=/etc/letsencrypt/live/${DOMAIN}/privkey.pem
    postconf -e smtpd_tls_security_level=may
    echo "**** TLS configured for ${DOMAIN}"
fi

postconf -e "myhostname=${DOMAIN}"
postconf -e mydestination="$LOCAL_DOMAINS"
postconf -e virtual_alias_domains="$ALIAS_DOMAINS"
postconf -e "virtual_alias_maps=$(postconf -h default_database_type):/etc/postfix/virtual"
postmap /etc/postfix/virtual
postalias /etc/postfix/aliases

# PROXY_PROTOCOL=yes opens one more listener beside each smtpd or
# postscreen listener of master.cf, at its port + 10000 (smtp: 10025),
# for a TCP load balancer such as HAProxy that hands on the client's
# address in a PROXY header (v1 or v2). Postfix then logs and checks the
# client's address instead of the balancer's; a connection without a
# valid header gets no greeting. The existing ports stay without PROXY
# for the containers that connect directly. Postfix has no list of
# trusted balancers, so the PROXY ports must stay unpublished (see
# README).
case "${PROXY_PROTOCOL:-no}" in
    yes)
        OPENED=""
        MASTER_CF="$(postconf -M)"
        while read -r SERVICE TYPE PRIV UNPRIV CHROOT WAKEUP MAXPROC COMMAND ARGS; do
            [ "${TYPE}" = inet ] || continue
            case "${COMMAND}" in
                smtpd|postscreen) ;;
                *) continue ;;
            esac
            # the copy an earlier start of this container made
            case "${ARGS}" in
                *_upstream_proxy_protocol=*) continue ;;
            esac
            case "${SERVICE##*:}" in
                smtp) PORT=25 ;;
                submission) PORT=587 ;;
                smtps|submissions) PORT=465 ;;
                ''|*[!0-9]*)
                    echo "**** ERROR: master.cf service ${SERVICE} names no port number" >&2
                    exit 1
                    ;;
                *) PORT="${SERVICE##*:}" ;;
            esac
            PORT=$((PORT + 10000))
            if [ "${PORT}" -gt 65535 ]; then
                echo "**** ERROR: master.cf service ${SERVICE} has no free port + 10000 for PROXY_PROTOCOL" >&2
                exit 1
            fi
            case "${SERVICE}" in
                *:*) NAME="${SERVICE%:*}:${PORT}" ;;
                *) NAME="${PORT}" ;;
            esac
            postconf -M "${NAME}/inet=${NAME} ${TYPE} ${PRIV} ${UNPRIV} ${CHROOT} ${WAKEUP} ${MAXPROC} ${COMMAND}${ARGS:+ ${ARGS}}"
            postconf -P "${NAME}/inet/${COMMAND}_upstream_proxy_protocol=haproxy"
            OPENED="${OPENED:+${OPENED}, }${NAME} (${SERVICE})"
        done <<EOF
${MASTER_CF}
EOF
        if [ -z "${OPENED}" ]; then
            echo "**** ERROR: PROXY_PROTOCOL=yes, but master.cf has no smtpd or postscreen listener" >&2
            exit 1
        fi
        echo "**** PROXY protocol listeners: ${OPENED}"
        ;;
    no) ;;
    *)
        echo "**** ERROR: invalid PROXY_PROTOCOL \"${PROXY_PROTOCOL}\" — refusing to start" >&2
        exit 1
        ;;
esac

/usr/sbin/postfix start-fg

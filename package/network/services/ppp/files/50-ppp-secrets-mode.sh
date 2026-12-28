#!/bin/sh

# pppd refuses secrets files with group or other access since 2.5.4.
for secret in /etc/ppp/chap-secrets /etc/ppp/pap-secrets; do
	[ -f "$secret" ] || continue
	chown root:root "$secret"
	chmod 0600 "$secret"
done

exit 0

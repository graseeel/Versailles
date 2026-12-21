#!/bin/sh
# Network floor to each provider's API edge from this Mac: DNS, TCP connect, TLS, and a trivial warm request on the
# same connection (GET / on the API host: no key, no inference, no cost). 6 connections per host.
for host in api.typesafe.ai generativelanguage.googleapis.com api.quebragalho.dev openrouter.ai api.groq.com api.cerebras.ai api.mistral.ai api.openai.com api.anthropic.com api.fireworks.ai api.sambanova.ai api.together.xyz api.cloudflare.com api.deepinfra.com api.fastino.ai; do
  i=0
  while [ $i -lt 6 ]; do
    # two requests on one connection: the second shows the warm round trip
    curl -s -m 12 -o /dev/null -o /dev/null -w "$host cold: dns %{time_namelookup} connect %{time_connect} tls %{time_appconnect} firstbyte %{time_starttransfer} http %{http_code} v%{http_version}\n" "https://$host/" "https://$host/" 2>/dev/null
    i=$((i+1))
  done
done

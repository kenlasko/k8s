---
title: Off-home WireGuard and Private DNS break when the home IP changes and the Cloudflare DDNS token is rejected
author: Ken
date: 2026-11-29
branch: main
cost: { minutes: 7, tokens: 65324 }
id: l-9a5d3404
scope: repo
status: active
src: agent
---

## Decided
When the phone's Private DNS (ken-pixel-7-pro.dns.laskonet.com) stops working only over WireGuard, check the WireGuard endpoint record before AdGuard. On 2026-11-29 the home WAN IP changed (70.31.53.117 -> 184.144.135.184 around 02:42). ddns-updater saw the change but Cloudflare answered every update with 401 code 10000 "Authentication error", so home.laskonet.com kept the old IP. The tunnel could not connect, and DoT to 192.168.10.53 never left the phone.

## Tried and ruled out
- AdGuard v1.0.0 (bumped Nov 19): WireGuard queries kept arriving for 9 days after the bump.
- AdGuard access list: allowed_clients still includes 192.168.6.0/24, the WireGuard client subnet.
- TLS certs: the *.dns.laskonet.com wildcard is valid on both home (192.168.10.53) and cloud (192.18.153.11), and DoT answers on both.

## Watch out
The Cloudflare token is only used when the IP changes, so a revoked or expired token can sit unnoticed for months. The ExternalSecret reported SecretSynced, which only means Akeyless returned the value, not that Cloudflare accepts it. The DuckDNS record (kenlasko.duckdns.org) in the same config updated fine.

In the code:
- manifests/network/ddns-updater (config from Akeyless /cloudflare/ddns-updater-config)
- WireGuard clients show in the AdGuard query log as 192.168.6.2. Count them with: grep '"IP":"192.168.6.' /opt/adguardhome/work/data/querylog.json
- kubectl --context home -n ddns-updater logs ddns-updater-0 | grep -v '"GET '

import Foundation

/// Shell script OpenVPN runs as root on tunnel up/down. On up it points the primary network
/// service's DNS at the servers the VPN pushed (so lookups go through the tunnel, not to the LAN
/// resolver); on down it restores what was there. Only volatile State: keys are touched, so a
/// crash is undone by the next network change or reboot.
enum DNSScript {
    static let source = #"""
    #!/bin/sh
    # Written by VPN Gate Client; run by OpenVPN as root.
    PATH=/usr/bin:/bin:/usr/sbin:/sbin
    BACKUP="State:/Network/VPNGateClient"

    flush_cache() {
      dscacheutil -flushcache 2>/dev/null
      killall -HUP mDNSResponder 2>/dev/null
      return 0
    }

    case "$script_type" in
    up)
      servers=""
      domain=""
      i=1
      while :; do
        eval "opt=\${foreign_option_$i:-}"
        [ -n "$opt" ] || break
        case "$opt" in
          "dhcp-option DNS "*) servers="$servers ${opt#dhcp-option DNS }" ;;
          "dhcp-option DOMAIN "*) domain="${opt#dhcp-option DOMAIN }" ;;
        esac
        i=$((i + 1))
      done
      [ -n "$servers" ] || exit 0

      svc=$(printf 'open\nshow State:/Network/Global/IPv4\nquit\n' | scutil | awk '/PrimaryService/ {print $3}')
      [ -n "$svc" ] || exit 0

      had_dns=0
      printf 'open\nshow State:/Network/Service/%s/DNS\nquit\n' "$svc" | scutil | grep -q ServerAddresses && had_dns=1

      search=""
      [ -n "$domain" ] && search="d.add SearchDomains * $domain"

      scutil <<EOF
    open
    d.init
    get State:/Network/Service/$svc/DNS
    set $BACKUP/OriginalDNS
    d.init
    d.add Service $svc
    d.add HadDNS $had_dns
    set $BACKUP/Info
    d.init
    get State:/Network/Service/$svc/DNS
    d.add ServerAddresses *$servers
    $search
    set State:/Network/Service/$svc/DNS
    quit
    EOF
      flush_cache
      echo "VPN Gate Client: DNS set to$servers on service $svc"
      ;;
    down)
      info=$(printf 'open\nshow %s/Info\nquit\n' "$BACKUP" | scutil)
      svc=$(printf '%s\n' "$info" | awk '/Service :/ {print $3}')
      had_dns=$(printf '%s\n' "$info" | awk '/HadDNS :/ {print $3}')
      [ -n "$svc" ] || exit 0
      if [ "$had_dns" = "1" ]; then
        scutil <<EOF
    open
    d.init
    get $BACKUP/OriginalDNS
    set State:/Network/Service/$svc/DNS
    quit
    EOF
      else
        printf 'open\nremove State:/Network/Service/%s/DNS\nquit\n' "$svc" | scutil
      fi
      printf 'open\nremove %s/OriginalDNS\nremove %s/Info\nquit\n' "$BACKUP" "$BACKUP" | scutil
      flush_cache
      echo "VPN Gate Client: DNS restored on service $svc"
      ;;
    esac
    exit 0
    """#
}

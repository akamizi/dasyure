package Stabbypossum_IP_Safety_Helpers
  with SPARK_Mode
is
   pragma Pure;

   subtype Octet is Natural range 0 .. 255;
   type IPv6_Octets is array (1 .. 16) of Octet;

   -- True for any IPv4 address that is not ordinary public unicast space:
   -- this-network, loopback, RFC1918 private, carrier-grade NAT,
   -- link-local (which covers the 169.254.169.254 cloud metadata address),
   -- multicast, and reserved/broadcast. Outbound federation requests must
   -- never be allowed to reach these, so this is an allowlist check in
   -- spirit even though it is phrased as a block-list of well-known
   -- non-public ranges: everything else is ordinary global unicast space.
   function Is_Blocked_IPv4 (O1, O2, O3, O4 : Octet) return Boolean
     with
       Global => null,
       Post =>
         Is_Blocked_IPv4'Result =
           (O1 = 0
            or else O1 = 10
            or else (O1 = 100 and then O2 in 64 .. 127)
            or else O1 = 127
            or else (O1 = 169 and then O2 = 254)
            or else (O1 = 172 and then O2 in 16 .. 31)
            or else (O1 = 192 and then O2 = 168)
            or else O1 >= 224);

   -- True for any IPv6 address that is not ordinary public unicast space:
   -- unspecified/loopback, unique-local, link-local, 6to4, and any
   -- IPv4-mapped address whose embedded IPv4 address is itself blocked.
   function Is_Blocked_IPv6 (Octets : IPv6_Octets) return Boolean
     with Global => null;

   -- Narrow predicates used only to let a caller carve out an explicit,
   -- opt-in loopback exception (e.g. for a test harness pointing at a
   -- local mock server) without weakening Is_Blocked_IPv4/6 for anything
   -- else -- private/link-local/metadata/multicast/reserved space stays
   -- blocked even when loopback is allowed.
   function Is_Loopback_IPv4 (O1 : Octet) return Boolean
     with
       Global => null,
       Post => Is_Loopback_IPv4'Result = (O1 = 127);

   function Is_Loopback_IPv6 (Octets : IPv6_Octets) return Boolean
     with Global => null;

end Stabbypossum_IP_Safety_Helpers;

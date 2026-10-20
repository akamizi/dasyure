package body Stabbypossum_IP_Safety_Helpers
  with SPARK_Mode
is
   function Is_Blocked_IPv4 (O1, O2, O3, O4 : Octet) return Boolean is
      pragma Unreferenced (O3, O4);
   begin
      return O1 = 0
        or else O1 = 10
        or else (O1 = 100 and then O2 in 64 .. 127)
        or else O1 = 127
        or else (O1 = 169 and then O2 = 254)
        or else (O1 = 172 and then O2 in 16 .. 31)
        or else (O1 = 192 and then O2 = 168)
        or else O1 >= 224;
   end Is_Blocked_IPv4;

   function Is_Loopback_Or_Unspecified (Octets : IPv6_Octets) return Boolean is
   begin
      return Octets (1) = 0 and then Octets (2) = 0 and then Octets (3) = 0
        and then Octets (4) = 0 and then Octets (5) = 0
        and then Octets (6) = 0 and then Octets (7) = 0
        and then Octets (8) = 0 and then Octets (9) = 0
        and then Octets (10) = 0 and then Octets (11) = 0
        and then Octets (12) = 0 and then Octets (13) = 0
        and then Octets (14) = 0 and then Octets (15) = 0
        and then Octets (16) <= 1;
   end Is_Loopback_Or_Unspecified;

   function Is_IPv4_Mapped (Octets : IPv6_Octets) return Boolean is
   begin
      return Octets (1) = 0 and then Octets (2) = 0 and then Octets (3) = 0
        and then Octets (4) = 0 and then Octets (5) = 0
        and then Octets (6) = 0 and then Octets (7) = 0
        and then Octets (8) = 0 and then Octets (9) = 0
        and then Octets (10) = 0
        and then Octets (11) = 255 and then Octets (12) = 255;
   end Is_IPv4_Mapped;

   function Is_Blocked_IPv6 (Octets : IPv6_Octets) return Boolean is
   begin
      if Is_Loopback_Or_Unspecified (Octets) then
         return True;
      end if;

      if Octets (1) in 16#FC# .. 16#FD# then
         -- fc00::/7 unique-local
         return True;
      end if;

      if Octets (1) = 16#FE# and then Octets (2) in 16#80# .. 16#BF# then
         -- fe80::/10 link-local
         return True;
      end if;

      if Octets (1) = 16#20# and then Octets (2) = 16#02# then
         -- 2002::/16 6to4
         return True;
      end if;

      if Is_IPv4_Mapped (Octets) then
         return Is_Blocked_IPv4
           (Octets (13), Octets (14), Octets (15), Octets (16));
      end if;

      return False;
   end Is_Blocked_IPv6;

   function Is_Loopback_IPv4 (O1 : Octet) return Boolean is
   begin
      return O1 = 127;
   end Is_Loopback_IPv4;

   function Is_Loopback_IPv6 (Octets : IPv6_Octets) return Boolean is
   begin
      return Octets (1) = 0 and then Octets (2) = 0 and then Octets (3) = 0
        and then Octets (4) = 0 and then Octets (5) = 0
        and then Octets (6) = 0 and then Octets (7) = 0
        and then Octets (8) = 0 and then Octets (9) = 0
        and then Octets (10) = 0 and then Octets (11) = 0
        and then Octets (12) = 0 and then Octets (13) = 0
        and then Octets (14) = 0 and then Octets (15) = 0
        and then Octets (16) = 1;
   end Is_Loopback_IPv6;

end Stabbypossum_IP_Safety_Helpers;

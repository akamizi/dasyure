--  How a password is stored, and how a stored one is checked.
--
--  Until now this was one pass of SHA1 over nonce, uid and password,
--  which is what snac2 does and which meant that a stolen basedir gave
--  away every password at the speed a graphics card can hash.  New
--  passwords are stored with scrypt, from the OpenSSL already linked
--  into the server: it costs memory as well as time, so the card stops
--  helping, and the cost parameters travel inside each stored value so
--  they can be raised later without invalidating anything.
--
--  Old hashes keep working.  A login that succeeds against one is told
--  so by Needs_Upgrade, and the caller rewrites it in the new form, so
--  the basedir converts itself as people sign in and nobody is locked
--  out by the change.
package Stabbypossum_Password_Hash is

   --  "scrypt$<N>$<r>$<p>$<salt-hex>$<hash-hex>".  The dollar keeps it
   --  apart from the old "nonce:digest" at a glance and at the first
   --  character.
   Scrypt_Prefix : constant String := "scrypt$";

   --  About 16 MB and a few milliseconds per hash.  A login is rare; a
   --  million guesses are not.
   Default_Cost     : constant := 16_384;
   Default_Block    : constant := 8;
   Default_Parallel : constant := 1;

   --  A fresh hash for a password, with a new random salt.  Returns the
   --  empty string if the derivation fails, which the caller must treat
   --  as a failure to set the password rather than as a password.
   function Hash_New (UID : String; Password : String) return String;

   --  Whether Password matches Stored, in whichever format Stored is.
   --  The comparison takes the same time for every same-length value.
   function Verify
     (UID      : String;
      Password : String;
      Stored   : String) return Boolean;

   --  True when Stored is in the old format and should be replaced once
   --  the password behind it has been confirmed.
   function Needs_Upgrade (Stored : String) return Boolean;

end Stabbypossum_Password_Hash;

package Stabbypossum_Unpredictable_Token is

   -- The single canonical source of unpredictable tokens: OAuth access
   -- tokens, authorization codes, client IDs/secrets, VAPID keys, upload
   -- filename stems, and UI session tokens all draw from here. Hashing
   -- predictable inputs (clock + salt + a sequential counter) does not make
   -- the output unpredictable -- every call reads fresh bytes straight from
   -- the kernel CSPRNG (/dev/urandom), not a seeded PRNG stream, so no
   -- amount of observed output lets an attacker predict the next token.
   -- A short/failed read from /dev/urandom raises rather than silently
   -- falling back to a weaker source. Deliberately returns a plain
   -- contiguous hex string, never a dash-separated UUID: a UUID can contain
   -- a substring like "6e-1234" that naive downstream numeric parsers
   -- (e.g. Java's Double.parseDouble) misread as scientific notation.
   function Random_Hex (Length : Positive) return String;

end Stabbypossum_Unpredictable_Token;

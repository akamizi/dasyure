--  The flags the administrator adds to the built-in reasons, one file
--  each, with their own latency and maximum.
--
--    flags/<md5 of the name, ASCII letters in lower case>.json
--
--  A row names its flag and the numbers live here, so a change to a
--  flag reaches every row that carries it.  A flag in use is not
--  removed: the page refuses while a row names it.
with Ada.Strings.Unbounded;

with Stabbypossum_Remote_Policy;

package Stabbypossum_Policy_Flags is

   use Ada.Strings.Unbounded;

   type Flag is record
      Name    : Unbounded_String;
      Values  : Stabbypossum_Remote_Policy.Limit;
      Created : Natural := 0;
   end record;

   Max_Name_Length : constant := 40;

   --  Base is the instance's folder.
   function Table (Base : String) return String;

   --  Printable UTF-8 text of at most Max_Name_Length characters, with
   --  single spaces between words.  No comma and no double quote, which
   --  would split the CSV line of the export.
   function Valid_Name (Name : String) return Boolean;

   --  The same flag name, ASCII letters in any case.
   function Same_Name (A, B : String) return Boolean;

   --  A built-in reason, under its name or its old one, ASCII letters in
   --  any case.
   function Is_Builtin (Name : String) return Boolean;

   --  Name with ASCII letters in any case; Item.Name comes back as the
   --  flag was made.
   function Find (Base, Name : String; Item : out Flag) return Boolean;

   --  Writes the flag, replacing the one with the same name.
   function Save (Base : String; Item : Flag) return Boolean;

   function Remove (Base, Name : String) return Boolean;

   --  False when the table could not be read completely.
   function Scan
     (Base    : String;
      Process : not null access procedure (Item : Flag)) return Boolean;

end Stabbypossum_Policy_Flags;

--  The flags the administrator adds to the built-in reasons, one file
--  each, with their own latency and maximum.
--
--    flags/<uuid>.json
--
--  A flag is its UUID and its numbers; the name is only what a person
--  reads, and can be changed.  A row stores the UUID, so a change to a
--  flag -- its numbers or its name -- reaches every row that carries
--  it.  A flag in use is not removed: the page refuses while a row
--  names it.  Two flags never show the same name: a name already taken
--  gets "-2", "-3" and so on.
with Ada.Strings.Unbounded;

with Stabbypossum_Remote_Policy;

package Stabbypossum_Policy_Flags is

   use Ada.Strings.Unbounded;

   type Flag is record
      Id      : Unbounded_String;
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

   --  Text shaped as a UUID: 8-4-4-4-12 lower-case hex digits.
   function Is_Id (Text : String) return Boolean;

   --  A new random (version 4) UUID.
   function New_Id return String;

   --  The flag whose UUID is Id.
   function Find_Id (Base, Id : String; Item : out Flag) return Boolean;

   --  The flag named Name, ASCII letters in any case.  With Unmoved, a
   --  flag still filed under its name's md5 (no UUID yet) is found too.
   function Find
     (Base, Name : String; Item : out Flag; Unmoved : Boolean := False)
      return Boolean;

   --  Wanted, or Wanted with "-2", "-3"... when a built-in or another
   --  flag than Except (a UUID, or "") already shows it.
   function Unique_Name (Base, Wanted, Except : String) return String;

   --  Writes the flag under its UUID, replacing the one with the same.
   function Save (Base : String; Item : Flag) return Boolean;

   function Remove (Base, Id : String) return Boolean;

   --  False when the table could not be read completely.
   function Scan
     (Base    : String;
      Process : not null access procedure (Item : Flag)) return Boolean;

   --  Once, at start: a flag still filed under its name's md5 gets a
   --  UUID and is filed under it.  False when one could not be moved
   --  (logged at ERR; the old file stays and is tried again next start).
   function Migrate (Base : String) return Boolean;

end Stabbypossum_Policy_Flags;
